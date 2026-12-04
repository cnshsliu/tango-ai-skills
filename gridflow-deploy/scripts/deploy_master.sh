#!/usr/bin/env bash
# 在指定节点部署 GridFlow 主节点。（加载包内应用镜像）
# 从操作电脑运行，SSH 到目标节点。主节点 --network host，便于跨机 SNMP 轮询。
# 用法: bash deploy_master.sh <ssh_host> <pkg.tgz> [web_port=18765] [mysql_port=13306] [admin_pw=GridFlow@2026]
set -euo pipefail
HOST="${1:?ssh_host}"; PKG="${2:?pkg.tgz}"; WEB="${3:-18765}"; MY="${4:-13306}"; ADPW="${5:-GridFlow@2026}"
[ -f "$PKG" ] || { echo "安装包不存在: $PKG"; exit 1; }
SSH="ssh -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new $HOST"
MIRROR="docker.m.daocloud.io/library"

echo "[master] 传输安装包到 $HOST"
scp -q "$PKG" "$HOST:/tmp/gridflow.tgz"

echo "[master] 远程部署"
$SSH "WEB=$WEB MY=$MY ADPW='$ADPW' MIRROR=$MIRROR bash -s" <<'REMOTE'
set -euo pipefail
mkdir -p ~/gridflow && tar -xzf /tmp/gridflow.tgz -C ~/gridflow --strip-components=1
cd ~/gridflow
SUDO="sudo"; [ "$(id -u)" = 0 ] && SUDO=""
[ "$(id -u)" = 0 ] || sudo -n true 2>/dev/null || { echo "需要 root 或免密 sudo"; exit 1; }
# 部署时随机生成数据库密码 (不留硬编码默认值)
ROOT_PW=$(openssl rand -hex 16 2>/dev/null || head -c16 /dev/urandom | od -An -tx1 | tr -d " \n")
NEXUS_PW=$(openssl rand -hex 16 2>/dev/null || head -c16 /dev/urandom | od -An -tx1 | tr -d " \n")

# GPU 运行时 (幂等)
if ! command -v nvidia-ctk >/dev/null 2>&1; then
  $SUDO apt-get update -qq && $SUDO apt-get install -y -qq nvidia-container-toolkit >/dev/null
  $SUDO nvidia-ctk runtime configure --runtime=docker >/dev/null
  $SUDO systemctl reload docker
  $SUDO mkdir -p /etc/cdi && $SUDO nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml >/dev/null 2>&1 || true
fi

# 加载应用镜像 (包内已含)
docker load -i ~/gridflow/gridflow-app.tar >/dev/null

# MySQL 镜像 + 容器
docker pull $MIRROR/mysql:8.0 >/dev/null 2>&1 || true
docker tag $MIRROR/mysql:8.0 gridflow-mysql:8.0 2>/dev/null || true
docker rm -f gridflow-mysql >/dev/null 2>&1 || true
docker volume create gridflow-mysql-data >/dev/null
docker run -d --name gridflow-mysql --restart unless-stopped \
  -p 127.0.0.1:$MY:3306 -v gridflow-mysql-data:/var/lib/mysql \
  -e MYSQL_ROOT_PASSWORD=$ROOT_PW -e MYSQL_DATABASE=nexus \
  -e MYSQL_USER=nexus -e MYSQL_PASSWORD=$NEXUS_PW gridflow-mysql:8.0 >/dev/null
for i in $(seq 1 60); do docker exec gridflow-mysql mysqladmin ping -uroot -p$ROOT_PW --silent 2>/dev/null && break; sleep 2; done

# 建表 (按顺序, 部署工件 SQL)
cd ~/gridflow/snmp/db
for f in nexus_schema.sql nexus_gpu_instance_schema.sql nexus_gpu_agent_schema.sql \
         nexus_alert_schema.sql nexus_asset_schema.sql nexus_collect_config_schema.sql \
         nexus_server_ext_schema.sql nexus_collect_runs_schema.sql nexus_machine_alloc_schema.sql \
         nexus_gpu_menu_seed.sql nexus_alert_seed.sql settlement_menu_seed.sql; do
  [ -f "$f" ] && docker exec -i gridflow-mysql mysql -uroot -p$ROOT_PW < "$f" 2>/dev/null
done

# .env (挂载进容器 /app/.env)
SECRET=$(docker run --rm gridflow-app:latest python -c "import secrets;print(secrets.token_urlsafe(48))")
cat > ~/gridflow/.env <<ENV
DB_HOST=127.0.0.1
DB_PORT=$MY
DB_USER=nexus
DB_PASSWORD=$NEXUS_PW
DB_NAME=nexus
SESSION_SECRET_KEY=$SECRET
SNMP_COMMUNITY=public
PARQUET_DIR=/app/data/parquet
PARQUET_RETENTION_DAYS=30
INCLUDE_MOCK_DATA=false
COLLECT_CONCURRENCY=16
ENV

# 主节点容器 (host 网络; 挂载 .env 与数据)
docker rm -f gridflow-master >/dev/null 2>&1 || true
docker run -d --name gridflow-master --network host --restart unless-stopped \
  -v $HOME/gridflow/.env:/app/.env -v $HOME/gridflow/data:/app/data \
  -e DB_HOST=127.0.0.1 -e DB_PORT=$MY -e PARQUET_DIR=/app/data/parquet \
  gridflow-app:latest python -m uvicorn app.main:app --host 0.0.0.0 --port $WEB >/dev/null
sleep 12

# admin 账号 (容器内建)
docker exec -e ADPW="$ADPW" gridflow-master python -c "
from app.auth.passwords import hash_password
from app.db.db_conn import get_conn
import os
h=hash_password(os.environ['ADPW']); c=get_conn()
with c.cursor() as cur:
    cur.execute('SELECT id FROM users WHERE username=%s',('admin',))
    if not cur.fetchone():
        cur.execute('INSERT INTO users (username,password_hash,status,name) VALUES (%s,%s,%s,%s)',('admin',h,'正常','管理员'))
        cur.execute('INSERT INTO user_roles (user_id,role_id) VALUES (%s,1)',(cur.lastrowid,))
c.commit(); c.close(); print('admin ready')
"
printf "MYSQL_ROOT_PASSWORD=%s\nDB_PASSWORD=%s\n" "$ROOT_PW" "$NEXUS_PW" > ~/gridflow/.db_credentials
chmod 600 ~/gridflow/.db_credentials
echo "MASTER_DONE web_port=$WEB mysql_port=$MY"
REMOTE
echo "[master] 完成"
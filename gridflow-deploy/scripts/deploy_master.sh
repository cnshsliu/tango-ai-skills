#!/usr/bin/env bash
# 离线部署 GridFlow 主节点：操作电脑把镜像/deb 复制到节点，节点【离线】安装，装完清理复制包。
# 节点不联网下载。用法: deploy_master.sh <ssh_host> <pkg.tgz> <artifacts_dir> [web=18765] [mysql=13306] [admin_pw]
set -euo pipefail
HOST="${1:?ssh_host}"; PKG="${2:?pkg.tgz}"; ART="${3:?artifacts_dir}"; WEB="${4:-18765}"; MY="${5:-13306}"; ADPW="${6:-GridFlow@2026}"
[ -f "$PKG" ] || { echo "安装包不存在: $PKG"; exit 1; }
[ -f "$ART/mysql.tar" ] || { echo "缺少 $ART/mysql.tar（先跑 prepare_artifacts.sh）"; exit 1; }
SSH="ssh -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new $HOST"

echo "[master] 复制安装包/镜像/deb 到 ${HOST}（节点离线安装）"
$SSH 'mkdir -p /tmp/gf-install'
lsz=$(wc -c < "$PKG"); rsz=$($SSH "stat -c %s /tmp/gf-install/gridflow.tgz 2>/dev/null || echo 0"); [ "$lsz" = "$rsz" ] || scp -q "$PKG" "$HOST:/tmp/gf-install/gridflow.tgz"
lsz=$(wc -c < "$ART/mysql.tar"); rsz=$($SSH "stat -c %s /tmp/gf-install/mysql.tar 2>/dev/null || echo 0"); [ "$lsz" = "$rsz" ] || scp -q "$ART/mysql.tar" "$HOST:/tmp/gf-install/mysql.tar"
# deb 打包成单个 tar 一次传输（避免逐文件 scp 高延迟）
tar -czf "/tmp/gf-debs-$$.tar.gz" -C "$ART/debs" docker base
scp -q "/tmp/gf-debs-$$.tar.gz" "$HOST:/tmp/gf-install/debs.tar.gz"
rm -f "/tmp/gf-debs-$$.tar.gz"
$SSH 'mkdir -p /tmp/gf-install/debs && tar -xzf /tmp/gf-install/debs.tar.gz -C /tmp/gf-install/debs && rm -f /tmp/gf-install/debs.tar.gz' 

echo "[master] 远程离线安装"
$SSH "WEB=$WEB MY=$MY ADPW='$ADPW' bash -s" <<'REMOTE'
set -euo pipefail
SUDO="sudo"; [ "$(id -u)" = 0 ] && SUDO=""
[ "$(id -u)" = 0 ] || sudo -n true 2>/dev/null || { echo "需要 root 或免密 sudo"; exit 1; }
mkdir -p ~/gridflow && tar -xzf /tmp/gf-install/gridflow.tgz -C ~/gridflow --strip-components=1

# 离线安装 docker（若节点缺 docker）
if ! command -v docker >/dev/null 2>&1; then
  $SUDO dpkg -i /tmp/gf-install/debs/docker/*.deb >/dev/null 2>&1 || true
  $SUDO dpkg --configure -a >/dev/null 2>&1 || true
  $SUDO systemctl enable --now docker >/dev/null 2>&1 || true
fi
# 离线安装 base deb（snmpd/snmp/nvidia-container-toolkit 及依赖）
$SUDO dpkg -i /tmp/gf-install/debs/base/*.deb >/dev/null 2>&1 || true
$SUDO dpkg --configure -a >/dev/null 2>&1 || true

# GPU 运行时（离线已装 toolkit）
if command -v nvidia-ctk >/dev/null 2>&1; then
  $SUDO nvidia-ctk runtime configure --runtime=docker >/dev/null
  $SUDO systemctl reload docker
  $SUDO mkdir -p /etc/cdi && $SUDO nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml >/dev/null 2>&1 || true
fi

# 离线加载镜像（不 pull）
docker load -i ~/gridflow/gridflow-app.tar >/dev/null
docker load -i /tmp/gf-install/mysql.tar >/dev/null

# MySQL 容器
docker rm -f gridflow-mysql >/dev/null 2>&1 || true
docker volume rm gridflow-mysql-data >/dev/null 2>&1 || true
docker volume create gridflow-mysql-data >/dev/null
ROOT_PW=$(openssl rand -hex 16 2>/dev/null || head -c16 /dev/urandom | od -An -tx1 | tr -d " \n")
NEXUS_PW=$(openssl rand -hex 16 2>/dev/null || head -c16 /dev/urandom | od -An -tx1 | tr -d " \n")
docker run -d --name gridflow-mysql --restart unless-stopped \
  -p 127.0.0.1:$MY:3306 -v gridflow-mysql-data:/var/lib/mysql \
  -e MYSQL_ROOT_PASSWORD=$ROOT_PW -e MYSQL_DATABASE=nexus \
  -e MYSQL_USER=nexus -e MYSQL_PASSWORD=$NEXUS_PW gridflow-mysql:8.0 >/dev/null
for i in $(seq 1 90); do docker exec gridflow-mysql mysql -uroot -p"$ROOT_PW" -e "SELECT 1" >/dev/null 2>&1 && break; sleep 2; done

# 建表
cd ~/gridflow/snmp/db
for f in nexus_schema.sql nexus_gpu_instance_schema.sql nexus_gpu_agent_schema.sql \
         nexus_alert_schema.sql nexus_asset_schema.sql nexus_collect_config_schema.sql \
         nexus_server_ext_schema.sql nexus_collect_runs_schema.sql nexus_machine_alloc_schema.sql \
         nexus_gpu_menu_seed.sql nexus_alert_seed.sql settlement_menu_seed.sql; do
  if [ -f "$f" ]; then
    docker exec -i gridflow-mysql mysql -uroot -p"$ROOT_PW" < "$f" 2>>"$HOME/gridflow/schema_err.log" || echo "ISSUE: $f" >>"$HOME/gridflow/schema_err.log"
  fi
done

# .env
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
printf "MYSQL_ROOT_PASSWORD=%s\nDB_PASSWORD=%s\n" "$ROOT_PW" "$NEXUS_PW" > ~/gridflow/.db_credentials
chmod 600 ~/gridflow/.db_credentials

# 主节点容器
docker rm -f gridflow-master >/dev/null 2>&1 || true
docker run -d --name gridflow-master --network host --restart unless-stopped \
  -v $HOME/gridflow/.env:/app/.env -v $HOME/gridflow/data:/app/data \
  -e DB_HOST=127.0.0.1 -e DB_PORT=$MY -e PARQUET_DIR=/app/data/parquet \
  gridflow-app:latest python -m uvicorn app.main:app --host 0.0.0.0 --port $WEB >/dev/null
sleep 12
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

# 清理节点上复制的安装包（镜像已加载进 docker，deb 已装；保留 .env/data/凭据）
rm -rf /tmp/gf-install
rm -f ~/gridflow/gridflow-app.tar
echo "MASTER_DONE web_port=$WEB mysql_port=${MY}（已清理节点复制包）"
REMOTE
# 完成自检：完备性检查通过才算成功
DIR="$(cd "$(dirname "$0")" && pwd)"
chk=$(bash "$DIR/check_node.sh" "$HOST" master 2>/dev/null)
if echo "$chk" | grep -q '"ok":true'; then echo "MASTER_VERIFIED ok:true"; else echo "MASTER_VERIFY_FAIL: $chk"; exit 1; fi
#!/usr/bin/env bash
# 节点安装完备性检查（断点续装核心机制）。
# 用法: bash check_node.sh <ssh_host> [master|agent]   → 一行 JSON: ok + 各项检查 + reasons。
# 完备 = 所有必需项通过; 任一缺失则 ok:false 并在 reasons 说明, 该节点需从头重装。
set -u
HOST="${1:?用法: check_node.sh <ssh_host> [master|agent]}"
ROLE="${2:-agent}"
SSH="ssh -o ConnectTimeout=12 -o BatchMode=yes -o StrictHostKeyChecking=accept-new $HOST"

if [ "$ROLE" = master ]; then
RAW=$($SSH '
  my=$(docker inspect -f "{{.State.Status}}" gridflow-mysql 2>/dev/null | tr -d "[:space:]"); my=${my:-absent}
  ma=$(docker inspect -f "{{.State.Status}}" gridflow-master 2>/dev/null | tr -d "[:space:]"); ma=${ma:-absent}
  web=$(curl -s -o /dev/null -m 5 -w "%{http_code}" http://127.0.0.1:18765/docs 2>/dev/null); web=${web:-000}
  img=$(docker images -q gridflow-app:latest 2>/dev/null | head -1); img=$([ -n "$img" ] && echo yes || echo no)
  schema=0; admin=0
  if [ -f "$HOME/gridflow/.db_credentials" ]; then
    . "$HOME/gridflow/.db_credentials" 2>/dev/null
    schema=$(docker exec gridflow-mysql mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema=\"nexus\" AND table_name=\"servers\"" 2>/dev/null | tr -d "[:space:]"); schema=${schema:-0}
    admin=$(docker exec gridflow-mysql mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -N -e "SELECT COUNT(*) FROM nexus.users WHERE username=\"admin\"" 2>/dev/null | tr -d "[:space:]"); admin=${admin:-0}
  fi
  printf "%s|%s|%s|%s|%s|%s" "$my" "$ma" "$web" "$img" "$schema" "$admin"
' 2>/dev/null)
else
RAW=$($SSH '
  dk=$(command -v docker >/dev/null 2>&1 && echo yes || echo no)
  img=$(docker images -q gridflow-app:latest 2>/dev/null | head -1); img=$([ -n "$img" ] && echo yes || echo no)
  nv=$(docker info 2>/dev/null | grep -qi nvidia && echo yes || echo no)
  ag=$(docker inspect -f "{{.State.Status}}" gridflow-agent 2>/dev/null | tr -d "[:space:]"); ag=${ag:-absent}
  sn=$(systemctl is-active snmpd 2>/dev/null | tr -d "[:space:]"); sn=${sn:-inactive}
  reg=$(docker logs gridflow-agent 2>&1 | grep -c "registered" 2>/dev/null); reg=$([ "${reg:-0}" -gt 0 ] && echo yes || echo no)
  printf "%s|%s|%s|%s|%s|%s" "$dk" "$img" "$nv" "$ag" "$sn" "$reg"
' 2>/dev/null)
fi

if [ -z "$RAW" ]; then
  echo "{\"host\":\"$HOST\",\"role\":\"$ROLE\",\"reachable\":false,\"ok\":false,\"reasons\":\"节点不可达(SSH失败)\"}"
  exit 0
fi

if [ "$ROLE" = master ]; then
  IFS='|' read -r my ma web img schema admin <<< "$RAW"
  r=""
  [ "$my" = running ] || r="$r MySQL容器未运行;"
  [ "$ma" = running ] || r="$r 主节点容器未运行;"
  [ "$web" = 200 ] || r="$r Web不可达(HTTP $web);"
  [ "$img" = yes ] || r="$r 应用镜像未加载;"
  [ "${schema:-0}" -ge 1 ] 2>/dev/null || r="$r 数据库未初始化;"
  [ "${admin:-0}" -ge 1 ] 2>/dev/null || r="$r admin账号缺失;"
  ok=$([ -z "$r" ] && echo true || echo false)
  cat <<JSON
{"host":"$HOST","role":"master","reachable":true,"mysql":"$my","master":"$ma","web":"$web","image":"$img","schema":$schema,"admin":$admin,"ok":$ok,"reasons":"$r"}
JSON
else
  IFS='|' read -r dk img nv ag sn reg <<< "$RAW"
  r=""
  [ "$dk" = yes ] || r="$r docker未安装;"
  [ "$img" = yes ] || r="$r 应用镜像未加载;"
  [ "$nv" = yes ] || r="$r GPU容器运行时未配置;"
  [ "$ag" = running ] || r="$r Agent容器未运行($ag);"
  [ "$sn" = active ] || r="$r snmpd未运行;"
  [ "$reg" = yes ] || r="$r Agent未注册到主节点;"
  ok=$([ -z "$r" ] && echo true || echo false)
  cat <<JSON
{"host":"$HOST","role":"agent","reachable":true,"docker":"$dk","image":"$img","nvidia_runtime":"$nv","agent":"$ag","snmpd":"$sn","registered":"$reg","ok":$ok,"reasons":"$r"}
JSON
fi

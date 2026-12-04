#!/usr/bin/env bash
# 检查节点 GridFlow 安装状态（断点续装用）。
# 用法: bash check_node.sh <ssh_host> [master|agent]   → 输出一行 JSON。
# master: 需 gridflow-master + gridflow-mysql 运行 + Web 可达; agent: 需 gridflow-agent 运行 + snmpd。
set -u
HOST="${1:?用法: check_node.sh <ssh_host> [master|agent]}"
ROLE="${2:-agent}"
SSH="ssh -o ConnectTimeout=12 -o BatchMode=yes -o StrictHostKeyChecking=accept-new $HOST"
RAW=$($SSH '
  ag=$(docker inspect -f "{{.State.Status}}" gridflow-agent 2>/dev/null | tr -d "[:space:]"); ag=${ag:-absent}
  ma=$(docker inspect -f "{{.State.Status}}" gridflow-master 2>/dev/null | tr -d "[:space:]"); ma=${ma:-absent}
  my=$(docker inspect -f "{{.State.Status}}" gridflow-mysql 2>/dev/null | tr -d "[:space:]"); my=${my:-absent}
  sn=$(systemctl is-active snmpd 2>/dev/null | tr -d "[:space:]"); sn=${sn:-inactive}
  web=$(curl -s -o /dev/null -m 5 -w "%{http_code}" http://127.0.0.1:18765/docs 2>/dev/null); web=${web:-000}
  printf "%s|%s|%s|%s|%s" "$ag" "$ma" "$my" "$sn" "$web"
' 2>/dev/null)
if [ -z "$RAW" ]; then
  echo "{\"host\":\"$HOST\",\"role\":\"$ROLE\",\"reachable\":false,\"ok\":false}"
  exit 0
fi
IFS='|' read -r ag ma my sn web <<< "$RAW"
if [ "$ROLE" = master ]; then
  ok=$([ "$ma" = running ] && [ "$my" = running ] && [ "$web" = 200 ] && echo true || echo false)
else
  ok=$([ "$ag" = running ] && [ "$sn" = active ] && echo true || echo false)
fi
cat <<JSON
{"host":"$HOST","role":"$ROLE","reachable":true,"agent":"$ag","master":"$ma","mysql":"$my","snmpd":"$sn","web":"$web","ok":$ok}
JSON

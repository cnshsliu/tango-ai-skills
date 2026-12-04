#!/usr/bin/env bash
# 探测集群中一台候选节点: OS/Ubuntu版本/GPU/docker/python/sudo/磁盘。
# 用法: bash probe_node.sh <ssh_host>   → 输出一行 JSON。
# 要求: 操作电脑可免密 ssh 到该节点(或已配置 ssh)。
set -u
HOST="${1:?用法: probe_node.sh <ssh_host>}"
SSH="ssh -o ConnectTimeout=12 -o BatchMode=yes -o StrictHostKeyChecking=accept-new $HOST"

REMOTE='
os=$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")
ver=$(. /etc/os-release 2>/dev/null; echo "$VERSION_ID")
kernel=$(uname -r)
arch=$(uname -m)
hn=$(hostname)
ip=$(hostname -I 2>/dev/null | awk "{print \$1}")
gpu=$(nvidia-smi --query-gpu=index,name,memory.total --format=csv,noheader,nounits 2>/dev/null | tr "\n" ";" )
docker=$(command -v docker >/dev/null 2>&1 && docker --version 2>/dev/null | head -1 || echo "")
py=$(python3 --version 2>/dev/null || echo "")
sudo=$(sudo -n true 2>/dev/null && echo yes || echo no)
disk=$(df -BG --output=avail / 2>/dev/null | tail -1 | tr -dc "0-9")
nctk=$(command -v nvidia-ctk >/dev/null 2>&1 && echo yes || echo no)
snmpd=$(command -v snmpd >/dev/null 2>&1 && echo yes || echo no)
printf "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s" "$hn" "$ip" "$os" "$ver" "$kernel" "$arch" "$gpu" "$docker" "$py" "$sudo" "$disk" "$nctk"
'
RAW=$($SSH "$REMOTE" 2>/dev/null)
if [ -z "$RAW" ]; then
  echo "{\"host\":\"$HOST\",\"reachable\":false}"
  exit 0
fi
IFS='|' read -r hn ip os ver kernel arch gpu docker py sudo disk nctk <<< "$RAW"
# GPU 列表转 JSON 数组
gpu_json="["
first=1
IFS=';' read -ra CARDS <<< "$gpu"
for c in "${CARDS[@]}"; do
  [ -z "$c" ] && continue
  IFS=',' read -r idx name mem <<< "$c"
  idx=$(echo "$idx"|tr -d ' '); name=$(echo "$name"|sed 's/^ *//;s/ *$//'); mem=$(echo "$mem"|tr -d ' ')
  [ $first -eq 0 ] && gpu_json+=","
  gpu_json+="{\"index\":$idx,\"name\":\"$name\",\"mem_mib\":$mem}"
  first=0
done
gpu_json+="]"
cat <<EOF
{"host":"$HOST","reachable":true,"hostname":"$hn","ip":"$ip","os":"$os","ubuntu_version":"$ver","kernel":"$kernel","arch":"$arch","gpus":$gpu_json,"gpu_count":$(IFS=';' read -ra C<<<"$gpu"; n=0; for x in "${C[@]}"; do [ -n "$x" ]&&n=$((n+1)); done; echo $n),"docker":"$docker","python":"$py","sudo_nopasswd":"$sudo","disk_free_gb":"$disk","nvidia_toolkit":"$nctk"}
EOF
#!/usr/bin/env bash
# 在指定节点部署 GridFlow 被管机 Agent + SNMP 监控。（包内加载应用镜像）
# 从操作电脑运行，SSH 到目标节点。
# 用法: bash deploy_agent.sh <ssh_host> <pkg.tgz> <master_ip> <node_ip> [web_port=18765]
set -euo pipefail
HOST="${1:?ssh_host}"; PKG="${2:?pkg.tgz}"; MASTER="${3:?master_ip}"; NODEIP="${4:?node_ip}"; WEB="${5:-18765}"
[ -f "$PKG" ] || { echo "安装包不存在: $PKG"; exit 1; }
SSH="ssh -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new $HOST"

echo "[agent $HOST] 传输安装包"
scp -q "$PKG" "$HOST:/tmp/gridflow.tgz"

echo "[agent $HOST] 远程部署"
$SSH "MASTER=$MASTER NODEIP=$NODEIP WEB=$WEB bash -s" <<'REMOTE'
set -euo pipefail
mkdir -p ~/gridflow && tar -xzf /tmp/gridflow.tgz -C ~/gridflow --strip-components=1
cd ~/gridflow
SUDO="sudo"; [ "$(id -u)" = 0 ] && SUDO=""
[ "$(id -u)" = 0 ] || sudo -n true 2>/dev/null || { echo "需要 root 或免密 sudo"; exit 1; }

# GPU 运行时 (幂等)
if ! command -v nvidia-ctk >/dev/null 2>&1; then
  $SUDO apt-get update -qq && $SUDO apt-get install -y -qq nvidia-container-toolkit >/dev/null
  $SUDO nvidia-ctk runtime configure --runtime=docker >/dev/null
  $SUDO systemctl reload docker
  $SUDO mkdir -p /etc/cdi && $SUDO nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml >/dev/null 2>&1 || true
fi

# 加载应用镜像 (包内已含)
docker load -i ~/gridflow/gridflow-app.tar >/dev/null

# snmpd + extend 脚本 (部署工件)
command -v snmpd >/dev/null 2>&1 || $SUDO apt-get install -y -qq snmpd snmp >/dev/null
$SUDO mkdir -p /etc/snmp/extend
$SUDO cp snmp/etc/snmp/extend/nvidia snmp/etc/snmp/extend/power snmp/etc/snmp/extend/sysinfo /etc/snmp/extend/
$SUDO chmod +x /etc/snmp/extend/*
[ -f /etc/snmp/snmpd.conf.bak.gf ] || $SUDO cp /etc/snmp/snmpd.conf /etc/snmp/snmpd.conf.bak.gf 2>/dev/null || true
$SUDO tee /etc/snmp/snmpd.conf >/dev/null <<'CONF'
agentAddress udp:0.0.0.0:161
rocommunity public default -V all
view all included .1
sysLocation "GridFlow Cluster"
sysContact "admin@gridflow"
sysServices 72
extend nvidia /etc/snmp/extend/nvidia
extend power /etc/snmp/extend/power
extend sysinfo /etc/snmp/extend/sysinfo
CONF
$SUDO systemctl restart snmpd

# Agent 容器 (host 网络 + nvidia runtime + docker.sock)
docker rm -f gridflow-agent >/dev/null 2>&1 || true
docker run -d --name gridflow-agent --network host --restart unless-stopped \
  --runtime=nvidia -e NVIDIA_VISIBLE_DEVICES=all -e NVIDIA_DRIVER_CAPABILITIES=utility,compute \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -e NEXUS_MASTER=http://$MASTER:$WEB -e NEXUS_SERVER_IP=$NODEIP \
  gridflow-app:latest python -u -m agent.nexus_agent >/dev/null
sleep 8
echo "AGENT_DONE node_ip=$NODEIP master=$MASTER:$WEB agent=$(docker inspect -f '{{.State.Status}}' gridflow-agent)"
REMOTE
echo "[agent $HOST] 完成"
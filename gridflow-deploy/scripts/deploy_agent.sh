#!/usr/bin/env bash
# 离线部署 GridFlow 被管机 Agent + SNMP：操作电脑复制包到节点，节点【离线】安装，装完清理复制包。
# 节点不联网下载。用法: deploy_agent.sh <ssh_host> <pkg.tgz> <artifacts_dir> <master_ip> <node_ip> [web=18765]
set -euo pipefail
HOST="${1:?ssh_host}"; PKG="${2:?pkg.tgz}"; ART="${3:?artifacts_dir}"; MASTER="${4:?master_ip}"; NODEIP="${5:?node_ip}"; WEB="${6:-18765}"
[ -f "$PKG" ] || { echo "安装包不存在: $PKG"; exit 1; }
[ -d "$ART/debs" ] || { echo "缺少 $ART/debs（先跑 prepare_artifacts.sh）"; exit 1; }
SSH="ssh -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new $HOST"

echo "[agent $HOST] 复制安装包/deb 到节点（离线安装）"
$SSH 'mkdir -p /tmp/gf-install'
scp -q "$PKG" "$HOST:/tmp/gf-install/gridflow.tgz"
# deb 打包成单个 tar 一次传输（避免逐文件 scp 高延迟）
tar -czf "/tmp/gf-debs-$$.tar.gz" -C "$ART/debs" docker base
scp -q "/tmp/gf-debs-$$.tar.gz" "$HOST:/tmp/gf-install/debs.tar.gz"
rm -f "/tmp/gf-debs-$$.tar.gz"
$SSH 'mkdir -p /tmp/gf-install/debs && tar -xzf /tmp/gf-install/debs.tar.gz -C /tmp/gf-install/debs && rm -f /tmp/gf-install/debs.tar.gz' 

echo "[agent $HOST] 远程离线安装"
$SSH "MASTER=$MASTER NODEIP=$NODEIP WEB=$WEB bash -s" <<'REMOTE'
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

# GPU 运行时
if command -v nvidia-ctk >/dev/null 2>&1; then
  $SUDO nvidia-ctk runtime configure --runtime=docker >/dev/null
  $SUDO systemctl reload docker
  $SUDO mkdir -p /etc/cdi && $SUDO nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml >/dev/null 2>&1 || true
fi

# 离线加载应用镜像
docker load -i ~/gridflow/gridflow-app.tar >/dev/null

# snmpd 配置（脚本来自安装包）
$SUDO mkdir -p /etc/snmp/extend
$SUDO cp ~/gridflow/snmp/etc/snmp/extend/nvidia ~/gridflow/snmp/etc/snmp/extend/power ~/gridflow/snmp/etc/snmp/extend/sysinfo /etc/snmp/extend/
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

# Agent 容器
docker rm -f gridflow-agent >/dev/null 2>&1 || true
docker run -d --name gridflow-agent --network host --restart unless-stopped \
  --runtime=nvidia -e NVIDIA_VISIBLE_DEVICES=all -e NVIDIA_DRIVER_CAPABILITIES=utility,compute \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -e NEXUS_MASTER=http://$MASTER:$WEB -e NEXUS_SERVER_IP=$NODEIP \
  gridflow-app:latest python -u -m agent.nexus_agent >/dev/null
sleep 8

# 清理节点上复制的安装包（镜像已加载、deb 已装、snmp 脚本已装到 /etc）
rm -rf /tmp/gf-install
rm -f ~/gridflow/gridflow-app.tar
echo "AGENT_DONE node_ip=$NODEIP master=$MASTER:$WEB agent=$(docker inspect -f '{{.State.Status}}' gridflow-agent)（已清理节点复制包）"
REMOTE
# 完成自检：完备性检查通过才算成功
DIR="$(cd "$(dirname "$0")" && pwd)"
chk=$(bash "$DIR/check_node.sh" "$HOST" agent 2>/dev/null)
if echo "$chk" | grep -q '"ok":true'; then echo "AGENT_VERIFIED ok:true"; else echo "AGENT_VERIFY_FAIL: $chk"; exit 1; fi
#!/usr/bin/env bash
# 离线安装 NVIDIA 驱动（节点无可用驱动时）：复制 deb → dpkg → dkms 编译 → 重启 → 等待 → 验证。
# 驱动包由操作电脑下载（prepare_artifacts.sh，含匹配节点内核的 linux-headers）。
# 用法: bash install_driver.sh <ssh_host> <artifacts_dir>
set -uo pipefail
HOST="${1:?ssh_host}"; ART="${2:?artifacts_dir}"
SSH="ssh -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new $HOST"
[ -d "$ART/debs/nvidia" ] || { echo "缺少 $ART/debs/nvidia（先跑 prepare_artifacts.sh）"; exit 1; }

# 已有可用驱动则跳过
if $SSH 'nvidia-smi >/dev/null 2>&1'; then
  echo "DRIVER_SKIP ${HOST}（驱动已就绪）"; exit 0
fi

echo "[driver $HOST] 复制驱动 deb 并离线安装"
$SSH 'mkdir -p /tmp/gf-nvidia'
scp -q "$ART"/debs/nvidia/*.deb "$HOST:/tmp/gf-nvidia/"
$SSH '
  SUDO="sudo"; [ "$(id -u)" = 0 ] && SUDO=""
  $SUDO dpkg -i /tmp/gf-nvidia/*.deb >/dev/null 2>&1 || true
  $SUDO dpkg --configure -a >/dev/null 2>&1 || true
  $SUDO dkms autoinstall >/dev/null 2>&1 || true
  rm -rf /tmp/gf-nvidia
'

echo "[driver $HOST] 重启节点以加载驱动内核模块"
$SSH 'SUDO="sudo"; [ "$(id -u)" = 0 ] && SUDO=""; $SUDO reboot' >/dev/null 2>&1 || true

# 1) 等待节点下线（确认真的开始重启，避免误判）
echo "[driver $HOST] 等待节点下线…"
down=0
for i in $(seq 1 36); do          # 最多 180s
  if ! $SSH 'true' >/dev/null 2>&1; then down=1; break; fi
  sleep 5
done
[ "$down" = 1 ] && echo "[driver $HOST] 节点已下线" || echo "[driver $HOST] 警告:未检测到下线(可能重启极快或未触发)"

# 2) 等待节点重新上线
echo "[driver $HOST] 等待节点重新上线…"
back=0
for i in $(seq 1 72); do          # 最多 360s
  if $SSH 'true' >/dev/null 2>&1; then back=1; break; fi
  sleep 5
done
if [ "$back" != 1 ]; then echo "DRIVER_FAIL ${HOST}（重启后未恢复 SSH，请人工检查节点）"; exit 1; fi
echo "[driver $HOST] 节点已重新上线"
sleep 8                            # 待系统服务就绪

# 3) 验证驱动可用
if $SSH 'nvidia-smi >/dev/null 2>&1'; then
  echo "DRIVER_OK ${HOST}（驱动安装并验证成功）"
else
  echo "DRIVER_FAIL ${HOST}（重启后 nvidia-smi 仍不可用，检查内核 headers 是否匹配）"; exit 1
fi

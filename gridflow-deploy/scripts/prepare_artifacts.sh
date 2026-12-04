#!/usr/bin/env bash
# 在【操作电脑】下载所有节点所需安装包（docker 镜像 + apt deb 及依赖），供离线复制到节点。
# 节点同内网可能不联网，禁止节点自行下载（含 docker 也由操作电脑下载后离线安装）。需操作电脑有 docker。
# 用法: bash prepare_artifacts.sh [输出目录=./gridflow-artifacts] [内核版本...]
#   内核版本来自节点探测(uname -r)，用于下载匹配的 linux-headers 供驱动 dkms 编译。
# 产物: mysql.tar(镜像) debs/docker/(docker.io及依赖) debs/base/(snmpd/snmp/nvidia-container-toolkit及依赖)
#       应用镜像 gridflow-app.tar 由安装包提供。
set -euo pipefail
OUT="${1:-./gridflow-artifacts}"; shift || true
KERNELS="$*"   # 节点内核版本列表(可空)
mkdir -p "$OUT/debs/docker" "$OUT/debs/base" "$OUT/debs/nvidia"
OUT="$(cd "$OUT" && pwd)"
MIRROR="docker.m.daocloud.io/library"
command -v docker >/dev/null || { echo "操作电脑需安装 docker"; exit 1; }

echo "[1/4] 下载 MySQL 镜像 (linux/amd64)"
docker pull --platform linux/amd64 "$MIRROR/mysql:8.0" >/dev/null 2>&1 || docker pull --platform linux/amd64 mysql:8.0
docker tag "$MIRROR/mysql:8.0" gridflow-mysql:8.0 2>/dev/null || true
docker save gridflow-mysql:8.0 -o "$OUT/mysql.tar"
echo "  mysql.tar: $(du -h "$OUT/mysql.tar" | awk '{print $1}')"

echo "[2/4] 下载 ubuntu:22.04 基础镜像"
docker pull --platform linux/amd64 "$MIRROR/ubuntu:22.04" >/dev/null 2>&1 || docker pull --platform linux/amd64 ubuntu:22.04

echo "[3/4] 下载 docker.io 及依赖 (节点缺 docker 时离线安装)"
docker run --rm --platform linux/amd64 -v "$OUT/debs/docker:/debs" "$MIRROR/ubuntu:22.04" bash -c '
  set -e; export DEBIAN_FRONTEND=noninteractive
  rm -f /etc/apt/apt.conf.d/docker-clean
  apt-get update -qq
  apt-get install -y -qq --download-only docker.io >/dev/null 2>&1
  cp -n /var/cache/apt/archives/*.deb /debs/ 2>/dev/null || true
'
echo "  docker debs: $(ls "$OUT/debs/docker"/*.deb 2>/dev/null | wc -l | tr -d ' ')"

echo "[4/4] 下载 snmpd/snmp/nvidia-container-toolkit 及依赖"
docker run --rm --platform linux/amd64 -v "$OUT/debs/base:/debs" "$MIRROR/ubuntu:22.04" bash -c '
  set -e; export DEBIAN_FRONTEND=noninteractive
  rm -f /etc/apt/apt.conf.d/docker-clean
  apt-get update -qq
  apt-get install -y -qq curl gnupg ca-certificates >/dev/null 2>&1
  apt-get install -y -qq --download-only snmpd snmp >/dev/null 2>&1
  curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
  curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
    | sed "s#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g" \
    > /etc/apt/sources.list.d/nvidia-container-toolkit.list
  apt-get update -qq
  apt-get install -y -qq --download-only nvidia-container-toolkit >/dev/null 2>&1
  cp -n /var/cache/apt/archives/*.deb /debs/ 2>/dev/null || true
'
echo "  base debs: $(ls "$OUT/debs/base"/*.deb 2>/dev/null | wc -l | tr -d ' ')"
echo "[5/5] 下载 NVIDIA 驱动 (nvidia-driver-580) 及依赖 + 编译工具 + 节点内核 headers"
KARG="$KERNELS"
docker run --rm --platform linux/amd64 -v "$OUT/debs/nvidia:/debs" -e KARG="$KARG" "$MIRROR/ubuntu:22.04" bash -c '
  set -e; export DEBIAN_FRONTEND=noninteractive
  rm -f /etc/apt/apt.conf.d/docker-clean
  apt-get update -qq
  apt-get install -y -qq --download-only nvidia-driver-580 dkms gcc make >/dev/null 2>&1
  for k in $KARG; do
    apt-get install -y -qq --download-only "linux-headers-$k" >/dev/null 2>&1 || echo "  警告: 无 linux-headers-$k 包"
  done
  cp -n /var/cache/apt/archives/*.deb /debs/ 2>/dev/null || true
'
echo "  nvidia debs: $(ls "$OUT/debs/nvidia"/*.deb 2>/dev/null | wc -l | tr -d ' ')"
echo "完成: $OUT （mysql.tar + debs/docker + debs/base + debs/nvidia；应用镜像在安装包内）"

# ── 完成自检：产物齐全才判通过 ──
echo "[自检] 校验离线包完整性"
fail=0
[ -s "$OUT/mysql.tar" ] && echo "  OK mysql.tar" || { echo "  FAIL mysql.tar 缺失/空"; fail=1; }
for g in docker base nvidia; do
  n=$(ls "$OUT/debs/$g"/*.deb 2>/dev/null | wc -l | tr -d ' ')
  [ "$n" -gt 0 ] && echo "  OK debs/$g ($n)" || { echo "  FAIL debs/$g 为空"; fail=1; }
done
if [ "$fail" = 0 ]; then echo "PREPARE_OK"; else echo "PREPARE_FAIL（产物不全，勿继续部署）"; exit 1; fi

#!/usr/bin/env bash
# 在【操作电脑】下载所有节点所需安装包（docker 镜像 + apt deb 及依赖），供离线复制到节点。
# 节点同内网可能不联网，禁止节点自行下载。需操作电脑有 docker。
# 用法: bash prepare_artifacts.sh [输出目录=./gridflow-artifacts]
# 产物: mysql.tar(镜像) debs/(snmpd/snmp/nvidia-container-toolkit 及依赖 .deb)
#       应用镜像 gridflow-app.tar 由安装包提供, 不在此重复。
set -euo pipefail
OUT="${1:-./gridflow-artifacts}"
mkdir -p "$OUT/debs"
OUT="$(cd "$OUT" && pwd)"
MIRROR="docker.m.daocloud.io/library"
command -v docker >/dev/null || { echo "操作电脑需安装 docker"; exit 1; }

echo "[1/3] 下载 MySQL 镜像 (linux/amd64)"
docker pull --platform linux/amd64 "$MIRROR/mysql:8.0" >/dev/null 2>&1 || docker pull --platform linux/amd64 mysql:8.0
docker tag "$MIRROR/mysql:8.0" gridflow-mysql:8.0 2>/dev/null || true
docker save gridflow-mysql:8.0 -o "$OUT/mysql.tar"
echo "  mysql.tar: $(du -h "$OUT/mysql.tar" | awk '{print $1}')"

echo "[2/3] 在 ubuntu:22.04(amd64) 容器内下载 apt 包及依赖 (snmpd/snmp/nvidia-container-toolkit)"
docker pull --platform linux/amd64 "$MIRROR/ubuntu:22.04" >/dev/null 2>&1 || docker pull --platform linux/amd64 ubuntu:22.04
docker run --rm --platform linux/amd64 -v "$OUT/debs:/debs" "$MIRROR/ubuntu:22.04" bash -c '
  set -e
  export DEBIAN_FRONTEND=noninteractive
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
echo "  debs 数量: $(ls "$OUT/debs"/*.deb 2>/dev/null | wc -l | tr -d ' ')"

echo "[3/3] 完成"
echo "离线包目录: $OUT"
echo "  mysql.tar + debs/  （应用镜像 gridflow-app.tar 在安装包内）"
echo "部署时将这些复制到各节点离线安装，节点无需联网。"

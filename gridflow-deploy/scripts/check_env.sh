#!/usr/bin/env bash
# 检查"操作电脑"(运行 Tango 的机器)是否具备部署条件。
# 重点: 网络下载能力(需下载 docker 镜像/python 包/系统软件)。
# 用法: bash check_env.sh   → 输出每项 PASS/FAIL，末尾 SUMMARY。
set -u
ok=0; fail=0
chk(){ if eval "$2" >/dev/null 2>&1; then echo "PASS  $1"; ok=$((ok+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

echo "== 操作电脑环境检查 =="
chk "操作系统 (Linux/macOS)" "[ \"$(uname)\" = Linux ] || [ \"$(uname)\" = Darwin ]"
chk "ssh 客户端" "command -v ssh"
chk "scp" "command -v scp"
chk "tar" "command -v tar"
chk "sha256 校验工具" "command -v shasum || command -v sha256sum"
chk "curl" "command -v curl"

echo "== 网络下载能力 (部署需联网拉取镜像与依赖) =="
net(){ code=$(curl -s -m 12 -o /dev/null -w "%{http_code}" "$2" 2>/dev/null); if [ -n "$code" ] && [ "$code" != "000" ]; then echo "PASS  $1 (HTTP $code)"; ok=$((ok+1)); else echo "FAIL  $1 (无法连接)"; fail=$((fail+1)); fi; }
net "可达 PyPI (pypi.org)" "https://pypi.org/simple/"
net "可达 Docker 镜像源 (daocloud)" "https://docker.m.daocloud.io/v2/"
net "可达 GitHub (github.com)" "https://github.com"
net "可达 npm (registry.npmjs.org)" "https://registry.npmjs.org"

echo "== SUMMARY =="
echo "pass=$ok fail=$fail"
if [ "$fail" -gt 0 ]; then
  echo "RESULT=NOT_READY 请先解决 FAIL 项(尤其网络下载能力)再继续。"
  exit 1
fi
echo "RESULT=READY"
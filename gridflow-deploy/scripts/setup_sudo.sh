#!/usr/bin/env bash
# 为节点用户配置免密 sudo（前提：该用户已有 sudo 权限，只是需要密码）。
# 从 stdin 读取一次 sudo 密码，写入 /etc/sudoers.d/<user> NOPASSWD 规则（visudo 校验）。
# 用法: printf '%s\n' '<sudo密码>' | bash setup_sudo.sh <ssh_host>
# 安全: 密码经 stdin 传入，不落命令行/日志。完全无 sudo 权限的用户无法用此脚本提权。
set -u
HOST="${1:?用法: setup_sudo.sh <ssh_host>}"
SSH="ssh -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new $HOST"
PW=$(cat)
[ -n "$PW" ] || { echo "需从 stdin 提供 sudo 密码" >&2; exit 2; }

# 已是 root 或免密 sudo 则无需配置
MODE=$($SSH 'if [ "$(id -u)" = 0 ]; then echo root; elif sudo -n true 2>/dev/null; then echo nopasswd; else echo needpw; fi' 2>/dev/null)
case "$MODE" in
  root|nopasswd) echo "无需配置（${MODE}）"; exit 0;;
esac

printf '%s\n' "$PW" | $SSH 'U=$(id -un); sudo -S -p "" sh -c "echo \"$U ALL=(ALL) NOPASSWD:ALL\" > /etc/sudoers.d/$U && chmod 440 /etc/sudoers.d/$U && visudo -cf /etc/sudoers.d/$U"' 2>/tmp/setup_sudo_err.txt
RC=$?
if [ $RC -ne 0 ]; then
  echo "配置失败（密码错误或无 sudo 权限）：" >&2
  grep -iv "password" /tmp/setup_sudo_err.txt | head -3 >&2
  exit 1
fi
# 验证免密生效
if $SSH 'sudo -n true' 2>/dev/null; then
  echo "免密 sudo 配置成功"
else
  echo "配置后仍无法免密 sudo，请检查" >&2; exit 1
fi
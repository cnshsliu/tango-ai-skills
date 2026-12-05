#!/usr/bin/env bash
# 批量配置免密 sudo：读节点文件(user@IP) + 一次密码(stdin)，逐台自动配置 NOPASSWD。
# 最大限度减少人工：用户只需提供一次 sudo 密码（各节点相同即可），技能批量搞定。
# 用法: printf '%s\n' '<sudo密码>' | bash setup_sudo_batch.sh <nodes_file>
# 仅对"有 sudo 但需密码"的节点有效；完全无 sudo 的节点须管理员授予（无法自动）。
set -u
FILE="${1:?用法: setup_sudo_batch.sh <nodes_file>}"
PW=$(cat)
[ -n "$PW" ] || { echo "需从 stdin 提供 sudo 密码" >&2; exit 2; }
DIR="$(cd "$(dirname "$0")" && pwd)"
ok=0; fail=0; skip=0
while IFS= read -r line || [ -n "$line" ]; do
  h=$(printf '%s' "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  [ -z "$h" ] && continue
  case "$h" in \#*) continue;; esac
  out=$(printf '%s\n' "$PW" | bash "$DIR/setup_sudo.sh" "$h" 2>&1)
  if echo "$out" | grep -q "无需配置"; then
    echo "SKIP ${h}（已免密/root）"; skip=$((skip+1))
  elif echo "$out" | grep -q "配置成功"; then
    echo "OK   $h"; ok=$((ok+1))
  else
    echo "FAIL ${h}（无 sudo 权限或密码错误，需管理员授予）"; fail=$((fail+1))
  fi
done < "$FILE"
echo "汇总: 新配置 $ok, 已免密 $skip, 失败 $fail"
[ "$fail" -eq 0 ]

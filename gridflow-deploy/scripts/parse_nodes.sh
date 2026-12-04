#!/usr/bin/env bash
# 校验集群节点清单文件: 一行一个 user@IP/主机名, 空行与 # 注释行跳过, 逐行校验格式。
# 用法: bash parse_nodes.sh <nodes_file>
# 输出: 合法节点(一行一个, 保持文件顺序, 第一个为主节点)→ stdout; 统计与非法行 → stderr。有非法行或无合法节点则 exit 1。
set -u
FILE="${1:?用法: parse_nodes.sh <nodes_file>}"
[ -f "$FILE" ] || { echo "文件不存在: $FILE" >&2; exit 2; }
valid=0; invalid=0; lineno=0
while IFS= read -r line || [ -n "$line" ]; do
  lineno=$((lineno+1))
  trimmed="$(printf '%s' "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  [ -z "$trimmed" ] && continue
  case "$trimmed" in \#*) continue;; esac
  if printf '%s' "$trimmed" | grep -Eq '^[^@[:space:]]+@[^@[:space:]]+$'; then
    printf '%s\n' "$trimmed"
    valid=$((valid+1))
  else
    echo "第 $lineno 行格式错误(应为 user@IP): $trimmed" >&2
    invalid=$((invalid+1))
  fi
done < "$FILE"
echo "合法节点 $valid 个, 非法行 $invalid 个" >&2
[ "$invalid" -eq 0 ] || exit 1
[ "$valid" -gt 0 ] || { echo "无合法节点" >&2; exit 1; }
exit 0

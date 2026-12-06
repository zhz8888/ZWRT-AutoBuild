#!/usr/bin/env bash
# 清理 ci-artifact 历史分支，只保留最近若干个。
#
# 用法: prune-branches.sh <仓库全名> <保留个数>
#
# 分支名形如 ci-artifact/YYYYMMDD-HHmmss，按名称倒序即按时间倒序，
# 因此保留字典序最大的前 N 个，其余删除。
set -euo pipefail

REPO="${1:?用法: prune-branches.sh <仓库全名> <保留个数>}"
KEEP="${2:?用法: prune-branches.sh <仓库全名> <保留个数>}"

case "$KEEP" in
  ''|*[!0-9]*) echo "::error::保留个数必须是非负整数: $KEEP"; exit 1 ;;
esac

# 列出全部 ci-artifact 分支，按名称倒序（最新的在前）
mapfile -t branches < <(gh api --paginate \
  "repos/$REPO/branches?per_page=100" \
  --jq '.[].name | select(startswith("ci-artifact/"))' \
  | sort -r)

echo "现有 ci-artifact 分支 ${#branches[@]} 个，保留最近 $KEEP 个"

if [ "${#branches[@]}" -le "$KEEP" ]; then
  echo "无需清理"
  exit 0
fi

for b in "${branches[@]:$KEEP}"; do
  echo "删除旧分支: $b"
  gh api -X DELETE "repos/$REPO/git/refs/heads/$b" \
    || echo "::warning::删除 $b 失败，跳过"
done

echo "清理完成，剩余 $((${#branches[@]} < KEEP ? ${#branches[@]} : KEEP)) 个"

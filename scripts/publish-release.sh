#!/usr/bin/env bash
# 创建或替换 GitHub Release，并上传全部产物。
#
# 用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>
set -euo pipefail

ASSETS="$(cd "${1:?用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>}" && pwd)"
TAG="${2:?用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>}"
NAME="${3:?用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>}"
REPO="${4:?用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>}"

# 同名标签已存在时先删除，实现"覆盖发布"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  echo "发布 $TAG 已存在，将替换其产物"
  gh release delete "$TAG" --repo "$REPO" --yes --cleanup-tag \
    || gh release delete "$TAG" --repo "$REPO" --yes
fi

mapfile -t files < <(find "$ASSETS" -type f ! -name README.md | sort)

gh release create "$TAG" \
  --repo "$REPO" \
  --title "$NAME" \
  --notes-file "$ASSETS/README.md" \
  --latest \
  "${files[@]}"

echo "已发布 https://github.com/$REPO/releases/tag/$TAG"

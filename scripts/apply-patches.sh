#!/usr/bin/env bash
# 按文件名顺序对 ZWRT 源码树应用 scripts/patches/ 下的本地补丁。
# 用法: apply-patches.sh <ZWRT 源码目录>
set -euo pipefail

ROOT="$(cd "${1:?用法: apply-patches.sh <ZWRT 源码目录>}" && pwd)"
PATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/patches"

if [ ! -d "$PATCH_DIR" ]; then
  echo "没有 patches 目录，跳过"
  exit 0
fi

cd "$ROOT"

# git apply 需要位于 git 仓库，否则退回 patch 命令。
if git rev-parse --git-dir >/dev/null 2>&1; then
  APPLY="git apply"
  CHECK="git apply --check"
  RCHECK="git apply --reverse --check"
else
  APPLY="patch -p1 -s"
  CHECK="patch -p1 --dry-run -s -f"
  RCHECK="patch -p1 -R --dry-run -s -f"
fi

applied=0
skipped=0
failed=0

shopt -s nullglob
for patch in "$PATCH_DIR"/*.patch; do
  name="$(basename "$patch")"

  # 先检查能否应用，避免 git apply 中途失败留下半改状态
  if $CHECK "$patch" >/dev/null 2>&1; then
    $APPLY "$patch"
    echo "已应用: $name"
    applied=$((applied + 1))
    continue
  fi

  # 正向检查失败时，用反向检查区分已应用与冲突。
  if $RCHECK "$patch" >/dev/null 2>&1; then
    echo "已存在，跳过: $name"
    skipped=$((skipped + 1))
  else
    echo "::error::补丁无法应用: $name"
    echo "上游可能已改动相关文件，需要重新生成补丁"
    failed=$((failed + 1))
  fi
done

echo "补丁结果: 应用 $applied 个，已存在 $skipped 个，失败 $failed 个"

if [ "$failed" -gt 0 ]; then
  exit 1
fi

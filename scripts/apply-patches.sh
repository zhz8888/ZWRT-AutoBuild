#!/usr/bin/env bash
# 应用 ZWRT next（v4.0）源码树所需的本地修正补丁。
#
# 用法: apply-patches.sh <ZWRT 源码目录>
#
# 上游 next 已修复 master 时代的内核 7.3 kmod FILES/DEPENDS 缺陷和
# distfeeds target 源问题，对应补丁已删除。当前保留三类：
#   * fix-luci-missing-buildpackage.patch  13 个 luci 包缺 BuildPackage 调用
#   * remove-luci-theme-design.patch       三处 DEVICE_PACKAGES 移除 design 主题
#   * fix-fwupdate-verify-signed-releases.patch  fwupdate 签名验签（本仓库功能）
#
# 这里不改上游源码，只按顺序应用 scripts/patches/ 下的补丁；已应用则跳过，
# 上游改动导致冲突则明确报错而非静默跳过。
set -euo pipefail

ROOT="$(cd "${1:?用法: apply-patches.sh <ZWRT 源码目录>}" && pwd)"
PATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/patches"

if [ ! -d "$PATCH_DIR" ]; then
  echo "没有 patches 目录，跳过"
  exit 0
fi

cd "$ROOT"

# git apply 需要在 git 仓库里工作；检出方式变化时退回 patch 命令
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

  # 不能应用有两种可能：已经打过（正常），或上游改动导致冲突（需关注）。
  # 用反向检查区分：能反向应用说明补丁已在树上。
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

#!/usr/bin/env bash
# 把固件镜像、全量 kmod 与全量 Target 软件包推送到本仓库的 ci-artifact 分支。
#
# 用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>
#
# 分支目录布局完全对齐 immortalwrt 官方软件仓库：
#
#   targets/zte/zx279133/
#   ├── <固件镜像>                       squashfs-sysupgrade.bin / initramfs.itb / profiles.json 等
#   ├── packages/                        Target 软件包（非 kmod 的 .apk）+ packages.adb
#   └── kmods/<内核版本>-<发布号>-<vermagic>/
#       ├── kmod-*.apk
#       └── packages.adb
#
# 与官方一致之处：kmods 子目录名由内核版本、发布号与 vermagic 三段拼成，
# 因为 kmod 只能安装到 vermagic 完全一致的内核上。
set -euo pipefail

# CI 之外（本地复现）没有 GITHUB_OUTPUT，直接引用会让 set -u 报错中断。
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"

SRC="$(cd "${1:?用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>}" && pwd)"
BRANCH="${2:?用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>}"
REPO="${3:?用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>}"

for d in images kmods target; do
  if [ ! -d "$SRC/$d" ] || [ -z "$(find "$SRC/$d" -type f -print -quit)" ]; then
    echo "::error::产物目录 $d 缺失或为空，无法发布分支"
    exit 1
  fi
done

# kmods 目录名需要内核版本、发布号与 vermagic 三段
: "${ZWRT_KVER:?缺少 ZWRT_KVER，无法确定 kmods 目录名}"
KMOD_DIR="${ZWRT_KVER}-${ZWRT_KREL:?缺少 ZWRT_KREL}-${ZWRT_VERMAGIC:?缺少 ZWRT_VERMAGIC}"
echo "kmods 目录名: $KMOD_DIR"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 分支只承载产物，用独立仓库历史，避免污染 main 的提交记录
cd "$WORK"
git init -q -b "$BRANCH"
git config user.name  "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

TARGET_DIR="targets/zte/zx279133"
mkdir -p "$TARGET_DIR/packages" "$TARGET_DIR/kmods/$KMOD_DIR"

# 固件镜像直接放在 targets/zte/zx279133/ 下，与官方 targets 目录一致
cp -a "$SRC/images/." "$TARGET_DIR/"
# Target 软件包与 kmod 分开放，各自带自己的索引。
# SRC/kmods 下按内核版本分子目录，这里把内容展平到官方格式的 kmods/<三段名>/ 下。
# packages.adb 与 index.json 均由 pack-packages.sh 用编译树的 apk 工具生成，
# 这里只负责搬运，不再重建 —— 重建会用到版本可能不同的宿主 apk，
# 且会覆盖掉与软件包版本严格对应的原索引。
cp -a "$SRC/target/." "$TARGET_DIR/packages/"
find "$SRC/kmods" -type f \( -name '*.apk' -o -name 'packages.adb' -o -name 'index.json' \) \
  -exec cp -a {} "$TARGET_DIR/kmods/$KMOD_DIR/" \;

# apk 公钥放在 targets/<目标>/<子目标>/ 下，与 packages/、kmods/ 并列。
# 新镜像已内置同一把公钥；旧镜像需要手动复制到 /etc/apk/keys/。
if [ -s "$SRC/public-key.pem" ]; then
  cp -a "$SRC/public-key.pem" "$TARGET_DIR/"
fi

# 索引缺失不阻断发布，只告警：包仍可按文件名直接取用
for d in "$TARGET_DIR/packages" "$TARGET_DIR/kmods/$KMOD_DIR"; do
  [ -f "$d/packages.adb" ] || echo "::warning::$d 缺少 packages.adb"
  [ -f "$d/index.json" ]   || echo "::warning::$d 缺少 index.json"
done

# 校验和覆盖全部产物文件；排除 .git 与自身，避免自引用
find . -path ./.git -prune -o -type f ! -name sha256sums.txt -print0 \
  | sort -z | xargs -0 sha256sum > sha256sums.txt

{
  echo "# CI 产物 $BRANCH"
  echo ""
  echo "- ZWRT 引用：\`${ZWRT_REF:-unknown}\`"
  echo "- 内核版本：\`$KMOD_DIR\`"
  echo "- 目标架构：\`aarch64_cortex-a53\`"
  echo "- 生成时间：$(TZ=Asia/Shanghai date +%Y-%m-%dT%H:%M:%S%z)"
  echo "- ZWRT 提交：\`${ZWRT_SHA:-unknown}\`"
  echo "- 触发的提交：${GITHUB_SHA:-unknown}"
  echo ""
  echo "## 目录布局"
  echo ""
  echo "对齐 immortalwrt 官方软件仓库：\`targets/<目标>/<子目标>/\` 下放固件，"
  echo "其 \`packages/\` 与 \`kmods/<内核版本>-<发布号>-<vermagic>/\` 分别为 Target 包与内核模块。"
  echo ""
  echo "| 路径 | 文件数 |"
  echo "| :--- | ---: |"
  echo "| \`$TARGET_DIR/\`（固件） | $(find "$TARGET_DIR" -maxdepth 1 -type f | wc -l) |"
  echo "| \`$TARGET_DIR/packages/\` | $(find "$TARGET_DIR/packages" -type f | wc -l) |"
  echo "| \`$TARGET_DIR/kmods/$KMOD_DIR/\` | $(find "$TARGET_DIR/kmods/$KMOD_DIR" -type f | wc -l) |"
  echo ""
  echo "校验和见 \`sha256sums.txt\`。"
} > BUILD-INFO.md

git add -A
git commit -q -m "ci: $BRANCH"

git push --force "https://x-access-token:${GH_TOKEN}@github.com/$REPO.git" "$BRANCH"

echo "已推送分支 $BRANCH 到 $REPO"
echo "branch=$BRANCH" >> "$OUTPUT"

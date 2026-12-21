#!/usr/bin/env bash
# 把固件镜像、全量 kmod 与全量 Target 软件包推送到本仓库的 ci-artifact 分支。
#
# 用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>
#
# 输入目录同时支持多个 target（上游 next/v4.0 的 zte/zx279133 与
# zx279131/generic）：
#   <产物根目录>/images/<board>/<subtarget>/...        collect-images.sh 的产物
#   <产物根目录>/packages/<board>/<subtarget>/...       pack-packages.sh 的产物
#     ├── packages/                                  Target 软件包（非 kmod 的 .apk）+ 索引
#     ├── kmods/<内核版本>-<发布号>-<vermagic>/       内核模块 + 索引
#     └── build-meta.env                             ZWRT_TARGET/KVER/KREL/VERMAGIC
#
# 分支目录布局完全对齐 immortalwrt 官方软件仓库：
#
#   targets/<目标>/<子目标>/
#   ├── <固件镜像>                       squashfs-sysupgrade.bin / initramfs.itb / profiles.json 等
#   ├── packages/                        Target 软件包（非 kmod 的 .apk）+ packages.adb
#   └── kmods/<内核版本>-<发布号>-<vermagic>/
#       ├── kmod-*.apk
#       └── packages.adb
#
# 与官方一致之处：kmods 子目录名由内核版本、发布号与 vermagic 三段拼成，
# 因为 kmod 只能安装到 vermagic 完全一致的内核上。每个 target 的 vermagic
# 不同，kmods 目录必须按 target 分别放置。
set -euo pipefail

# CI 之外（本地复现）没有 GITHUB_OUTPUT，直接引用会让 set -u 报错中断。
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"

SRC="$(cd "${1:?用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>}" && pwd)"
BRANCH="${2:?用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>}"
REPO="${3:?用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>}"

mapfile -t META_FILES < <(find "$SRC/packages" -mindepth 3 -maxdepth 3 -type f -name build-meta.env 2>/dev/null | sort)
if [ "${#META_FILES[@]}" -eq 0 ]; then
  echo "::error::产物目录没有 target 元数据（packages/<board>/<subtarget>/build-meta.env）"
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 分支只承载产物，用独立仓库历史，避免污染 main 的提交记录
cd "$WORK"
git init -q -b "$BRANCH"
git config user.name  "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

TARGETS=()
for meta in "${META_FILES[@]}"; do
  pdir="${meta%/build-meta.env}"
  rel="${pdir#"$SRC/packages/"}"
  if [ ! -d "$SRC/images/$rel" ] || [ -z "$(find "$SRC/images/$rel" -type f -print -quit)" ]; then
    echo "::error::$rel 的固件镜像目录缺失或为空"
    exit 1
  fi
  TARGETS+=("$rel")
done

for rel in "${TARGETS[@]}"; do
  pdir="$SRC/packages/$rel"
  # shellcheck disable=SC1090
  set -a; . "$pdir/build-meta.env"; set +a
  : "${ZWRT_KVER:?缺少 ZWRT_KVER，无法确定 kmods 目录名}"
  : "${ZWRT_KREL:?缺少 ZWRT_KREL}"
  : "${ZWRT_VERMAGIC:?缺少 ZWRT_VERMAGIC}"
  KMOD_DIR="${ZWRT_KVER}-${ZWRT_KREL}-${ZWRT_VERMAGIC}"
  TARGET_DIR="targets/$rel"
  mkdir -p "$TARGET_DIR/packages" "$TARGET_DIR/kmods/$KMOD_DIR"

  # 固件镜像与元数据直接放在 targets/<目标>/<子目标>/ 下
  cp -a "$SRC/images/$rel/." "$TARGET_DIR/"
  cp -a "$pdir/packages/." "$TARGET_DIR/packages/"
  cp -a "$pdir/kmods/$KMOD_DIR/." "$TARGET_DIR/kmods/$KMOD_DIR/"

  if [ -s "$pdir/public-key.pem" ]; then
    cp -a "$pdir/public-key.pem" "$TARGET_DIR/"
  fi

  # 索引缺失不阻断发布，只告警：包仍可按文件名直接取用
  for d in "$TARGET_DIR/packages" "$TARGET_DIR/kmods/$KMOD_DIR"; do
    [ -f "$d/packages.adb" ] || echo "::warning::$d 缺少 packages.adb"
    [ -f "$d/index.json" ]   || echo "::warning::$d 缺少 index.json"
  done
  echo "$rel: 固件 $(find "$TARGET_DIR" -maxdepth 1 -type f | wc -l) 个，包目录 $(find "$TARGET_DIR/packages" -type f | wc -l) 个，kmod $(find "$TARGET_DIR/kmods/$KMOD_DIR" -type f | wc -l) 个"
done

# 校验和覆盖全部产物文件；排除 .git 与自身，避免自引用
find . -path ./.git -prune -o -type f ! -name sha256sums.txt -print0 \
  | sort -z | xargs -0 sha256sum > sha256sums.txt

{
  echo "# CI 产物 $BRANCH"
  echo ""
  echo "- ZWRT 引用：\`${ZWRT_REF:-unknown}\`"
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
  echo "| 目标 | 固件 | packages | kmods |"
  echo "| :--- | ---: | ---: | ---: |"
  for rel in "${TARGETS[@]}"; do
    echo "| \`$rel\` | $(find "targets/$rel" -maxdepth 1 -type f | wc -l) | $(find "targets/$rel/packages" -type f | wc -l) | $(find "targets/$rel/kmods" -type f | wc -l) |"
  done
  echo ""
  echo "校验和见 \`sha256sums.txt\`。"
} > BUILD-INFO.md

git add -A
git commit -q -m "ci: $BRANCH"

# CI 用带临时令牌的 GitHub 地址；回归测试可用 ZWRT_PUSH_URL 指向本地裸仓库。
PUSH_URL="${ZWRT_PUSH_URL:-https://x-access-token:${GH_TOKEN}@github.com/$REPO.git}"
git push --force "$PUSH_URL" "$BRANCH"

echo "已推送分支 $BRANCH 到 $REPO"
echo "branch=$BRANCH" >> "$OUTPUT"

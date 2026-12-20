#!/usr/bin/env bash
# 整理待发布的产物：展平目录、生成校验和、撰写发布说明，并输出发布标签与发布名称。
#
# 用法: compose-release.sh <产物根目录> <发布标签> <发布名称>
#
# GitHub Release 的附件是扁平的，因此把子目录中的文件全部移动到根目录。
# 固件（.bin/.itb）与压缩包（.tar.gz）文件名互不冲突。
set -euo pipefail

# CI 之外（本地复现）没有 GITHUB_OUTPUT，直接引用会让 set -u 报错中断。
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"

ASSET_ARG="${1:?用法: compose-release.sh <产物根目录> <发布标签> <发布名称>}"
case "$ASSET_ARG" in
  /*) ASSET_DIR="$ASSET_ARG" ;;
  *)  ASSET_DIR="$(pwd)/$ASSET_ARG" ;;
esac
mkdir -p "$ASSET_DIR"
ASSETS="$(cd "$ASSET_DIR" && pwd)"

# 该脚本会递归删除产物目录下的所有子目录，拒绝根目录、当前目录和
# Git 仓库根目录，避免把工作树当成发布目录。
case "$(pwd)/" in "$ASSETS"/*) bad_assets=1 ;; *) bad_assets=0 ;; esac
if [ "$ASSETS" = "/" ] || [ "$ASSETS" = "$(pwd)" ] || [ "$bad_assets" -eq 1 ]; then
  echo "::error::拒绝使用危险产物目录: $ASSETS"
  exit 1
fi
if repo_top=$(git -C "$ASSETS" rev-parse --show-toplevel 2>/dev/null) \
   && [ "$ASSETS" = "$repo_top" ]; then
  echo "::error::拒绝使用 Git 仓库根目录作为产物目录: $ASSETS"
  exit 1
fi
TAG="${2:?用法: compose-release.sh <产物根目录> <发布标签> <发布名称>}"
NAME="${3:?用法: compose-release.sh <产物根目录> <发布标签> <发布名称>}"

echo "tag=$TAG" >> "$OUTPUT"
echo "name=$NAME" >> "$OUTPUT"

# 只展平需要发布的文件；packages/ 下的 kmods/ 与 target/ 是给 ci-artifact 分支用的
# 原始包，不进 Release，直接丢弃以免污染附件列表。
find "$ASSETS" -mindepth 2 -type f \
  \( -name '*.bin' -o -name '*.itb' -o -name '*.tar.gz' \
     -o -name 'profiles.json' -o -name '*.manifest' -o -name '*.buildinfo' \
     -o -name 'public-key.pem' \) \
  -exec mv -n {} "$ASSETS/" \;
find "$ASSETS" -mindepth 1 -type d -exec rm -rf {} + 2>/dev/null || true

n=$(find "$ASSETS" -maxdepth 1 -type f ! -name README.md ! -name sha256sums.txt | wc -l)
if [ "$n" -eq 0 ]; then
  echo "::error::没有任何可发布的产物"
  exit 1
fi

# 清单覆盖发布目录里除说明与清单自身以外的全部附件：固件、软件包、
# apk 公钥以及 profiles/buildinfo 元数据。fwupdate 依赖签名后的
# profiles.json 选择与当前设备匹配的镜像，因此元数据也必须有哈希保护。
( cd "$ASSETS" && find . -maxdepth 1 -type f \
    \( -name '*.bin' -o -name '*.itb' -o -name '*.tar.gz' -o -name 'public-key.pem' \
       -o -name 'profiles.json' -o -name '*.manifest' -o -name '*.buildinfo' \) -print0 \
    | sort -z | xargs -0 -r sha256sum > sha256sums.txt )
cat "$ASSETS/sha256sums.txt"

# 提交哈希由 build job 解析后经 build-meta.env 传过来；缺失时降级显示 unknown，
# 不能让发布说明因为取不到哈希而失败。
SHA="${ZWRT_SHA:-unknown}"
SHA_SHORT="${ZWRT_SHA_SHORT:-unknown}"
REF_RESOLVED="${ZWRT_REF_RESOLVED:-${ZWRT_REF:-unknown}}"
KVER="${ZWRT_KVER:-unknown}"

{
  echo "由 \`${ZWRT_REPOSITORY:-unknown}\` 构建。"
  echo ""
  echo "| 项目 | 值 |"
  echo "| :--- | :--- |"
  echo "| ZWRT 引用 | \`${REF_RESOLVED}\` |"
  echo "| 提交哈希 | \`${SHA}\` |"
  echo "| 内核版本 | \`${KVER}\` |"
  echo ""
  echo "* \`*-squashfs-sysupgrade.bin\` / \`*-initramfs.itb\` —— 固件镜像，每台设备一套"
  echo "* \`zwrt-packages-*.tar.gz\` —— 全量 aarch64_cortex-a53 用户态软件包仓库"
  echo "* \`zwrt-kmods-*.tar.gz\` —— 与本次内核编译匹配的全量内核模块仓库"
  echo "* \`public-key.pem\` —— apk 软件包索引签名公钥；旧镜像需放入 \`/etc/apk/keys/\` 才能信任本仓库"
  echo "* \`sha256sums.txt\` / \`sha256sums.txt.sig\` —— 发布清单及其 Ed25519 分离式签名，覆盖以上全部附件与构建元数据"
  echo ""
  echo "固件发布签名与本仓库 apk 索引签名使用不同密钥。下载后请在仓库根目录执行："
  echo ""
  echo "\`bash scripts/verify-release.sh <下载目录>\`；设备端 fwupdate 会在下载和安装前用镜像内置公钥验签。"
  echo ""
  echo "默认 LuCI 主题为 Aurora，luci-theme-bootstrap 保持安装可切换（luci-theme-design 已移除）。"
  echo ""
  echo "\`\`\`"
  ls -l "$ASSETS" | tail -n +2
  echo "\`\`\`"
} > "$ASSETS/README.md"

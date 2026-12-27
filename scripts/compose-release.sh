#!/usr/bin/env bash
# 展平发布产物、生成校验和与发布说明，并输出发布标签与名称。
# 用法: compose-release.sh <产物根目录> <发布标签> <发布名称>
set -euo pipefail

# 本地无 GITHUB_OUTPUT 时回退到 /dev/null，避免 set -u 报错。
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"
PRIMARY_TARGET="${ZWRT_PRIMARY_TARGET:-zte/zx279133}"
PRIMARY_ID="${PRIMARY_TARGET//\//-}"

ASSET_ARG="${1:?用法: compose-release.sh <产物根目录> <发布标签> <发布名称>}"
case "$ASSET_ARG" in
  /*) ASSET_DIR="$ASSET_ARG" ;;
  *)  ASSET_DIR="$(pwd)/$ASSET_ARG" ;;
esac
mkdir -p "$ASSET_DIR"
ASSETS="$(cd "$ASSET_DIR" && pwd)"

# 脚本会递归清理子目录，拒绝根目录、当前目录及其祖先和 Git 仓库根目录。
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

# 将各目标目录的发布文件搬到根目录，非主目标的 profiles/buildinfo 改名隔离。
while IFS= read -r -d '' f; do
  rel="${f#"$ASSETS"/}"
  case "$rel" in
    images/*/*/*)
      rest="${rel#images/}"; target="${rest%/*}"; base="${rel##*/}" ;;
    packages/*/*/*)
      rest="${rel#packages/}"; target="${rest%/*}"; base="${rel##*/}" ;;
    *) continue ;;
  esac
  target_id="${target//\//-}"
  dest="$ASSETS/$base"
  case "$base" in
    profiles.json)
      if [ "$target" != "$PRIMARY_TARGET" ]; then dest="$ASSETS/profiles-$target_id.json"; fi ;;
    config.buildinfo|feeds.buildinfo|version.buildinfo)
      if [ "$target" != "$PRIMARY_TARGET" ]; then dest="$ASSETS/$target_id-$base"; fi ;;
  esac
  if [ -e "$dest" ]; then
    if ! cmp -s "$f" "$dest"; then
      echo "::error::展平产物时文件名冲突且内容不同: $rel -> $dest"
      exit 1
    fi
    # 内容相同的重复附件只保留根目录一份。
    continue
  fi
  mv "$f" "$dest"
# 只展平 images/<board>/<subtarget>/ 与 packages/<board>/<subtarget>/ 顶层的发布附件，原始包目录不参与。
done < <(find "$ASSETS" -mindepth 4 -maxdepth 4 -type f \( -name '*.bin' -o -name '*.itb' -o -name '*.tar.gz' \
     -o -name '*.tar.zst' -o -name 'profiles.json' -o -name '*.manifest' -o -name '*.buildinfo' \
     -o -name 'public-key.pem' \) -print0)

# 平铺输入保持原样，只清理剩余子目录。
find "$ASSETS" -mindepth 1 -type d -exec rm -rf {} + 2>/dev/null || true

n=$(find "$ASSETS" -maxdepth 1 -type f ! -name README.md ! -name sha256sums.txt | wc -l)
if [ "$n" -eq 0 ]; then
  echo "::error::没有任何可发布的产物"
  exit 1
fi

# 清单覆盖除说明与自身外的全部附件；fwupdate 依赖签名后的 profiles.json，元数据也必须纳入。
( cd "$ASSETS" && find . -maxdepth 1 -type f \
    \( -name '*.bin' -o -name '*.itb' -o -name '*.tar.gz' -o -name '*.tar.zst' -o -name 'public-key.pem' \
       -o -name 'profiles.json' -o -name 'profiles-*.json' -o -name '*.manifest' -o -name '*.buildinfo' \) -print0 \
    | sort -z | xargs -0 -r sha256sum > sha256sums.txt )
cat "$ASSETS/sha256sums.txt"

# 构建元数据缺失时降级为 unknown，不阻断发布说明生成。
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
  echo "* \`zwrt-packages-<目标ID>-*.tar.gz\` / \`zwrt-kmods-<目标ID>-*.tar.gz\` —— 每个 target 一套软件包与内核模块仓库"
  echo "* \`zwrt-sdk-*.tar.zst\` / \`zwrt-imagebuilder-*.tar.zst\` / \`zwrt-toolchain-*.tar.zst\` —— 各 target 的 SDK、ImageBuilder 与独立交叉工具链归档"
  echo "* \`profiles.json\`（主目标 zte/zx279133）/ \`profiles-<目标ID>.json\` —— 各目标已签名机型与镜像元数据"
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

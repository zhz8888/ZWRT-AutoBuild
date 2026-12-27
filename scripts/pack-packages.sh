#!/usr/bin/env bash
# 整理软件包与内核模块，产出压缩包、原始包目录、apk 索引及元数据。
# 用法: pack-packages.sh <ZWRT 源码目录> <输出目录>
set -euo pipefail

# 本地无 GITHUB_ENV 时回退到 /dev/null，避免 set -u 报错。
ENVFILE="${GITHUB_ENV:-/dev/null}"

CALLER_PWD="$(pwd)"

ROOT="$(cd "${1:?用法: pack-packages.sh <ZWRT 源码目录> <输出目录>}" && pwd)"
OUT_ARG="${2:?用法: pack-packages.sh <ZWRT 源码目录> <输出目录>}"
case "$OUT_ARG" in
  /*) OUT_DIR="$OUT_ARG" ;;
  *)  OUT_DIR="${CALLER_PWD}/${OUT_ARG}" ;;
esac
mkdir -p "$OUT_DIR"
DIST="$(cd "$OUT_DIR" && pwd)"

# 输出目录会被 rm -rf 清空，拒绝根目录、当前目录、源码树及其祖先。
case "$CALLER_PWD/" in "$DIST"/*) bad_out=1 ;; *) bad_out=0 ;; esac
case "$ROOT/" in "$DIST"/*) bad_out=1 ;; esac
if [ "$DIST" = "/" ] || [ "$DIST" = "$CALLER_PWD" ] || [ "$DIST" = "$ROOT" ] || [ "$bad_out" -eq 1 ]; then
  echo "::error::拒绝使用危险输出目录: $DIST"
  exit 1
fi

ZWRT_TARGET="${ZWRT_TARGET:-zte/zx279133}"
case "$ZWRT_TARGET" in
  zte/zx279133|zx279131/generic) ;;
  *) echo "::error::不支持的 ZWRT_TARGET: $ZWRT_TARGET"; exit 1 ;;
esac
TARGET_ID="${ZWRT_TARGET//\//-}"
ARCH="aarch64_cortex-a53"
TDIR="$ROOT/bin/targets/$ZWRT_TARGET"
STAGE="${RUNNER_TEMP:-/tmp}/zwrt-stage-$TARGET_ID"

cd "$ROOT"
rm -rf "$STAGE" "$DIST"
mkdir -p "$DIST"

# 从内核定义文件读取实际内核版本，用于 kmods 命名与目录层级。
kver=$(python3 -c "
import re, pathlib
t = pathlib.Path('target/linux/generic/kernel-7.3').read_text(encoding='utf-8')
m = re.search(r'LINUX_VERSION-7\\.3\\s*=\\s*(\\.\\d+)', t)
print('7.3' + (m.group(1) if m else ''))
")
# BUILD_DATE 默认取北京时间当天，与固件版本、Release 标签一致。
stamp="${BUILD_DATE:-$(TZ=Asia/Shanghai date +%Y%m%d)}"
if ! printf '%s' "$stamp" | grep -Eq '^[0-9]{8}$'; then
  echo "::error::BUILD_DATE 必须是 YYYYMMDD，实际为 $stamp"
  exit 1
fi

# kmods 目录名沿用官方格式：<内核版本>-<发布号>-<vermagic>。
krel=$(sed -n 's/^LINUX_RELEASE?*= *//p' include/kernel-version.mk 2>/dev/null | head -1)
krel=${krel:-1}
# 必须按当前 target 精确读取 vermagic，避免多 target 共存时取错。
TARGET_CONF="${ZWRT_TARGET//\//_}"
vermagic=$(cat "$ROOT"/build_dir/target-*/"linux-${TARGET_CONF}"/linux-*/.vermagic 2>/dev/null | head -1 || true)
if [ -z "$vermagic" ]; then
  vermagic=$(find "$ROOT/build_dir" -path "*/linux-${TARGET_CONF}/linux-*/.vermagic" -name .vermagic -type f -print -quit 2>/dev/null | xargs -r cat | head -1 || true)
fi
vermagic=${vermagic:-unknown}
KMOD_DIR="$kver-$krel-$vermagic"

echo "目标: $ZWRT_TARGET"
echo "内核版本: $kver"
echo "发布号: $krel"
echo "vermagic: $vermagic"
echo "ZWRT_TARGET=$ZWRT_TARGET" >> "$ENVFILE"
echo "ZWRT_KVER=$kver"         >> "$ENVFILE"
echo "ZWRT_KREL=$krel"         >> "$ENVFILE"
echo "ZWRT_VERMAGIC=$vermagic" >> "$ENVFILE"
echo "ZWRT_STAMP=$stamp"       >> "$ENVFILE"

mkdir -p "$STAGE/packages"
if [ -d "$ROOT/bin/packages" ]; then
  for archdir in "$ROOT"/bin/packages/*/; do
    [ -d "$archdir" ] || continue
    a="$(basename "$archdir")"
    for d in "$archdir"*/; do
      [ -d "$d" ] || continue
      feed="$(basename "$d")"
      mkdir -p "$STAGE/packages/$a/$feed"
      cp -a "$d". "$STAGE/packages/$a/$feed/"
    done
  done
fi

mkdir -p "$STAGE/kmods/$kver" "$STAGE/packages/$ARCH/target"
if [ -d "$TDIR/packages" ]; then
  find "$TDIR/packages" -maxdepth 1 -type f -name 'kmod-*' \
    -exec cp -a {} "$STAGE/kmods/$kver/" \;
  find "$TDIR/packages" -maxdepth 1 -type f ! -name 'kmod-*' ! -name 'packages.adb' \
    -exec cp -a {} "$STAGE/packages/$ARCH/target/" \;
fi

# 优先使用编译树自带的 apk，保持与生成软件包时的版本一致。
APK_BIN="$ROOT/staging_dir/host/bin/apk"
[ -x "$APK_BIN" ] || APK_BIN="$(command -v apk || true)"

# APK_SIGN_KEY 可指定稳定签名密钥，默认使用构建树生成的 private-key.pem。
APK_SIGN_KEY="${APK_SIGN_KEY:-$ROOT/private-key.pem}"
if [ -s "$APK_SIGN_KEY" ]; then
  echo "apk 索引签名密钥: $APK_SIGN_KEY"
else
  echo "::warning::未找到 apk 索引签名密钥 $APK_SIGN_KEY，软件包索引将不签名"
fi

# 复用上游脚本从 packages.adb 派生 index.json，保证格式一致。
INDEX_JSON_PY="$ROOT/scripts/make-index-json.py"

mkindex() {
  dir="$1"
  [ -d "$dir" ] || return 0
  if ! ls "$dir"/*.apk >/dev/null 2>&1; then
    return 0
  fi
  if [ -z "$APK_BIN" ] || [ ! -x "$APK_BIN" ]; then
    echo "::warning::未找到 apk 工具，$dir 缺少 packages.adb 与 index.json 索引"
    return 0
  fi

  local -a sign_args=()
  if [ -s "$APK_SIGN_KEY" ]; then
    sign_args=(--sign-key "$APK_SIGN_KEY")
  fi

  if ! ( cd "$dir" && "$APK_BIN" mkndx --allow-untrusted \
           ${sign_args[@]+"${sign_args[@]}"} \
           --output packages.adb ./*.apk ); then
    echo "::error::生成 packages.adb 失败: $dir"
    return 1
  fi
  if [ ${#sign_args[@]} -gt 0 ]; then
    echo "已生成索引（已签名）: $dir/packages.adb"
  else
    echo "已生成索引（未签名）: $dir/packages.adb"
  fi

  # index.json 是附加产物，生成失败不影响已生成的 packages.adb。
  if [ ! -f "$INDEX_JSON_PY" ]; then
    echo "::warning::未找到 make-index-json.py，$dir 缺少 index.json"
    return 0
  fi
  if [ ! -x "$(command -v python3 || true)" ]; then
    echo "::warning::未找到 python3，$dir 缺少 index.json"
    return 0
  fi
  if ( cd "$dir" \
       && "$APK_BIN" adbdump --format json packages.adb \
       | python3 "$INDEX_JSON_PY" -f apk -a "$ARCH" - > index.json.tmp ); then
    mv "$dir/index.json.tmp" "$dir/index.json"
    echo "已生成索引: $dir/index.json"
  else
    rm -f "$dir/index.json.tmp"
    echo "::warning::生成 index.json 失败: $dir"
  fi
}

mkindex "$STAGE/packages/$ARCH/target"
mkindex "$STAGE/kmods/$kver"

npkg=$(find "$STAGE/packages" -type f -name '*.apk' | wc -l)
nkmod=$(find "$STAGE/kmods" -type f -name '*.apk' | wc -l)
echo "软件包: $npkg 个，内核模块: $nkmod 个"

if [ "$npkg" -eq 0 ] && [ "$nkmod" -eq 0 ]; then
  echo "::error::没有产出任何软件包（make world 退出码见编译步骤）"
  exit 1
fi

# 内核包缺失时 kmod 与镜像均不可用，因此单独校验。
if ! ls "$STAGE/packages/$ARCH/target"/kernel-*.apk >/dev/null 2>&1; then
  echo "::error::缺少内核包 kernel-*.apk，内核构建失败，软件包仓库不可用"
  exit 1
fi
echo "内核包: $(ls "$STAGE/packages/$ARCH/target"/kernel-*.apk | wc -l) 个"

tar -C "$STAGE/packages" -cf - . | gzip -9n > "$DIST/zwrt-packages-$TARGET_ID-$ARCH-$stamp.tar.gz"
tar -C "$STAGE/kmods"    -cf - . | gzip -9n > "$DIST/zwrt-kmods-$TARGET_ID-$kver-$ARCH-$stamp.tar.gz"

mkdir -p "$DIST/packages" "$DIST/kmods/$KMOD_DIR"
cp -a "$STAGE/kmods/$kver/." "$DIST/kmods/$KMOD_DIR/"
cp -a "$STAGE/packages/$ARCH/target/." "$DIST/packages/"

# 随产物发布公钥，旧镜像可手动放入 /etc/apk/keys/ 以信任本仓库。
if [ -s "$ROOT/public-key.pem" ]; then
  cp -a "$ROOT/public-key.pem" "$DIST/public-key.pem"
  echo "已复制 apk 公钥: $DIST/public-key.pem"
fi

# 环境变量不跨 job 共享，元数据随 artifact 上传供后续步骤读取。
{
  echo "ZWRT_TARGET=$ZWRT_TARGET"
  echo "ZWRT_KVER=$kver"
  echo "ZWRT_KREL=$krel"
  echo "ZWRT_VERMAGIC=$vermagic"
  echo "ZWRT_STAMP=$stamp"
  echo "ZWRT_SHA=${ZWRT_SHA:-unknown}"
  echo "ZWRT_SHA_SHORT=${ZWRT_SHA_SHORT:-unknown}"
  echo "ZWRT_REF_RESOLVED=${ZWRT_REF_RESOLVED:-unknown}"
} > "$DIST/build-meta.env"

( cd "$DIST" && sha256sum -- *.tar.gz > sha256sums.txt )
if [ -s "$DIST/public-key.pem" ]; then
  ( cd "$DIST" && sha256sum public-key.pem >> sha256sums.txt )
fi
cat "$DIST/sha256sums.txt"
ls -lh "$DIST"

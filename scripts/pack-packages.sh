#!/usr/bin/env bash
# 整理编译产出的软件包，同时产出两种形态：
#
#   <输出目录>/zwrt-packages-<目标ID>-<架构>-<日期>.tar.gz
#   <输出目录>/zwrt-kmods-<目标ID>-<内核版本>-<架构>-<日期>.tar.gz
#   <输出目录>/packages/*.apk + packages.adb + index.json   Target 软件包原始包（供 ci-artifact 分支）
#   <输出目录>/kmods/<内核版本>-<发布号>-<vermagic>/*.apk   内核模块原始包（供 ci-artifact 分支）
#
# 用法: pack-packages.sh <ZWRT 源码目录> <输出目录>
# 环境变量 ZWRT_TARGET 指定要打包的 target（默认 zte/zx279133）。
# 每个 target 单独执行一次（各自的 vermagic 不同，不能混在一个目录）。
#
# 压缩包内部结构与 OpenWrt 软件源保持一致：
#   packages 包内为 <架构>/<feed>/
#   kmods 包内为 <内核版本>/
set -euo pipefail

# CI 之外（本地复现）没有 GITHUB_ENV，直接引用会让 set -u 报错中断。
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

# 输出目录必须是专用目录。拒绝根目录、当前目录和 ZWRT 源码树，
# 否则后面的 rm -rf 会把仓库或系统目录整个删掉。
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

# 从内核定义文件读取实际内核版本，用于 kmods 命名与目录层级
kver=$(python3 -c "
import re, pathlib
t = pathlib.Path('target/linux/generic/kernel-7.3').read_text(encoding='utf-8')
m = re.search(r'LINUX_VERSION-7\\.3\\s*=\\s*(\\.\\d+)', t)
print('7.3' + (m.group(1) if m else ''))
")
# 与固件版本、Release 标签保持同一北京时间；CI 传入构建 job 的 BUILD_DATE，
# 本地直跑时按北京时间取当天。
stamp="${BUILD_DATE:-$(TZ=Asia/Shanghai date +%Y%m%d)}"
if ! printf '%s' "$stamp" | grep -Eq '^[0-9]{8}$'; then
  echo "::error::BUILD_DATE 必须是 YYYYMMDD，实际为 $stamp"
  exit 1
fi

# 发布号与 vermagic 用于拼出 ci-artifact 分支的 kmods 目录名，
# 与 immortalwrt 官方格式一致：<内核版本>-<发布号>-<vermagic>
krel=$(sed -n 's/^LINUX_RELEASE?*= *//p' include/kernel-version.mk 2>/dev/null | head -1)
krel=${krel:-1}
# build_dir/target-<arch>/linux-<board>_<subtarget>/linux-<版本>/.vermagic。
# 必须按当前 target 精确取，不能通配所有 linux-*：同一源码树先后构建两个 target 时
# 两个 vermagic 都会留在 build_dir，取错会把 kmods 挂到另一目标的内核上。
TARGET_CONF="${ZWRT_TARGET//\//_}"
vermagic=$(cat "$ROOT"/build_dir/target-*/"linux-${TARGET_CONF}"/linux-*/.vermagic 2>/dev/null | head -1 || true)
if [ -z "$vermagic" ]; then
  # 目录名随架构/内核版本变化时退化为在当前 target 的内核构建目录里找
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

# 用户态软件包位于 bin/packages/<架构>/<feed>/，压缩包保持同样的层级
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

# Target 软件包里，kmod-* 归入内核模块仓库，其余归入 Target 软件包
mkdir -p "$STAGE/kmods/$kver" "$STAGE/packages/$ARCH/target"
if [ -d "$TDIR/packages" ]; then
  find "$TDIR/packages" -maxdepth 1 -type f -name 'kmod-*' \
    -exec cp -a {} "$STAGE/kmods/$kver/" \;
  find "$TDIR/packages" -maxdepth 1 -type f ! -name 'kmod-*' ! -name 'packages.adb' \
    -exec cp -a {} "$STAGE/packages/$ARCH/target/" \;
fi

# 为 target/ 与 kmods/ 各生成两份索引：
#   packages.adb  apk 原生索引，固件里的 apk 直接消费
#   index.json    {architecture, packages:{名: 版本}} 扁平表，供自建包服务器快速检索
# 优先用编译树自带的 apk 工具（与生成软件包时同一版本），避免依赖宿主环境。
APK_BIN="$ROOT/staging_dir/host/bin/apk"
[ -x "$APK_BIN" ] || APK_BIN="$(command -v apk || true)"

# 索引签名密钥。构建树在 CONFIG_SIGNED_PACKAGES=y（默认）时会生成
# private-key.pem；CI 通过 APK_SIGN_KEY secret 预置稳定密钥，保证镜像与
# 后续构建的软件包仓库使用同一把公钥，跨构建仍可互信。
APK_SIGN_KEY="${APK_SIGN_KEY:-$ROOT/private-key.pem}"
if [ -s "$APK_SIGN_KEY" ]; then
  echo "apk 索引签名密钥: $APK_SIGN_KEY"
else
  echo "::warning::未找到 apk 索引签名密钥 $APK_SIGN_KEY，软件包索引将不签名"
fi

# 官方用 scripts/make-index-json.py 从 packages.adb 派生 index.json，这里复用同一脚本，
# 保证格式与上游完全一致（version 2，包名已剥离 ABI 版本后缀）。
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

  # index.json 属于附加产物，生成失败不应影响 packages.adb 已就绪这一事实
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

# 内核包是整套产物的地基：没有它，kmod 全部无法安装，镜像也无法生成。
# 单独校验，避免「只有零星几个包」时被当成成功。
if ! ls "$STAGE/packages/$ARCH/target"/kernel-*.apk >/dev/null 2>&1; then
  echo "::error::缺少内核包 kernel-*.apk，内核构建失败，软件包仓库不可用"
  exit 1
fi
echo "内核包: $(ls "$STAGE/packages/$ARCH/target"/kernel-*.apk | wc -l) 个"

# 压缩包形态（供 Release 使用；文件名带目标 ID，两个 target 的包不重名）
tar -C "$STAGE/packages" -cf - . | gzip -9n > "$DIST/zwrt-packages-$TARGET_ID-$ARCH-$stamp.tar.gz"
tar -C "$STAGE/kmods"    -cf - . | gzip -9n > "$DIST/zwrt-kmods-$TARGET_ID-$kver-$ARCH-$stamp.tar.gz"

# 原始包形态（供 ci-artifact 分支，可直接作为软件源使用）
mkdir -p "$DIST/packages" "$DIST/kmods/$KMOD_DIR"
cp -a "$STAGE/kmods/$kver/." "$DIST/kmods/$KMOD_DIR/"
cp -a "$STAGE/packages/$ARCH/target/." "$DIST/packages/"

# 公钥随产物一起发布：旧镜像没有内置这把公钥时，用户可手动放入
# /etc/apk/keys/ 以信任本仓库。同一次构建的镜像已自动包含它。
if [ -s "$ROOT/public-key.pem" ]; then
  cp -a "$ROOT/public-key.pem" "$DIST/public-key.pem"
  echo "已复制 apk 公钥: $DIST/public-key.pem"
fi

# 内核版本、发布号、vermagic 与 ZWRT 提交哈希需跨 job 传递
# （环境变量不共享），写进产物目录随 artifact 一起上传，
# 供 release 与分支发布步骤读取。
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

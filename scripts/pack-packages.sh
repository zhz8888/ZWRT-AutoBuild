#!/usr/bin/env bash
# 把编译产出的软件包整理成两个压缩包：
#   zwrt-packages-<架构>-<日期>.tar.gz   全量用户态软件包仓库
#   zwrt-kmods-<内核版本>-<架构>-<日期>.tar.gz  全量内核模块仓库
#
# 用法: pack-packages.sh <ZWRT 源码目录> <输出目录>
#
# 归档内部结构与 OpenWrt 软件源保持一致：
#   packages 包内为 <架构>/<feed>/
#   kmods 包内为 <内核版本>/
set -euo pipefail

CALLER_PWD="$(pwd)"

ROOT="$(cd "${1:?用法: pack-packages.sh <ZWRT 源码目录> <输出目录>}" && pwd)"
mkdir -p "${CALLER_PWD}/${2:?用法: pack-packages.sh <ZWRT 源码目录> <输出目录>}"
DIST="$(cd "${CALLER_PWD}/$2" && pwd)"
ARCH="aarch64_cortex-a53"
TDIR="$ROOT/bin/targets/zte/zx279133"
STAGE="${RUNNER_TEMP:-/tmp}/zwrt-stage"

cd "$ROOT"
rm -rf "$STAGE" "$DIST"
mkdir -p "$DIST"

# 从内核定义文件读取实际内核版本，用于 kmods 压缩包命名与目录层级
kver=$(python3 -c "
import re, pathlib
t = pathlib.Path('target/linux/generic/kernel-7.3').read_text(encoding='utf-8')
m = re.search(r'LINUX_VERSION-7\\.3\\s*=\\s*(\\.\\d+)', t)
print('7.3' + (m.group(1) if m else ''))
")
stamp=$(date -u +%Y%m%d)
echo "内核版本: $kver"
echo "ZWRT_KVER=$kver"   >> "$GITHUB_ENV"
echo "ZWRT_STAMP=$stamp" >> "$GITHUB_ENV"

# 用户态软件包位于 bin/packages/<架构>/<feed>/，归档保持同样的层级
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

# 目标软件包里，kmod-* 归入内核模块仓库，其余归入用户态仓库
mkdir -p "$STAGE/kmods/$kver" "$STAGE/packages/$ARCH/target"
if [ -d "$TDIR/packages" ]; then
  find "$TDIR/packages" -maxdepth 1 -type f -name 'kmod-*' \
    -exec cp -a {} "$STAGE/kmods/$kver/" \;
  find "$TDIR/packages" -maxdepth 1 -type f ! -name 'kmod-*' \
    -exec cp -a {} "$STAGE/packages/$ARCH/target/" \;
fi

npkg=$(find "$STAGE/packages" -type f | wc -l)
nkmod=$(find "$STAGE/kmods" -type f | wc -l)
echo "软件包: $npkg 个，内核模块: $nkmod 个"

if [ "$npkg" -eq 0 ] && [ "$nkmod" -eq 0 ]; then
  echo "::error::没有产出任何软件包（make world 退出码见编译步骤）"
  exit 1
fi

tar -C "$STAGE/packages" -cf - . | gzip -9n > "$DIST/zwrt-packages-$ARCH-$stamp.tar.gz"
tar -C "$STAGE/kmods"    -cf - . | gzip -9n > "$DIST/zwrt-kmods-$kver-$ARCH-$stamp.tar.gz"

( cd "$DIST" && sha256sum -- *.tar.gz > sha256sums.txt && cat sha256sums.txt )
ls -lh "$DIST"


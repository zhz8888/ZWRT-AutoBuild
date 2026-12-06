#!/usr/bin/env bash
# 整理编译产出的软件包，同时产出两种形态：
#
#   <输出目录>/zwrt-packages-<架构>-<日期>.tar.gz          全量用户态软件包仓库压缩包
#   <输出目录>/zwrt-kmods-<内核版本>-<架构>-<日期>.tar.gz  全量内核模块仓库压缩包
#   <输出目录>/kmods/<内核版本>/*.apk                      内核模块原始包（供 ci-artifact 分支）
#   <输出目录>/target/*.apk                                Target 软件包原始包（供 ci-artifact 分支）
#
# 用法: pack-packages.sh <ZWRT 源码目录> <输出目录>
#
# 压缩包内部结构与 OpenWrt 软件源保持一致：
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

# 从内核定义文件读取实际内核版本，用于 kmods 命名与目录层级
kver=$(python3 -c "
import re, pathlib
t = pathlib.Path('target/linux/generic/kernel-7.3').read_text(encoding='utf-8')
m = re.search(r'LINUX_VERSION-7\\.3\\s*=\\s*(\\.\\d+)', t)
print('7.3' + (m.group(1) if m else ''))
")
stamp=$(date -u +%Y%m%d)

# 发布号与 vermagic 用于拼出 ci-artifact 分支的 kmods 目录名，
# 与 immortalwrt 官方格式一致：<内核版本>-<发布号>-<vermagic>
krel=$(sed -n 's/^LINUX_RELEASE?*= *//p' include/kernel-version.mk 2>/dev/null | head -1)
krel=${krel:-1}
vermagic=$(cat "$ROOT/build_dir/target-*/linux-*/linux-*/.vermagic" 2>/dev/null | head -1 || true)
if [ -z "$vermagic" ]; then
  # 编译产物目录名随架构变化，退化为查找任意 .vermagic
  vermagic=$(find "$ROOT/build_dir" -name .vermagic -type f -print -quit 2>/dev/null | xargs -r cat | head -1 || true)
fi
vermagic=${vermagic:-unknown}

echo "内核版本: $kver"
echo "发布号: $krel"
echo "vermagic: $vermagic"
echo "ZWRT_KVER=$kver"         >> "$GITHUB_ENV"
echo "ZWRT_KREL=$krel"         >> "$GITHUB_ENV"
echo "ZWRT_VERMAGIC=$vermagic" >> "$GITHUB_ENV"
echo "ZWRT_STAMP=$stamp"       >> "$GITHUB_ENV"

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

# 为 target/ 与 kmods/ 各生成一份 packages.adb 索引。
# 优先用编译树自带的 apk 工具（与生成软件包时同一版本），避免依赖宿主环境。
APK_BIN="$ROOT/staging_dir/host/bin/apk"
[ -x "$APK_BIN" ] || APK_BIN="$(command -v apk || true)"

mkindex() {
  dir="$1"
  [ -d "$dir" ] || return 0
  if ! ls "$dir"/*.apk >/dev/null 2>&1; then
    return 0
  fi
  if [ -n "$APK_BIN" ] && [ -x "$APK_BIN" ]; then
    ( cd "$dir" && "$APK_BIN" mkndx --allow-untrusted --output packages.adb ./*.apk ) \
      && echo "已生成索引: $dir/packages.adb" \
      || echo "::warning::生成索引失败: $dir"
  else
    echo "::warning::未找到 apk 工具，$dir 缺少 packages.adb 索引"
  fi
}

mkindex "$STAGE/packages/$ARCH/target"
mkindex "$STAGE/kmods/$kver"

npkg=$(find "$STAGE/packages" -type f | wc -l)
nkmod=$(find "$STAGE/kmods" -type f | wc -l)
echo "软件包: $npkg 个，内核模块: $nkmod 个"

if [ "$npkg" -eq 0 ] && [ "$nkmod" -eq 0 ]; then
  echo "::error::没有产出任何软件包（make world 退出码见编译步骤）"
  exit 1
fi

# 压缩包形态（供 Release 使用）
tar -C "$STAGE/packages" -cf - . | gzip -9n > "$DIST/zwrt-packages-$ARCH-$stamp.tar.gz"
tar -C "$STAGE/kmods"    -cf - . | gzip -9n > "$DIST/zwrt-kmods-$kver-$ARCH-$stamp.tar.gz"

# 原始包形态（供 ci-artifact 分支，可直接作为软件源使用）
cp -a "$STAGE/kmods" "$DIST/kmods"
mkdir -p "$DIST/target"
cp -a "$STAGE/packages/$ARCH/target/." "$DIST/target/"

# 内核版本、发布号、vermagic 与 ZWRT 提交哈希需跨 job 传递
# （环境变量不共享），写进产物目录随 artifact 一起上传，
# 供 release 与分支发布步骤读取。
{
  echo "ZWRT_KVER=$kver"
  echo "ZWRT_KREL=$krel"
  echo "ZWRT_VERMAGIC=$vermagic"
  echo "ZWRT_STAMP=$stamp"
  echo "ZWRT_SHA=${ZWRT_SHA:-unknown}"
  echo "ZWRT_SHA_SHORT=${ZWRT_SHA_SHORT:-unknown}"
  echo "ZWRT_REF_RESOLVED=${ZWRT_REF_RESOLVED:-unknown}"
} > "$DIST/build-meta.env"

( cd "$DIST" && sha256sum -- *.tar.gz > sha256sums.txt && cat sha256sums.txt )
ls -lh "$DIST"

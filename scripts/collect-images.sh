#!/usr/bin/env bash
# 收集编译产出的固件镜像与元数据，放入指定的输出目录。
#
# 用法: collect-images.sh <ZWRT 源码目录> <输出目录>
set -euo pipefail

CALLER_PWD="$(pwd)"

ROOT="$(cd "${1:?用法: collect-images.sh <ZWRT 源码目录> <输出目录>}" && pwd)"
mkdir -p "${CALLER_PWD}/${2:?用法: collect-images.sh <ZWRT 源码目录> <输出目录>}"
OUT="$(cd "${CALLER_PWD}/$2" && pwd)"
BIN="$ROOT/bin/targets/zte/zx279133"

rm -rf "$OUT"
mkdir -p "$OUT"

if [ -d "$BIN" ]; then
  find "$BIN" -maxdepth 1 -type f \
    \( -name '*.bin' -o -name '*.itb' -o -name '*.tar' -o -name '*.manifest' \
       -o -name 'profiles.json' -o -name 'sha256sums' -o -name '*.buildinfo' \) \
    -exec cp -v {} "$OUT/" \;
fi

count=$(find "$OUT" -type f | wc -l)
echo "共收集到 $count 个文件"
ls -lh "$OUT" || true

if [ "$count" -eq 0 ]; then
  echo "::error::没有产出任何固件镜像（make world 退出码见上一步输出）"
  exit 1
fi


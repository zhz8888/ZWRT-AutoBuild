#!/usr/bin/env bash
# 收集编译产出的固件镜像、元数据，以及 SDK、ImageBuilder、独立工具链归档。
#
# 用法: collect-images.sh <ZWRT 源码目录> <输出目录>
# 环境变量 ZWRT_TARGET 指定要收集的 target（默认 zte/zx279133）。
set -euo pipefail

CALLER_PWD="$(pwd)"

ROOT="$(cd "${1:?用法: collect-images.sh <ZWRT 源码目录> <输出目录>}" && pwd)"
ZWRT_TARGET="${ZWRT_TARGET:-zte/zx279133}"
case "$ZWRT_TARGET" in
  zte/zx279133|zx279131/generic) ;;
  *) echo "::error::不支持的 ZWRT_TARGET: $ZWRT_TARGET"; exit 1 ;;
esac
OUT_ARG="${2:?用法: collect-images.sh <ZWRT 源码目录> <输出目录>}"
case "$OUT_ARG" in
  /*) OUT_DIR="$OUT_ARG" ;;
  *)  OUT_DIR="${CALLER_PWD}/${OUT_ARG}" ;;
esac
mkdir -p "$OUT_DIR"
OUT="$(cd "$OUT_DIR" && pwd)"

# 输出目录必须是专用目录。拒绝根目录、当前目录和 ZWRT 源码树，
# 否则下面的 rm -rf 会把仓库或系统目录整个删掉。
case "$CALLER_PWD/" in "$OUT"/*) bad_out=1 ;; *) bad_out=0 ;; esac
case "$ROOT/" in "$OUT"/*) bad_out=1 ;; esac
if [ "$OUT" = "/" ] || [ "$OUT" = "$CALLER_PWD" ] || [ "$OUT" = "$ROOT" ] || [ "$bad_out" -eq 1 ]; then
  echo "::error::拒绝使用危险输出目录: $OUT"
  exit 1
fi

BIN="$ROOT/bin/targets/$ZWRT_TARGET"

rm -rf "$OUT"
mkdir -p "$OUT"

if [ -d "$BIN" ]; then
  find "$BIN" -maxdepth 1 -type f \
    \( -name '*.bin' -o -name '*.itb' -o -name '*.tar' -o -name '*.manifest' \
       -o -name '*.tar.zst' -o -name 'profiles.json' -o -name 'sha256sums' \
       -o -name '*.buildinfo' \) \
    -exec cp -v {} "$OUT/" \;
fi

count=$(find "$OUT" -type f | wc -l)
echo "[$ZWRT_TARGET] 共收集到 $count 个文件"
ls -lh "$OUT" || true

# 只统计真正的固件镜像。元数据（*.buildinfo / profiles.json）在镜像缺失时
# 依然可能存在，若把它们算进去，空产物会被误判为成功。
images=$(find "$OUT" -maxdepth 1 -type f \( -name '*.bin' -o -name '*.itb' \) | wc -l)
echo "其中固件镜像: $images 个"
for pair in 'zwrt-sdk-*.tar.zst:SDK' 'zwrt-imagebuilder-*.tar.zst:ImageBuilder' 'zwrt-toolchain-*.tar.zst:独立工具链'; do
  pattern="${pair%%:*}"
  label="${pair#*:}"
  echo "${label}归档: $(find "$OUT" -maxdepth 1 -type f -name "$pattern" | wc -l) 个"
done

if [ "$images" -eq 0 ]; then
  echo "::error::没有产出任何固件镜像（内核或镜像构建失败，详见 make world 日志）"
  exit 1
fi

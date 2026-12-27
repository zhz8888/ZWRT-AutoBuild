#!/usr/bin/env bash
# 全量编译 ZWRT 并校验关键产物（make world）。
# 用法: build.sh <ZWRT 源码目录> <日志文件>
set -uo pipefail

# 本地无 GITHUB_OUTPUT 时回退到 /dev/null，避免 set -u 报错。
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"

ROOT="$(cd "${1:?用法: build.sh <ZWRT 源码目录> <日志文件>}" && pwd)"
ZWRT_TARGET="${ZWRT_TARGET:-zte/zx279133}"
case "$ZWRT_TARGET" in
  zte/zx279133|zx279131/generic) ;;
  *) echo "::error::不支持的 ZWRT_TARGET: $ZWRT_TARGET"; exit 1 ;;
esac

# 转为绝对路径，避免 cd 进源码目录后日志落错位置。
case "${2:?用法: build.sh <ZWRT 源码目录> <日志文件>}" in
  /*) LOG="$2" ;;
  *)  LOG="$(pwd)/$2" ;;
esac
mkdir -p "$(dirname "$LOG")"
: > "$LOG"

cd "$ROOT"

set +e
MAKE_ARGS=(-j"$(( $(nproc) + 1 ))" IGNORE_ERRORS="n m")
# 上游会用 .config 中的空值覆盖同名环境变量，故作为 make 命令行变量传入。
if [ -n "${DOWNLOAD_TOOL_CUSTOM:-}" ]; then
  MAKE_ARGS+=("CONFIG_DOWNLOAD_TOOL_CUSTOM=$DOWNLOAD_TOOL_CUSTOM")
fi
make "${MAKE_ARGS[@]}" world 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}
set -e

echo "make world 结束，退出码 $rc"

# 内核包、镜像、SDK、ImageBuilder 与独立工具链缺一即构建失败。
BIN="$ROOT/bin/targets/$ZWRT_TARGET"
has_kernel=0
has_image=0
[ -d "$BIN/packages" ] && ls "$BIN/packages"/kernel-*.apk >/dev/null 2>&1 && has_kernel=1
if [ -d "$BIN" ] && [ -n "$(find "$BIN" -maxdepth 1 -type f \
  \( -name '*.bin' -o -name '*.itb' -o -name '*.tar' \) -print -quit)" ]; then
  has_image=1
fi
has_sdk=0
has_imagebuilder=0
has_toolchain=0
if [ -d "$BIN" ]; then
  [ -n "$(find "$BIN" -maxdepth 1 -type f -name 'zwrt-sdk-*.tar.zst' -size +0c -print -quit)" ] && has_sdk=1
  [ -n "$(find "$BIN" -maxdepth 1 -type f -name 'zwrt-imagebuilder-*.tar.zst' -size +0c -print -quit)" ] && has_imagebuilder=1
  [ -n "$(find "$BIN" -maxdepth 1 -type f -name 'zwrt-toolchain-*.tar.zst' -size +0c -print -quit)" ] && has_toolchain=1
fi

echo "目标: $ZWRT_TARGET"
echo "内核包: $([ "$has_kernel" -eq 1 ] && echo 有 || echo 无)"
echo "固件镜像: $([ "$has_image" -eq 1 ] && echo 有 || echo 无)"
echo "SDK 归档: $([ "$has_sdk" -eq 1 ] && echo 有 || echo 无)"
echo "ImageBuilder 归档: $([ "$has_imagebuilder" -eq 1 ] && echo 有 || echo 无)"
echo "独立工具链归档: $([ "$has_toolchain" -eq 1 ] && echo 有 || echo 无)"

if [ "$has_kernel" -eq 0 ] || [ "$has_image" -eq 0 ] || [ "$has_sdk" -eq 0 ] \
   || [ "$has_imagebuilder" -eq 0 ] || [ "$has_toolchain" -eq 0 ]; then
  echo "::error::关键产物缺失（内核包=$has_kernel 镜像=$has_image SDK=$has_sdk ImageBuilder=$has_imagebuilder 工具链=$has_toolchain），make world 退出码 $rc"
  echo "rc=1" >> "$OUTPUT"
  exit 1
fi

if [ "$rc" -ne 0 ]; then
  echo "::warning::make world 退出码为 $rc，部分可选软件包编译失败；镜像、内核与全部构建工具归档已产出，产物仍可用"
  echo "rc=2" >> "$OUTPUT"
  exit 0
fi

echo "rc=0" >> "$OUTPUT"
echo "make world 完全成功"

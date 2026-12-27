#!/usr/bin/env bash
# 一次从零全量编译产出全部机型镜像、全量软件包/内核模块、SDK、
# 独立交叉工具链与 ImageBuilder（make world）。
#
# 用法: build.sh <ZWRT 源码目录> <日志文件>
#
# 镜像与软件包必须来自同一次编译：kmod 包依赖 kernel (=<版本>~<vermagic>)，
# 而 vermagic 是内核配置的 md5。分开构建会得到不同的 vermagic，
# 导致软件包无法安装到镜像上。
#
# 环境变量 ZWRT_TARGET 指定本次构建的 target（默认 zte/zx279133）。
#
# 退出码语义（写入 Actions 输出文件 GITHUB_OUTPUT 的 rc）：
#   0  make world 完全成功
#   1  关键产物缺失（无固件镜像、内核包、SDK、ImageBuilder 或独立工具链归档），构建视为失败
#   2  部分可选软件包失败，但全部关键产物已产出，产物仍可用
#
# 区分后两者是有意的：feeds 里有相当一批包（rust、net-tools、
# softethervpn 等）在较新的工具链上本就编不过，它们与 ZTE 光猫无关，
# 不该因此判定整次构建失败；但内核、镜像或任何一个构建工具归档缺失
# 都意味着本次「全量构建」不完整，必须让工作流红掉，而不是靠
# ::warning:: 静默过去。
set -uo pipefail

# 在 Actions 之外（本地复现）运行时 GITHUB_OUTPUT 并不存在，
# 直接引用会让 set -u 报 unbound variable，把已经成功的构建判成失败。
# 落到 /dev/null 即可：本地没有下游步骤需要读这个输出。
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"

ROOT="$(cd "${1:?用法: build.sh <ZWRT 源码目录> <日志文件>}" && pwd)"
ZWRT_TARGET="${ZWRT_TARGET:-zte/zx279133}"
case "$ZWRT_TARGET" in
  zte/zx279133|zx279131/generic) ;;
  *) echo "::error::不支持的 ZWRT_TARGET: $ZWRT_TARGET"; exit 1 ;;
esac

# 日志路径必须固化成绝对路径。下面会 cd 进源码目录，若用相对路径，
# 日志会落到 zwrt/ 里，而工作流的上传步骤按工作目录找 build.log，
# 结果就是「No files were found with the provided path: build.log」。
case "${2:?用法: build.sh <ZWRT 源码目录> <日志文件>}" in
  /*) LOG="$2" ;;
  *)  LOG="$(pwd)/$2" ;;
esac
mkdir -p "$(dirname "$LOG")"
: > "$LOG"

cd "$ROOT"

set +e
MAKE_ARGS=(-j"$(( $(nproc) + 1 ))" IGNORE_ERRORS="n m")
# 上游 include/download.mk 会用 .config 里的空 CONFIG_DOWNLOAD_TOOL_CUSTOM
# 覆盖同名环境变量；作为 make 命令行变量传入，download.pl 才会使用镜像下载工具。
if [ -n "${DOWNLOAD_TOOL_CUSTOM:-}" ]; then
  MAKE_ARGS+=("CONFIG_DOWNLOAD_TOOL_CUSTOM=$DOWNLOAD_TOOL_CUSTOM")
fi
make "${MAKE_ARGS[@]}" world 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}
set -e

echo "make world 结束，退出码 $rc"

# 判定产物是否齐全：内核包、固件镜像、SDK、ImageBuilder 与独立工具链
# 都是硬指标。CONFIG_SDK / CONFIG_IB / CONFIG_MAKE_TOOLCHAIN 由
# gen-config.py 固定开启，对应的 tar.zst 由 make world 的 target/install
# 阶段生成；缺少任何一个都按关键产物缺失处理。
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

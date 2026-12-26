#!/usr/bin/env bash
# 预下载编译所需的源码包。
#
# 用法: download-sources.sh <ZWRT 源码目录>
#
# 下载失败本身不致命：make world 会在编到该包时按需重试。但失败清单必须
# 打出来，否则问题要等到几十分钟后才在编译阶段暴露，且日志里只有一行
# 与真正原因相距很远的 "missing dependencies"。
#
# 工作流默认设置 RAW_GITHUB_PROXY；脚本保留可选开关，直连正常时无需镜像。
#
# 环境变量:
#   RAW_GITHUB_PROXY   形如 https://gh-proxy.com/ 的前缀。设置后，失败项若
#                      声明了 raw.githubusercontent.com 的源，会经该前缀
#                      重试一次。留空则不做回退。
set -uo pipefail

ROOT="$(cd "${1:?用法: download-sources.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT

MAKE_DL_ARGS=(-j"$(nproc)")
# 与 build.sh 相同：覆盖 .config 中空的 CONFIG_DOWNLOAD_TOOL_CUSTOM，
# 让预下载也使用 DOWNLOAD_TOOL_CUSTOM 指定的镜像下载工具。
if [ -n "${DOWNLOAD_TOOL_CUSTOM:-}" ]; then
  MAKE_DL_ARGS+=("CONFIG_DOWNLOAD_TOOL_CUSTOM=$DOWNLOAD_TOOL_CUSTOM")
fi

run_download() {
  make "${MAKE_DL_ARGS[@]}" download 2>&1 | tee "$LOG"
  return "${PIPESTATUS[0]}"
}

if run_download; then
  echo "全部源码包下载完成"
  exit 0
fi

# make download 的失败行形如 "ERROR: package/xxx failed to build."
failed=$(grep -oE 'package/[A-Za-z0-9_.+/-]+ failed to build' "$LOG" \
  | sed 's/ failed to build//' | sort -u)

echo
echo "::warning::make download 有失败项，缺失的源码会在编译过程中按需下载"
if [ -z "$failed" ]; then
  exit 0
fi

echo "失败清单:"
printf '  %s\n' $failed
echo

if [ -z "${RAW_GITHUB_PROXY:-}" ]; then
  echo "排查建议:"
  echo "  - 这些包会拖到编译阶段才失败，届时日志里只有缺依赖的间接报错"
  echo "  - 若源码托管在 raw.githubusercontent.com，国内直连常超时；"
  echo "    可设 RAW_GITHUB_PROXY 让脚本自动经镜像重试，"
  echo "    或手动下载同名文件放进 dl/（哈希须与 Makefile 的 PKG_HASH 一致）"
  exit 0
fi

# 只对声明了 raw.githubusercontent.com 的失败包做镜像重试。
# 逐包重跑 download 而非整树重来，避免已成功的包再走一遍网络。
echo "尝试经镜像 ${RAW_GITHUB_PROXY} 重试"
retried=0
for pkg in $failed; do
  mkfile="$pkg/Makefile"
  [ -f "$mkfile" ] || continue
  grep -q 'raw\.githubusercontent\.com' "$mkfile" || continue
  echo "--- 重试 $pkg"
  RAW_GITHUB_PROXY="$RAW_GITHUB_PROXY" make "${MAKE_DL_ARGS[@]}" "$pkg/download" 2>&1 | tail -5
  retried=$((retried + 1))
done

if [ "$retried" -eq 0 ]; then
  echo "失败项中没有一个声明 raw.githubusercontent.com 源，未做重试"
  exit 0
fi

# 重试后再确认一次：失败项里仍有下载不了的包就明确报出来
if run_download; then
  echo "经镜像重试后，全部源码包下载完成"
else
  echo "::warning::仍有源码包下载失败，见上方清单"
fi
exit 0

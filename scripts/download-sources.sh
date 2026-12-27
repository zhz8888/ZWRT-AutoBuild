#!/usr/bin/env bash
# 预下载编译所需的源码包；下载失败只告警。
# 用法: download-sources.sh <ZWRT 源码目录>
set -uo pipefail

ROOT="$(cd "${1:?用法: download-sources.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

LOG="$(mktemp)"
trap 'rm -f "$LOG"' EXIT

MAKE_DL_ARGS=(-j"$(nproc)")
# 与 build.sh 一致：用 DOWNLOAD_TOOL_CUSTOM 覆盖 .config 中的空配置。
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

# 仅对声明 raw.githubusercontent.com 源的失败包逐包重试，避免已成功项重走网络。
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

if run_download; then
  echo "经镜像重试后，全部源码包下载完成"
else
  echo "::warning::仍有源码包下载失败，见上方清单"
fi
exit 0

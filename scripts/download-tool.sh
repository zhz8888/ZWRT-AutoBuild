#!/usr/bin/env bash
# OpenWrt download.pl 的自定义下载工具：GitHub 文件经镜像前缀下载，其余直连。
#
# 用法: download-tool.sh <URL>
# 文件内容写到标准输出，由 download.pl 重定向到 .dl 临时文件并校验哈希。
#
# 环境变量:
#   GITHUB_DOWNLOAD_PROXY  GitHub 文件镜像前缀，如 https://gh-proxy.com/
#                          未设置时回退到 RAW_GITHUB_PROXY；都为空则全部直连。
#
# 为什么需要：上游 tools/compile 与 make world 的下载由 download.pl 调用 curl，
# 不读取 Git 的 insteadOf；GitHub Release 与 raw 文件直连可能超时。
# 通过 DOWNLOAD_TOOL_CUSTOM 指向本脚本，可在不改上游源码的情况下统一走镜像。
set -euo pipefail

URL="${1:?用法: download-tool.sh <URL>}"
PROXY="${GITHUB_DOWNLOAD_PROXY:-${RAW_GITHUB_PROXY:-}}"
PROXY="${PROXY%/}"

if [ -n "$PROXY" ]; then
  case "$URL" in
    https://github.com/*|https://raw.githubusercontent.com/*|https://objects.githubusercontent.com/*|https://release-assets.githubusercontent.com/*)
      URL="${PROXY}/${URL}"
      ;;
  esac
fi

exec curl --fail --location --silent --show-error \
  --connect-timeout 15 --retry 3 --retry-delay 2 "$URL"

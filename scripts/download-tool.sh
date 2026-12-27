#!/usr/bin/env bash
# OpenWrt download.pl 的自定义下载工具：GitHub 文件经镜像前缀下载，其余直连。
# 用法: download-tool.sh <URL>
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

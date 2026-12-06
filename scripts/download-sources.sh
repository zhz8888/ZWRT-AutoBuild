#!/usr/bin/env bash
# 预下载编译所需的源码包。下载失败不算致命错误，缺失的源码会在编译时按需获取。
#
# 用法: download-sources.sh <ZWRT 源码目录>
set -uo pipefail

ROOT="$(cd "${1:?用法: download-sources.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

make -j"$(nproc)" download \
  || echo "::warning::make download 有失败项，缺失的源码会在编译过程中按需下载"

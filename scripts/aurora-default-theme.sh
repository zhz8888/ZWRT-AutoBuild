#!/usr/bin/env bash
# 生成 uci-defaults 脚本，将 Aurora 设为默认 LuCI 主题并保留 Bootstrap。
# 用法: aurora-default-theme.sh <ZWRT 源码目录>
set -euo pipefail

ROOT="$(cd "${1:?用法: aurora-default-theme.sh <ZWRT 源码目录>}" && pwd)"
# zz- 前缀使脚本在内置 uci-defaults 之后执行，以覆盖上游的默认主题设置。
TARGET="$ROOT/files/etc/uci-defaults/zz-99-zwrt-aurora"

mkdir -p "$ROOT/files/etc/uci-defaults"
{
  echo '#!/bin/sh'
  echo '# 默认主题设为 Aurora，Bootstrap 保持安装可切换'
  echo '[ "${PKG_UPGRADE}" = "1" ] && exit 0'
  echo "uci -q set luci.themes.Aurora='/luci-static/aurora'"
  echo "uci -q set luci.main.mediaurlbase='/luci-static/aurora'"
  echo 'uci -q commit luci'
  echo 'exit 0'
} > "$TARGET"

chmod 0755 "$TARGET"
cat "$TARGET"

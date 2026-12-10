#!/usr/bin/env bash
# 生成一个开机自启的 uci-defaults 脚本，把 Aurora 设为默认 LuCI 主题。
#
# 用法: aurora-default-theme.sh <ZWRT 源码目录>
#
# 为什么需要覆盖：
#   上游 ZWRT 自带 uci-defaults 脚本会把 luci.main.mediaurlbase 指向
#   某个内置主题（如 /luci-static/bootstrap 或 /luci-static/design）。
#   /etc/uci-defaults 按文件名字母序执行，所以用 zz- 前缀保证本脚本排在
#   最后，覆盖上述设置。
#   luci-theme-design 已由 scripts/patches/remove-luci-theme-design.patch
#   从 DEVICE_PACKAGES 移除；luci-theme-bootstrap 与 luci-theme-aurora
#   仍照常安装，可在 LuCI 中随时切换。
set -euo pipefail

ROOT="$(cd "${1:?用法: aurora-default-theme.sh <ZWRT 源码目录>}" && pwd)"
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

#!/usr/bin/env bash
# 准备 ZWRT 源码树：克隆外部 Aurora 主题、更新并安装 feeds。
#
# 用法: prepare-tree.sh <ZWRT 源码目录>
#
# 需要以下环境变量:
#   AURORA_THEME_REPO    luci-theme-aurora 仓库地址
#   AURORA_CONFIG_REPO   luci-app-aurora-config 仓库地址
set -euo pipefail

ROOT="$(cd "${1:?用法: prepare-tree.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

# 外部 Aurora 主题及其配置界面，放到 package/aurora 下参与构建
mkdir -p package/aurora
git clone --depth 1 "${AURORA_THEME_REPO}"  package/aurora/luci-theme-aurora
git clone --depth 1 "${AURORA_CONFIG_REPO}" package/aurora/luci-app-aurora-config
rm -rf package/aurora/*/.git

# 更新并安装 feeds：immortalwrt packages、fxfall luci、openwrt routing/telephony
./scripts/feeds update -a
./scripts/feeds install -a

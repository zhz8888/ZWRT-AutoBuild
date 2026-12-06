#!/usr/bin/env bash
# 准备 ZWRT 源码树：克隆外部软件包仓库、更新并安装 feeds。
#
# 用法: prepare-tree.sh <ZWRT 源码目录>
#
# 需要以下环境变量:
#   AURORA_THEME_REPO    luci-theme-aurora 仓库地址
#   AURORA_CONFIG_REPO   luci-app-aurora-config 仓库地址
#   LUCKY_REPO           luci-app-lucky 仓库地址（同时提供 lucky 二进制包）
set -euo pipefail

ROOT="$(cd "${1:?用法: prepare-tree.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

# 克隆外部仓库到 package/external/<名字>，包扫描器会自动发现其中的 Makefile。
# 用函数而非逐条命令，新增仓库时只需加一行。
clone_pkg() {
  name="$1"
  url="$2"
  dst="package/external/$name"
  mkdir -p "$(dirname "$dst")"
  git clone --depth 1 "$url" "$dst"
  rm -rf "$dst/.git"
}

# Aurora 主题及其配置界面
clone_pkg luci-theme-aurora     "${AURORA_THEME_REPO}"
clone_pkg luci-app-aurora-config "${AURORA_CONFIG_REPO}"

# Lucky：仓库内同时含 luci-app-lucky 与 lucky 两个包，克隆一次即可
clone_pkg luci-app-lucky        "${LUCKY_REPO}"

# 更新并安装 feeds：immortalwrt packages、fxfall luci、openwrt routing/telephony
./scripts/feeds update -a
./scripts/feeds install -a

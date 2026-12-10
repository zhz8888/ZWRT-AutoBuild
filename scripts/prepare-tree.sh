#!/usr/bin/env bash
# 准备 ZWRT 源码树：克隆外部软件包仓库、更新并安装 feeds。
#
# 用法: prepare-tree.sh <ZWRT 源码目录>
#
# 需要以下环境变量:
#   AURORA_THEME_REPO    luci-theme-aurora 仓库地址
#   AURORA_THEME_REF     可选，固定到分支 / 标签 / 完整提交
#   AURORA_CONFIG_REPO   luci-app-aurora-config 仓库地址
#   AURORA_CONFIG_REF    可选，固定到分支 / 标签 / 完整提交
#   LUCKY_REPO           luci-app-lucky 仓库地址（同时提供 lucky 二进制包）
#   LUCKY_REF            可选，固定到分支 / 标签 / 完整提交
set -euo pipefail

ROOT="$(cd "${1:?用法: prepare-tree.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

# 克隆外部仓库到 package/external/<名字>，包扫描器会自动发现其中的 Makefile。
# 用函数而非逐条命令，新增仓库时只需加一行。传入 ref 时检出该引用，
# 保证同一份配置在后续构建中拿到相同的包源码。
clone_pkg() {
  name="$1"
  url="$2"
  ref="${3:-}"
  dst="package/external/$name"
  mkdir -p "$(dirname "$dst")"
  git clone --depth 1 "$url" "$dst"
  if [ -n "$ref" ]; then
    git -C "$dst" fetch --depth 1 origin "$ref"
    git -C "$dst" checkout --detach FETCH_HEAD
  fi
  rm -rf "$dst/.git"
}

# Aurora 主题及其配置界面
clone_pkg luci-theme-aurora     "${AURORA_THEME_REPO}" "${AURORA_THEME_REF:-}"
clone_pkg luci-app-aurora-config "${AURORA_CONFIG_REPO}" "${AURORA_CONFIG_REF:-}"

# Lucky：仓库内同时含 luci-app-lucky 与 lucky 两个包，克隆一次即可
clone_pkg luci-app-lucky        "${LUCKY_REPO}" "${LUCKY_REF:-}"

# 更新并安装 feeds：immortalwrt packages、fxfall luci、openwrt routing/telephony
./scripts/feeds update -a
./scripts/feeds install -a

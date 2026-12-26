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
#
# 环境变量:
#   ZWRT_GIT_RETRIES       克隆或 feeds 更新遇到临时网络错误时的总尝试次数，默认 4
#   ZWRT_GIT_RETRY_DELAY   首次重试前的等待秒数，之后每次线性递增，默认 20
#
# 对可能偶发 429/断流的网络操作做有限退避重试，不掩盖持续性的仓库或配置错误。
set -euo pipefail

ROOT="$(cd "${1:?用法: prepare-tree.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

RETRIES="${ZWRT_GIT_RETRIES:-4}"
RETRY_DELAY="${ZWRT_GIT_RETRY_DELAY:-20}"
case "$RETRIES" in ''|*[!0-9]*|0) echo "::error::ZWRT_GIT_RETRIES 必须是正整数: $RETRIES"; exit 1 ;; esac
case "$RETRY_DELAY" in ''|*[!0-9]*) echo "::error::ZWRT_GIT_RETRY_DELAY 必须是非负整数: $RETRY_DELAY"; exit 1 ;; esac

retry_wait() {
  local attempt="$1" what="$2"
  local delay=$((RETRY_DELAY * attempt))
  echo "::warning::${what} 失败（第 ${attempt}/${RETRIES} 次），${delay} 秒后重试"
  sleep "$delay"
}

# 克隆外部仓库到 package/external/<名字>，包扫描器会自动发现其中的 Makefile。
# 用函数而非逐条命令，新增仓库时只需加一行。传入 ref 时检出该引用，
# 保证同一份配置在后续构建中拿到相同的包源码。
clone_pkg() {
  name="$1"
  url="$2"
  ref="${3:-}"
  dst="package/external/$name"
  mkdir -p "$(dirname "$dst")"
  attempt=1
  while :; do
    rm -rf "$dst"
    if git clone --depth 1 "$url" "$dst" \
       && { [ -z "$ref" ] || { git -C "$dst" fetch --depth 1 origin "$ref" \
            && git -C "$dst" checkout --detach FETCH_HEAD; }; }; then
      break
    fi
    if [ "$attempt" -ge "$RETRIES" ]; then
      echo "::error::克隆外部软件包 $name 失败，已尝试 $RETRIES 次" >&2
      exit 1
    fi
    retry_wait "$attempt" "克隆外部软件包 $name"
    attempt=$((attempt + 1))
  done
  rm -rf "$dst/.git"
}

# Aurora 主题及其配置界面
clone_pkg luci-theme-aurora     "${AURORA_THEME_REPO}" "${AURORA_THEME_REF:-}"
clone_pkg luci-app-aurora-config "${AURORA_CONFIG_REPO}" "${AURORA_CONFIG_REF:-}"

# Lucky：仓库内同时含 luci-app-lucky 与 lucky 两个包，克隆一次即可
clone_pkg luci-app-lucky        "${LUCKY_REPO}" "${LUCKY_REF:-}"

# 更新并安装 feeds：immortalwrt packages、fxfall luci、openwrt routing/telephony。
# feeds update 会逐个克隆多个仓库，任一仓库遇到镜像 429 都会返回非零；
# 重试时已克隆的仓库会被 feeds 脚本复用或更新，不会从头重下全部内容。
attempt=1
while ! ./scripts/feeds update -a; do
  if [ "$attempt" -ge "$RETRIES" ]; then
    echo "::error::feeds update 失败，已尝试 $RETRIES 次" >&2
    exit 1
  fi
  retry_wait "$attempt" "feeds update"
  attempt=$((attempt + 1))
done
./scripts/feeds install -a

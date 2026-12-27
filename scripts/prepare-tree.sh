#!/usr/bin/env bash
# 克隆外部软件包仓库，并更新、安装 OpenWrt feeds。
# 用法: prepare-tree.sh <ZWRT 源码目录>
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

# 克隆外部软件包到 package/external/<name>；指定 ref 时检出固定引用。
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

clone_pkg luci-theme-aurora     "${AURORA_THEME_REPO}" "${AURORA_THEME_REF:-}"
clone_pkg luci-app-aurora-config "${AURORA_CONFIG_REPO}" "${AURORA_CONFIG_REF:-}"

# Lucky 仓库同时提供 luci-app-lucky 与 lucky 两个包。
clone_pkg luci-app-lucky        "${LUCKY_REPO}" "${LUCKY_REF:-}"

# 更新并安装 feeds，feeds update 的临时失败由重试循环处理。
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

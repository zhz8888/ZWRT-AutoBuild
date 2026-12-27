#!/usr/bin/env bash
# 将 Ubuntu 官方 apt 软件源切换到中科大镜像。
# 兼容 deb822 与传统 sources.list，可重复执行。
set -euo pipefail

ROOT="${ZWRT_APT_ROOT:-}"
if [ -n "$ROOT" ]; then
  SUDO=()
else
  SUDO=(sudo)
fi

MIRROR_HOST="mirrors.ustc.edu.cn"
changed=0

rewrite_file() {
  local file="$1"
  [ -f "$file" ] || return 0
  local before after
  before="$(sha256sum "$file" | cut -d' ' -f1)"
  # 只替换 Ubuntu 官方 archive/security 主机名（含子域），保留协议、路径与选项。
  "${SUDO[@]}" sed -E -i \
    -e "s@//([^/ ]+\.)?archive\.ubuntu\.com/ubuntu@//${MIRROR_HOST}/ubuntu@g" \
    -e "s@//([^/ ]+\.)?security\.ubuntu\.com/ubuntu@//${MIRROR_HOST}/ubuntu@g" \
    "$file"
  after="$(sha256sum "$file" | cut -d' ' -f1)"
  if [ "$before" != "$after" ]; then
    echo "apt 软件源已切换到中科大镜像: $file"
    changed=$((changed + 1))
  fi
}

rewrite_file "$ROOT/etc/apt/sources.list.d/ubuntu.sources"
rewrite_file "$ROOT/etc/apt/sources.list"

leftover=0
for file in "$ROOT/etc/apt/sources.list.d/ubuntu.sources" "$ROOT/etc/apt/sources.list"; do
  [ -f "$file" ] || continue
  if grep -Eq '^[[:space:]]*(deb|URIs:).*(archive\.ubuntu\.com|security\.ubuntu\.com)' "$file"; then
    echo "::error::apt 源 $file 仍引用 Ubuntu 官方主机，未能切换到中科大镜像" >&2
    leftover=1
  fi
done
if [ "$leftover" -ne 0 ]; then
  exit 1
fi

if [ "$changed" -eq 0 ]; then
  echo "apt 软件源已是中科大镜像或无需改写"
else
  echo "apt 软件源切换完成，共更新 $changed 个文件"
fi

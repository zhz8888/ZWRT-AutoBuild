#!/usr/bin/env bash
# 将 Ubuntu 官方 apt 软件源切换到中科大镜像（https://mirrors.ustc.edu.cn/ubuntu/）。
#
# 同时兼容 Ubuntu 24.04 起的 deb822 布局（/etc/apt/sources.list.d/ubuntu.sources）
# 与传统 /etc/apt/sources.list；已切换到中科大的文件保持不变，可重复执行。
#
# 环境变量:
#   ZWRT_APT_ROOT  可选，仅测试用：将系统根目录替换为临时目录，不修改真实 /etc。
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
  # 只改写 Ubuntu 官方 archive/security 主机名（含 us. 等子域），保留协议、路径与选项。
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

# 检查仍处于启用状态的 Ubuntu 官方源；全部使用中科大或其他国内镜像时无需改动。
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

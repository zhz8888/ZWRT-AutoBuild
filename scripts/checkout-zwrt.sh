#!/usr/bin/env bash
# 从 GitHub 浅克隆指定提交的 ZWRT 上游源码。
#
# 用法: checkout-zwrt.sh <目标目录> <提交或引用>
#
# 环境变量:
#   ZWRT_REPOSITORY   上游仓库全名，默认 fxfall/ZWRT
#   ZWRT_REPO_URL     可选，直接覆盖上游 Git URL（本地测试或自建镜像用）
#   ZWRT_GIT_RETRIES  网络失败时的总尝试次数，默认 4
#   ZWRT_GIT_RETRY_DELAY  首次重试等待秒数，之后线性递增，默认 15
#
# Gitea Actions 的 actions/checkout 无法跨实例检出 GitHub 上游，这里调用系统 Git。
set -euo pipefail

DEST_ARG="${1:?用法: checkout-zwrt.sh <目标目录> <提交或引用>}"
REF="${2:?用法: checkout-zwrt.sh <目标目录> <提交或引用>}"
REPO="${ZWRT_REPOSITORY:-fxfall/ZWRT}"
URL="${ZWRT_REPO_URL:-https://github.com/${REPO}.git}"

case "$(basename "$DEST_ARG")" in
  ''|.|..) echo "::error::拒绝使用危险的目标目录: $DEST_ARG" >&2; exit 1 ;;
esac
PARENT="$(dirname "$DEST_ARG")"
mkdir -p "$PARENT"
PARENT="$(cd "$PARENT" && pwd)"
DEST="$PARENT/$(basename "$DEST_ARG")"
if [ "$DEST" = "/" ] || [ "$DEST" = "$HOME" ] || [ "$DEST" = "$PARENT" ]; then
  echo "::error::拒绝使用危险的目标目录: $DEST" >&2
  exit 1
fi

if [ -e "$DEST" ]; then
  rm -rf "$DEST"
fi
git init -q "$DEST"
git -C "$DEST" remote add origin "$URL"
echo "检出上游 ${REPO} 引用 ${REF} -> ${DEST}"
RETRIES="${ZWRT_GIT_RETRIES:-4}"
RETRY_DELAY="${ZWRT_GIT_RETRY_DELAY:-15}"
case "$RETRIES" in ''|*[!0-9]*|0) echo "::error::ZWRT_GIT_RETRIES 必须是正整数: $RETRIES" >&2; exit 1 ;; esac
case "$RETRY_DELAY" in ''|*[!0-9]*) echo "::error::ZWRT_GIT_RETRY_DELAY 必须是非负整数: $RETRY_DELAY" >&2; exit 1 ;; esac
attempt=1
while ! GIT_TERMINAL_PROMPT=0 git -C "$DEST" fetch -q --depth 1 origin "$REF"; do
  if [ "$attempt" -ge "$RETRIES" ]; then
    echo "::error::无法从 ${URL} 获取引用 ${REF}（已尝试 $RETRIES 次）" >&2
    exit 1
  fi
  delay=$((RETRY_DELAY * attempt))
  echo "::warning::获取上游引用失败（第 ${attempt}/${RETRIES} 次），${delay} 秒后重试"
  sleep "$delay"
  attempt=$((attempt + 1))
done
git -C "$DEST" checkout -q --detach FETCH_HEAD
ACTUAL="$(git -C "$DEST" rev-parse HEAD)"
echo "已检出提交 ${ACTUAL}"

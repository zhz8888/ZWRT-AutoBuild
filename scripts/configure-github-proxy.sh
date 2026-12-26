#!/usr/bin/env bash
# 为当前作业的全局 Git 配置启用 GitHub 加速，由工作流在访问 GitHub 上游前调用。
#
# 环境变量:
#   RAW_GITHUB_PROXY  必须是 https://gh-proxy.com/（末尾斜杠可省略）。
set -euo pipefail

PROXY="${RAW_GITHUB_PROXY:-https://gh-proxy.com/}"
PROXY="${PROXY%/}/"
if [ "$PROXY" != "https://gh-proxy.com/" ]; then
  echo "::error::GitHub 加速源只允许 https://gh-proxy.com/，当前为 $PROXY" >&2
  exit 1
fi

GIT_BASE="url.${PROXY}https://github.com/.insteadOf"
git config --global --replace-all "$GIT_BASE" "https://github.com/"
echo "GitHub Git 加速已启用：https://github.com/ -> ${PROXY}https://github.com/"
git config --global --get "$GIT_BASE"

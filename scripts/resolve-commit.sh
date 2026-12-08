#!/usr/bin/env bash
# 把 ZWRT 引用解析为固定的提交哈希，并写入后续步骤可用的环境变量。
#
# 用法: resolve-commit.sh <仓库全名> <引用>
#
# 为什么需要这一步：ZWRT_REF 默认是 master 这类分支名，编译耗时数小时，
# 期间上游一旦推送新提交，分支指向就会改变 —— 产物与记录会对不上，
# 同一份工作流两次运行也可能编出不同代码。因此先把引用固化成哈希，
# 再用该哈希检出，保证整条流水线自始至终面对同一个提交。
#
# 输出:
#   GITHUB_OUTPUT  sha / short
#   GITHUB_ENV     ZWRT_SHA / ZWRT_SHA_SHORT / ZWRT_REF_RESOLVED
set -euo pipefail

# CI 之外（本地复现）没有 GITHUB_OUTPUT / GITHUB_ENV，
# 直接引用会让 set -u 报错中断。
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"
ENVFILE="${GITHUB_ENV:-/dev/null}"

REPO="${1:?用法: resolve-commit.sh <仓库全名> <引用>}"
REF="${2:?用法: resolve-commit.sh <仓库全名> <引用>}"

# 本身就是完整哈希时直接采用，省去一次网络查询
if printf '%s' "$REF" | grep -qE '^[0-9a-f]{40}$'; then
  SHA="$REF"
  echo "引用已是完整哈希，直接使用"
else
  URL="https://github.com/${REPO}.git"
  SHA=""
  # 依次尝试：分支、附注标签（^{} 取指向的提交）、轻量标签、原样 ref
  for pat in "refs/heads/${REF}" "refs/tags/${REF}^{}" "refs/tags/${REF}" "${REF}"; do
    SHA="$(git ls-remote "$URL" "$pat" 2>/dev/null | head -1 | cut -f1)"
    [ -n "$SHA" ] && break
  done
fi

if ! printf '%s' "$SHA" | grep -qE '^[0-9a-f]{40}$'; then
  echo "::error::无法把引用 ${REF} 解析为提交哈希（仓库 ${REPO}）"
  exit 1
fi

SHORT="$(printf '%s' "$SHA" | cut -c1-12)"

echo "引用: ${REF}"
echo "提交: ${SHA}"
echo "短哈希: ${SHORT}"

echo "sha=${SHA}" >> "$OUTPUT"
echo "short=${SHORT}" >> "$OUTPUT"

echo "ZWRT_SHA=${SHA}" >> "$ENVFILE"
echo "ZWRT_SHA_SHORT=${SHORT}" >> "$ENVFILE"
echo "ZWRT_REF_RESOLVED=${REF}" >> "$ENVFILE"

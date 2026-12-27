#!/usr/bin/env bash
# 把 ZWRT 引用解析为固定的提交哈希，并写入后续步骤可用的环境变量。
# 用法: resolve-commit.sh <仓库全名> <引用>
set -euo pipefail

# 本地运行时写入 /dev/null，避免缺少 GITHUB_OUTPUT/GITHUB_ENV 时被 set -u 中断。
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"
ENVFILE="${GITHUB_ENV:-/dev/null}"

REPO="${1:?用法: resolve-commit.sh <仓库全名> <引用>}"
REF="${2:?用法: resolve-commit.sh <仓库全名> <引用>}"

if printf '%s' "$REF" | grep -qE '^[0-9a-f]{40}$'; then
  SHA="$REF"
  echo "引用已是完整哈希，直接使用"
else
  URL="https://github.com/${REPO}.git"
  SHA=""
  # 依次尝试分支、附注标签（解引用到提交）、轻量标签与原样 ref。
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

#!/usr/bin/env bash
# 清理 ci-artifact 历史分支，只保留最近若干个。
#
# 用法: prune-branches.sh <仓库全名> <保留个数>
#
# 环境变量:
#   GITEA_TOKEN    必填，Gitea 访问令牌；Actions 中由 secrets.GITEA_TOKEN 注入
#   GITEA_API_URL  可选，Gitea API 根地址；未设置时回退到 GITHUB_API_URL
#
# 分支名形如 ci-artifact/YYYYMMDD-HHmmss，按名称倒序即按时间倒序，
# 因此保留字典序最大的前 N 个，其余删除。
# Gitea 的列表 API 每页最多 50 条，这里按页取全后再清理，不依赖 GitHub CLI。
set -euo pipefail

REPO="${1:?用法: prune-branches.sh <仓库全名> <保留个数>}"
KEEP="${2:?用法: prune-branches.sh <仓库全名> <保留个数>}"

case "$KEEP" in
  ''|*[!0-9]*) echo "::error::保留个数必须是非负整数: $KEEP"; exit 1 ;;
esac
KEEP=$((10#$KEEP))

API="${GITEA_API_URL:-${GITHUB_API_URL:-}}"
API="${API%/}"
if [ -z "$API" ]; then
  echo "::error::未设置 GITEA_API_URL 或 GITHUB_API_URL，无法定位 Gitea API" >&2
  exit 1
fi
if [ -z "${GITEA_TOKEN:-}" ]; then
  echo "::error::未设置 GITEA_TOKEN，无法清理产物分支" >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-prune.XXXXXX")"
CURL_CFG="$WORK/curl.cfg"
RESP="$WORK/response.json"
ALL="$WORK/branches.txt"
: > "$ALL"

( umask 077; printf 'header = "Authorization: token %s"\n' "$GITEA_TOKEN" > "$CURL_CFG" )
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

api() {
  curl --silent --show-error --connect-timeout 15 -K "$CURL_CFG" "$@"
}

PAGE=1
PAGE_SIZE=50
while :; do
  code="$(api -o "$RESP" -w '%{http_code}' "$API/repos/$REPO/branches?page=$PAGE&limit=$PAGE_SIZE")" || {
    echo "::error::查询 Gitea 分支列表失败，无法连接 $API" >&2
    exit 1
  }
  if [ "$code" != 200 ]; then
    echo "::error::查询 Gitea 分支列表失败（HTTP $code）" >&2
    head -c 600 "$RESP" >&2 || true
    echo >&2
    exit 1
  fi
  count="$(python3 - "$RESP" "$ALL" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
if not isinstance(data, list):
    raise SystemExit("Gitea 分支列表响应不是数组")
with open(sys.argv[2], "a", encoding="utf-8") as out:
    for item in data:
        name = item.get("name", "") if isinstance(item, dict) else ""
        if name.startswith("ci-artifact/") and "\n" not in name and "\r" not in name:
            out.write(name + "\n")
print(len(data))
PY
)"
  if [ "$count" -lt "$PAGE_SIZE" ]; then
    break
  fi
  PAGE=$((PAGE + 1))
  if [ "$PAGE" -gt 200 ]; then
    echo "::error::Gitea 分支列表分页超过安全上限" >&2
    exit 1
  fi
done

mapfile -t branches < <(LC_ALL=C sort -r "$ALL")

echo "现有 ci-artifact 分支 ${#branches[@]} 个，保留最近 $KEEP 个"

if [ "${#branches[@]}" -le "$KEEP" ]; then
  echo "无需清理"
  exit 0
fi

for b in "${branches[@]:$KEEP}"; do
  echo "删除旧分支: $b"
  enc="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$b")"
  code="$(api -o "$RESP" -w '%{http_code}' -X DELETE "$API/repos/$REPO/branches/$enc")" || code=000
  case "$code" in
    200|204) ;;
    404) echo "::warning::分支 $b 已不存在，跳过" ;;
    *) echo "::warning::删除 $b 失败（HTTP $code），跳过"; head -c 300 "$RESP" >&2 || true; echo >&2 ;;
  esac
done

remaining=$(( ${#branches[@]} < KEEP ? ${#branches[@]} : KEEP ))
echo "清理完成，剩余 $remaining 个"

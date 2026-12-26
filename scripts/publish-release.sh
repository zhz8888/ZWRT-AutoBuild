#!/usr/bin/env bash
# 创建或替换 Gitea Release，并上传全部产物。
#
# 用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>
#
# 环境变量:
#   GITEA_TOKEN    必填，Gitea 访问令牌；Actions 中由 secrets.GITEA_TOKEN 注入
#   GITEA_API_URL  可选，Gitea API 根地址；未设置时回退到 GITHUB_API_URL
#
# Release 先以草稿创建并逐个上传附件，全部成功后才发布，避免半成品对外可见。
# 任何一步失败都会删除本次草稿；同名旧 Release 的处理与 GitHub CLI 的
# --cleanup-tag 一致：先删除旧 Release 与标签，再重新创建。
set -euo pipefail

ASSETS="$(cd "${1:?用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>}" && pwd)"
TAG="${2:?用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>}"
NAME="${3:?用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>}"
REPO="${4:?用法: publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>}"

API="${GITEA_API_URL:-${GITHUB_API_URL:-}}"
API="${API%/}"
if [ -z "$API" ]; then
  echo "::error::未设置 GITEA_API_URL 或 GITHUB_API_URL，无法定位 Gitea API" >&2
  exit 1
fi
if [ -z "${GITEA_TOKEN:-}" ]; then
  echo "::error::未设置 GITEA_TOKEN，拒绝匿名发布 Release" >&2
  exit 1
fi
if [ ! -s "$ASSETS/README.md" ]; then
  echo "::error::缺少发布说明 $ASSETS/README.md" >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "::error::发布 Release 需要 python3 解析 Gitea API 响应" >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-release.XXXXXX")"
CURL_CFG="$WORK/curl.cfg"
RESP="$WORK/response.json"
RELEASE_ID=""
PUBLISHED=0

# 令牌只写入临时 curl 配置，不出现在命令行参数、仓库配置或日志中。
( umask 077; printf 'header = "Authorization: token %s"\n' "$GITEA_TOKEN" > "$CURL_CFG" )

api() {
  curl --silent --show-error --connect-timeout 15 -K "$CURL_CFG" "$@"
}

cleanup() {
  if [ "$PUBLISHED" -eq 0 ] && [ -n "$RELEASE_ID" ]; then
    api -o /dev/null -X DELETE "$API/repos/$REPO/releases/$RELEASE_ID" >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

urlencode() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

json_field() {
  python3 - "$RESP" "$1" <<'PY'
import json
import sys

try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    data = {}
value = data.get(sys.argv[2], "") if isinstance(data, dict) else ""
print(value)
PY
}

show_failure() {
  echo "::error::$1（HTTP ${2:-unknown}）" >&2
  if [ -s "$RESP" ]; then
    head -c 600 "$RESP" >&2 || true
    echo >&2
  fi
}

ENC_TAG="$(urlencode "$TAG")"

# 同名标签已存在时先删除旧 Release 与标签，实现「覆盖发布」。
code="$(api -o "$RESP" -w '%{http_code}' "$API/repos/$REPO/releases/tags/$ENC_TAG")" || {
  echo "::error::查询 Gitea Release 失败，无法连接 $API" >&2
  exit 1
}
case "$code" in
  200)
    OLD_ID="$(json_field id)"
    echo "发布 $TAG 已存在（Release ID $OLD_ID），将替换其产物"
    if [ -z "$OLD_ID" ]; then
      echo "::error::Gitea 返回了缺少 id 的 Release 数据" >&2
      exit 1
    fi
    code="$(api -o "$RESP" -w '%{http_code}' -X DELETE "$API/repos/$REPO/releases/$OLD_ID")" || {
      echo "::error::删除旧 Gitea Release 失败" >&2
      exit 1
    }
    case "$code" in
      200|204) ;;
      *) show_failure "删除旧 Gitea Release 失败" "$code"; exit 1 ;;
    esac
    # 删除 Release 不会自动删除同名 Git 标签；标签删除失败不阻断，
    # 后续创建 Release 仍可复用已存在的标签。
    code="$(api -o /dev/null -w '%{http_code}' -X DELETE "$API/repos/$REPO/tags/$ENC_TAG")" || code=000
    case "$code" in
      200|204|404) ;;
      *) echo "::warning::删除旧标签 $TAG 返回 HTTP $code，将尝试复用该标签" ;;
    esac
    ;;
  404) ;;
  *) show_failure "查询 Gitea Release 失败" "$code"; exit 1 ;;
esac

# 用 python 生成 JSON，避免标签、名称或说明里的引号与换行破坏请求体。
CREATE="$WORK/create.json"
python3 - "$TAG" "$NAME" "$ASSETS/README.md" "$CREATE" <<'PY'
import json
import pathlib
import sys

tag, name, body_path, out = sys.argv[1:]
payload = {
    "tag_name": tag,
    "name": name,
    "body": pathlib.Path(body_path).read_text(encoding="utf-8"),
    "draft": True,
    "prerelease": False,
}
pathlib.Path(out).write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
PY

code="$(api -o "$RESP" -w '%{http_code}' -H 'Content-Type: application/json' \
  --data-binary "@$CREATE" -X POST "$API/repos/$REPO/releases")" || {
  echo "::error::创建 Gitea Release 草稿失败，无法连接 $API" >&2
  exit 1
}
if [ "$code" != 201 ] && [ "$code" != 200 ]; then
  show_failure "创建 Gitea Release 草稿失败" "$code"
  exit 1
fi
RELEASE_ID="$(json_field id)"
if [ -z "$RELEASE_ID" ]; then
  echo "::error::Gitea 创建 Release 后未返回 id" >&2
  exit 1
fi

mapfile -d '' files < <(find "$ASSETS" -type f ! -name README.md -print0 | sort -z)
if [ "${#files[@]}" -eq 0 ]; then
  echo "::error::没有任何可上传的 Release 附件" >&2
  exit 1
fi

total="${#files[@]}"
index=0
for file in "${files[@]}"; do
  index=$((index + 1))
  base="${file##*/}"
  size="$(du -h "$file" | cut -f1)"
  echo "[$index/$total] 上传 $base（$size）"
  enc_name="$(urlencode "$base")"
  code="$(api -o "$RESP" -w '%{http_code}' -F "attachment=@${file}" \
    "$API/repos/$REPO/releases/$RELEASE_ID/assets?name=$enc_name")" || {
    echo "::error::上传附件 $base 失败，无法连接 $API" >&2
    exit 1
  }
  if [ "$code" != 201 ] && [ "$code" != 200 ]; then
    show_failure "上传附件 $base 失败" "$code"
    exit 1
  fi
done

# 附件全部上传完成后才撤下草稿标记。
code="$(api -o "$RESP" -w '%{http_code}' -H 'Content-Type: application/json' \
  -X PATCH --data-binary '{"draft":false}' "$API/repos/$REPO/releases/$RELEASE_ID")" || {
  echo "::error::发布 Gitea Release 失败，无法连接 $API" >&2
  exit 1
}
if [ "$code" != 200 ]; then
  show_failure "发布 Gitea Release 失败" "$code"
  exit 1
fi
PUBLISHED=1

URL="$(json_field html_url)"
if [ -n "$URL" ]; then
  echo "已发布 $URL"
else
  echo "已发布 Release $TAG（$REPO）"
fi

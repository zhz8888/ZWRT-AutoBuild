#!/usr/bin/env bash
# 把固件镜像、全量 kmod 与全量 Target 软件包推送到 ci-artifact 分支。
# 用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>
set -euo pipefail

# 本地运行时没有 GITHUB_OUTPUT，写入 /dev/null 避免 set -u 报错。
OUTPUT="${GITHUB_OUTPUT:-/dev/null}"

SRC="$(cd "${1:?用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>}" && pwd)"
BRANCH="${2:?用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>}"
REPO="${3:?用法: publish-branch.sh <产物根目录> <分支名> <仓库全名>}"

mapfile -t META_FILES < <(find "$SRC/packages" -mindepth 3 -maxdepth 3 -type f -name build-meta.env 2>/dev/null | sort)
if [ "${#META_FILES[@]}" -eq 0 ]; then
  echo "::error::产物目录没有 target 元数据（packages/<board>/<subtarget>/build-meta.env）"
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 分支只承载产物，使用独立的仓库历史。
cd "$WORK"
git init -q -b "$BRANCH"
git config user.name  "ZWRT CI"
git config user.email "zwrt-ci@noreply.localhost"

TARGETS=()
for meta in "${META_FILES[@]}"; do
  pdir="${meta%/build-meta.env}"
  rel="${pdir#"$SRC/packages/"}"
  if [ ! -d "$SRC/images/$rel" ] || [ -z "$(find "$SRC/images/$rel" -type f -print -quit)" ]; then
    echo "::error::$rel 的固件镜像目录缺失或为空"
    exit 1
  fi
  TARGETS+=("$rel")
done

for rel in "${TARGETS[@]}"; do
  pdir="$SRC/packages/$rel"
  # shellcheck disable=SC1090
  set -a; . "$pdir/build-meta.env"; set +a
  : "${ZWRT_KVER:?缺少 ZWRT_KVER，无法确定 kmods 目录名}"
  : "${ZWRT_KREL:?缺少 ZWRT_KREL}"
  : "${ZWRT_VERMAGIC:?缺少 ZWRT_VERMAGIC}"
  KMOD_DIR="${ZWRT_KVER}-${ZWRT_KREL}-${ZWRT_VERMAGIC}"
  TARGET_DIR="targets/$rel"
  mkdir -p "$TARGET_DIR/packages" "$TARGET_DIR/kmods/$KMOD_DIR"

  # SDK、ImageBuilder 与工具链的 .tar.zst 不进入软件源，仅随 Release 发布。
  find "$SRC/images/$rel" -maxdepth 1 -type f ! -name '*.tar.zst' \
    -exec cp -a {} "$TARGET_DIR/" \;
  cp -a "$pdir/packages/." "$TARGET_DIR/packages/"
  cp -a "$pdir/kmods/$KMOD_DIR/." "$TARGET_DIR/kmods/$KMOD_DIR/"

  if [ -s "$pdir/public-key.pem" ]; then
    cp -a "$pdir/public-key.pem" "$TARGET_DIR/"
  fi

  # 索引缺失只告警，不阻断发布。
  for d in "$TARGET_DIR/packages" "$TARGET_DIR/kmods/$KMOD_DIR"; do
    [ -f "$d/packages.adb" ] || echo "::warning::$d 缺少 packages.adb"
    [ -f "$d/index.json" ]   || echo "::warning::$d 缺少 index.json"
  done
  echo "$rel: 固件 $(find "$TARGET_DIR" -maxdepth 1 -type f | wc -l) 个，包目录 $(find "$TARGET_DIR/packages" -type f | wc -l) 个，kmod $(find "$TARGET_DIR/kmods/$KMOD_DIR" -type f | wc -l) 个"
done

# 计算产物校验和，排除 .git 与 sha256sums.txt 自身。
find . -path ./.git -prune -o -type f ! -name sha256sums.txt -print0 \
  | sort -z | xargs -0 sha256sum > sha256sums.txt

{
  echo "# CI 产物 $BRANCH"
  echo ""
  echo "- ZWRT 引用：\`${ZWRT_REF:-unknown}\`"
  echo "- 目标架构：\`aarch64_cortex-a53\`"
  echo "- 生成时间：$(TZ=Asia/Shanghai date +%Y-%m-%dT%H:%M:%S%z)"
  echo "- ZWRT 提交：\`${ZWRT_SHA:-unknown}\`"
  echo "- 触发的提交：${GITHUB_SHA:-${GITEA_SHA:-unknown}}"
  echo ""
  echo "## 目录布局"
  echo ""
  echo "对齐 immortalwrt 官方软件仓库：\`targets/<目标>/<子目标>/\` 下放固件，"
  echo "其 \`packages/\` 与 \`kmods/<内核版本>-<发布号>-<vermagic>/\` 分别为 Target 包与内核模块。"
  echo ""
  echo "| 目标 | 固件 | packages | kmods |"
  echo "| :--- | ---: | ---: | ---: |"
  for rel in "${TARGETS[@]}"; do
    echo "| \`$rel\` | $(find "targets/$rel" -maxdepth 1 -type f | wc -l) | $(find "targets/$rel/packages" -type f | wc -l) | $(find "targets/$rel/kmods" -type f | wc -l) |"
  done
  echo ""
  echo "校验和见 \`sha256sums.txt\`。"
} > BUILD-INFO.md

git add -A
git commit -q -m "ci: $BRANCH"

if [ -n "${ZWRT_PUSH_URL:-}" ]; then
  PUSH_URL="$ZWRT_PUSH_URL"
else
  SERVER="${GITEA_SERVER_URL:-${GITHUB_SERVER_URL:-}}"
  SERVER="${SERVER%/}"
  if [ -z "$SERVER" ]; then
    echo "::error::未设置 GITEA_SERVER_URL 或 GITHUB_SERVER_URL，无法定位 Gitea 实例" >&2
    exit 1
  fi
  if [ -z "${GITEA_TOKEN:-}" ]; then
    echo "::error::未设置 GITEA_TOKEN，无法推送产物分支" >&2
    exit 1
  fi
  PUSH_URL="${SERVER}/${REPO}.git"

  # 通过 GIT_ASKPASS 提供令牌，避免令牌进入推送 URL、命令行、仓库配置或日志。
  ASKPASS="$WORK/git-askpass.sh"
  cat > "$ASKPASS" <<'EOF'
#!/bin/sh
case "$1" in
  *Username*) printf '%s\n' "${ZWRT_GIT_USER:-git}" ;;
  *Password*) printf '%s\n' "${GITEA_TOKEN:-}" ;;
  *) exit 1 ;;
esac
EOF
  chmod 700 "$ASKPASS"
  export ZWRT_GIT_USER="${REPO%%/*}"
  export GIT_ASKPASS="$ASKPASS"
  export GIT_TERMINAL_PROMPT=0
fi
git push --force "$PUSH_URL" "$BRANCH"

echo "已推送分支 $BRANCH 到 $REPO"
echo "branch=$BRANCH" >> "$OUTPUT"

#!/usr/bin/env bash
# Gitea CI 迁移回归：离线验证工作流结构、上游浅克隆、Gitea Release 发布、
# 附件上传失败回滚与 ci-artifact 分支清理。只访问本地回环 HTTP 桩，不访问真实 Gitea。
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-gitea-ci-test.XXXXXX")"
SERVER_PID=""
cleanup() {
  if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; fi
  [ "${KEEP_WORK:-0}" = 1 ] && { echo "保留测试目录: $WORK" >&2; return 0; }
  rm -rf "$WORK"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

stop_server() {
  if [ -n "$SERVER_PID" ]; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
    SERVER_PID=""
  fi
}

# start_server <名称> [初始状态文件] [注入失败的附件名]
start_server() {
  local name="$1" state="${2:-}" fail_asset="${3:-}"
  local port_file="$WORK/$name.port" audit="$WORK/$name.audit.jsonl"
  : > "$audit"
  MOCK_TOKEN="test-token" MOCK_FAIL_ASSET="$fail_asset" \
    python3 "$REPO_DIR/tests/gitea_mock.py" "$port_file" "$audit" ${state:+"$state"} &
  SERVER_PID=$!
  AUDIT_LOG="$audit"
  for _ in $(seq 1 100); do
    [ -s "$port_file" ] && break
    sleep 0.05
  done
  [ -s "$port_file" ] || fail "Gitea 桩 $name 未启动"
  PORT="$(cat "$port_file")"
  export GITEA_API_URL="http://127.0.0.1:$PORT/api/v1"
}

export TMPDIR="$WORK/tmp"
mkdir -p "$TMPDIR"

echo "== 1. 工作流使用 Gitea Actions ubuntu-24.04、单一全量构建且无跨次缓存 =="
python3 - "$REPO_DIR" <<'PY'
from pathlib import Path
import re
import sys

repo = Path(sys.argv[1])
old = repo / ".github/workflows/zwrt-autobuild.yml"
assert not old.exists(), "旧的 GitHub 工作流不应继续存在"
text = (repo / ".gitea/workflows/zwrt-autobuild.yml").read_text(encoding="utf-8")
runs_on = re.findall(r"(?m)^    runs-on: (.+)$", text)
assert runs_on == ["ubuntu-24.04"] * 3, runs_on
jobs = re.findall(r"(?m)^  ([A-Za-z0-9_-]+):\s*$", text.split("\njobs:\n", 1)[1])
assert jobs == ["prepare", "build", "publish"], jobs
assert "secrets.GITHUB_TOKEN" not in text and "GH_TOKEN" not in text
assert "secrets.GITEA_TOKEN" in text
assert text.count("uses: actions/download-artifact@v8") == 2
assert "https://gitea.com/" not in text
assert text.count("DOWNLOAD_TOOL_CUSTOM: ${{ github.workspace }}/repo/scripts/download-tool.sh") == 1
assert "DOWNLOAD_MIRROR: https://sources-cdn.immortalwrt.org" in text
assert "RAW_GITHUB_PROXY: https://gh-proxy.com/" in text and "gh-proxy.org" not in text
# GNU tar 的 configure 默认拒绝 root 用户。
assert 'FORCE_UNSAFE_CONFIGURE: "1"' in text
for mirror in ("GOPROXY: https://goproxy.cn,direct", "NPM_CONFIG_REGISTRY: https://registry.npmmirror.com",
               "PIP_INDEX_URL: https://mirrors.ustc.edu.cn/pypi/simple"):
    assert mirror in text, mirror
# 自建仓库的检出保留 actions/checkout；上游扫描与全量构建由脚本直接获取。
assert text.count("actions/checkout@v7") == 3
assert text.count("scripts/checkout-zwrt.sh") == 2
assert "github.com/fxfall/ZWRT" not in "\n".join(l for l in text.splitlines() if "runs-on" in l)
assert "free-disk.sh" not in "\n".join(l for l in text.splitlines() if not l.lstrip().startswith("#"))
# 三个作业检出本仓库后都要自行启用 gh-proxy.com。
assert text.count("- name: 配置 GitHub 加速源与 Cargo 国内镜像") == 3
assert text.count("bash repo/scripts/configure-github-proxy.sh") == 3
assert text.count("bash repo/scripts/configure-cargo-mirror.sh") == 3

# 取消独立的 SDK 作业与全部跨次缓存步骤，只保留一次从零全量构建。
assert "build-sdk" not in text
assert "actions/cache" not in text
for forbidden in ("sdk-key", "sdk-staging", "sdk-artifact", "cache-hit", "actions/download-artifact@v8"):
    if forbidden == "actions/download-artifact@v8":
        continue
    assert forbidden not in text, forbidden
build = text.split("\n  build:\n", 1)[1].split("\n  publish:\n", 1)[0]
assert "uses: actions/download-artifact" not in build
assert "python3 repo/scripts/gen-config.py zwrt" in build
assert "bash repo/scripts/build.sh zwrt build.log" in build
assert "- name: 收集固件镜像与构建工具归档" in build
assert "tools/compile" not in build and "toolchain/compile" not in build
assert "rm -rf zwrt out dist " in build
assert build.index("清理上次构建残留") < build.index("检出本仓库") < build.index("checkout-zwrt.sh zwrt")
for removed in ("BUILD_ALL_PACKAGES", "BUILD_ALL_KMODS", "inputs.build_packages", "inputs.build_all_kmods", "inputs.devices"):
    assert removed not in text, removed
dispatch = text.split("  workflow_dispatch:\n", 1)[1].split("\npermissions:", 1)[0]
inputs = re.findall(r"(?m)^      ([a-z_]+):$", dispatch)
assert inputs == ["ref", "release_tag"], inputs
print("ok - 三个作业统一使用 ubuntu-24.04；无 build-sdk 与缓存，输入只剩 ref/release_tag，构建前清理残留")
PY

echo "== 2. 上游源码脚本按固定提交浅克隆，可重复覆盖目标目录 =="
UPSTREAM="$WORK/upstream"
git init -q -b next "$UPSTREAM"
git -C "$UPSTREAM" config user.name "Fixture"
git -C "$UPSTREAM" config user.email "fixture@example.invalid"
printf 'upstream fixture\n' > "$UPSTREAM/README.fixture"
git -C "$UPSTREAM" add README.fixture
git -C "$UPSTREAM" commit -q -m "fixture commit"
UP_SHA="$(git -C "$UPSTREAM" rev-parse HEAD)"
ZWRT_REPO_URL="$UPSTREAM" bash "$REPO_DIR/scripts/checkout-zwrt.sh" "$WORK/checkout/zwrt" "$UP_SHA" > "$WORK/checkout.out"
[ "$(git -C "$WORK/checkout/zwrt" rev-parse HEAD)" = "$UP_SHA" ] || fail "检出提交不匹配"
grep -q '^upstream fixture$' "$WORK/checkout/zwrt/README.fixture" || fail "工作树内容缺失"
printf 'stale\n' > "$WORK/checkout/zwrt/stale-file"
ZWRT_REPO_URL="$UPSTREAM" bash "$REPO_DIR/scripts/checkout-zwrt.sh" "$WORK/checkout/zwrt" "$UP_SHA" >/dev/null
[ ! -e "$WORK/checkout/zwrt/stale-file" ] || fail "重复检出应清理旧工作树"
REAL_GIT="$(command -v git)"
WRAP="$WORK/fakebin"
mkdir -p "$WRAP"
cat > "$WRAP/git" <<EOF
#!/bin/sh
case " \$* " in
  *" fetch "*)
    n=\$(cat "$WORK/fetch-count" 2>/dev/null || echo 0)
    n=\$((n + 1))
    echo "\$n" > "$WORK/fetch-count"
    if [ "\$n" -eq 1 ]; then echo "simulated transient fetch failure" >&2; exit 128; fi
    ;;
esac
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$WRAP/git"
PATH="$WRAP:$PATH" ZWRT_GIT_RETRY_DELAY=0 ZWRT_REPO_URL="$UPSTREAM" \
  bash "$REPO_DIR/scripts/checkout-zwrt.sh" "$WORK/checkout-retry/zwrt" "$UP_SHA" > "$WORK/checkout-retry.out" 2> "$WORK/checkout-retry.err"
[ "$(cat "$WORK/fetch-count")" = 2 ] || fail "上游检出首次失败后应重试一次"
grep -q '第 1/4 次' "$WORK/checkout-retry.out" || fail "缺少重试告警"
[ "$(git -C "$WORK/checkout-retry/zwrt" rev-parse HEAD)" = "$UP_SHA" ] || fail "重试后检出提交不匹配"
echo "ok - 检出固定提交、清理旧目录，并在临时 fetch 失败后自动重试"

echo "== 2b. OpenWrt 下载工具只把 GitHub 文件请求改写到镜像，其余 URL 直连 =="
FAKE_CURL_BIN="$WORK/fakecurl"
mkdir -p "$FAKE_CURL_BIN"
cat > "$FAKE_CURL_BIN/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$CURL_ARGS_OUT"
EOF
chmod +x "$FAKE_CURL_BIN/curl"
GH_URL="https://github.com/ebiggers/libdeflate/releases/download/v1.25/libdeflate-1.25.tar.gz"
CURL_ARGS_OUT="$WORK/curl-github.args" PATH="$FAKE_CURL_BIN:$PATH" RAW_GITHUB_PROXY="https://gh-proxy.com/" \
  bash "$REPO_DIR/scripts/download-tool.sh" "$GH_URL"
[ "$(tail -1 "$WORK/curl-github.args")" = "https://gh-proxy.com/$GH_URL" ] || fail "GitHub Release 下载未走镜像"
grep -qx -- '--fail' "$WORK/curl-github.args" || fail "下载工具应启用 curl --fail"
CURL_ARGS_OUT="$WORK/curl-raw.args" PATH="$FAKE_CURL_BIN:$PATH" GITHUB_DOWNLOAD_PROXY="https://mirror.example/" RAW_GITHUB_PROXY="https://ignored.example/" \
  bash "$REPO_DIR/scripts/download-tool.sh" "https://raw.githubusercontent.com/a/b/main/file.txt"
[ "$(tail -1 "$WORK/curl-raw.args")" = "https://mirror.example/https://raw.githubusercontent.com/a/b/main/file.txt" ] || fail "raw 下载未使用专用镜像变量"
CURL_ARGS_OUT="$WORK/curl-direct.args" PATH="$FAKE_CURL_BIN:$PATH" RAW_GITHUB_PROXY="https://gh-proxy.com/" \
  bash "$REPO_DIR/scripts/download-tool.sh" "https://sources-cdn.immortalwrt.org/example.tar.gz"
[ "$(tail -1 "$WORK/curl-direct.args")" = "https://sources-cdn.immortalwrt.org/example.tar.gz" ] || fail "非 GitHub URL 不应被改写"
echo "ok - GitHub Release/raw 文件经镜像，其他源保持直连"

echo "== 2c. build.sh 校验全量产物并以命令行变量传入镜像工具，download-sources.sh 同理 =="
FAKE_MAKE_BIN="$WORK/fakemake"
mkdir -p "$FAKE_MAKE_BIN"
cat > "$FAKE_MAKE_BIN/make" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$MAKE_ARGS_OUT"
exit "${FAKE_MAKE_EXIT:-0}"
EOF
chmod +x "$FAKE_MAKE_BIN/make"
FAKE_ROOT="$WORK/fake-zwrt"
FAKE_BIN="$FAKE_ROOT/bin/targets/zte/zx279133"
mkdir -p "$FAKE_BIN/packages"
printf 'kernel\n' > "$FAKE_BIN/packages/kernel-7.3.9.apk"
printf 'image\n' > "$FAKE_BIN/test-squashfs-sysupgrade.bin"
printf 'sdk\n' > "$FAKE_BIN/zwrt-sdk-zte-zx279133_gcc-test.tar.zst"
printf 'imagebuilder\n' > "$FAKE_BIN/zwrt-imagebuilder-zte-zx279133.test.tar.zst"
printf 'toolchain\n' > "$FAKE_BIN/zwrt-toolchain-zte-zx279133_gcc-test.tar.zst"
MAKE_ARGS_OUT="$WORK/make-world.args" PATH="$FAKE_MAKE_BIN:$PATH" \
  ZWRT_TARGET=zte/zx279133 DOWNLOAD_TOOL_CUSTOM=/opt/zwrt/download-tool.sh GITHUB_OUTPUT="$WORK/build-output" \
  bash "$REPO_DIR/scripts/build.sh" "$FAKE_ROOT" "$WORK/build.log" > "$WORK/build.out"
grep -Fxq 'CONFIG_DOWNLOAD_TOOL_CUSTOM=/opt/zwrt/download-tool.sh' "$WORK/make-world.args" || fail "make world 未收到镜像工具变量"
grep -Fxq 'world' "$WORK/make-world.args" || fail "build.sh 未调用 make world"
grep -Fxq 'rc=0' "$WORK/build-output" || fail "build.sh 成功退出码未写入输出"
for kind in sdk imagebuilder toolchain; do
  CASE_ROOT="$WORK/fake-zwrt-no-$kind"
  cp -a "$FAKE_ROOT" "$CASE_ROOT"
  case "$kind" in
    sdk) rm "$CASE_ROOT/bin/targets/zte/zx279133/"zwrt-sdk-*.tar.zst ;;
    imagebuilder) rm "$CASE_ROOT/bin/targets/zte/zx279133/"zwrt-imagebuilder-*.tar.zst ;;
    toolchain) rm "$CASE_ROOT/bin/targets/zte/zx279133/"zwrt-toolchain-*.tar.zst ;;
  esac
  set +e
  MAKE_ARGS_OUT="$WORK/make-world-no-$kind.args" PATH="$FAKE_MAKE_BIN:$PATH" \
    ZWRT_TARGET=zte/zx279133 GITHUB_OUTPUT="$WORK/build-output-no-$kind" \
    bash "$REPO_DIR/scripts/build.sh" "$CASE_ROOT" "$WORK/build-no-$kind.log" > "$WORK/build-no-$kind.out" 2>&1
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "缺少 $kind 归档时构建应失败"
  grep -Fxq 'rc=1' "$WORK/build-output-no-$kind" || fail "缺少 $kind 归档时应写入 rc=1"
done
# make world 返回非零但关键产物齐全：部分可选软件包失败，rc=2 且脚本成功退出。
set +e
MAKE_ARGS_OUT="$WORK/make-world-partial.args" FAKE_MAKE_EXIT=2 PATH="$FAKE_MAKE_BIN:$PATH" \
  ZWRT_TARGET=zte/zx279133 GITHUB_OUTPUT="$WORK/build-output-partial" \
  bash "$REPO_DIR/scripts/build.sh" "$FAKE_ROOT" "$WORK/build-partial.log" > "$WORK/build-partial.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "关键产物齐全时部分可选包失败应返回 0"
grep -Fxq 'rc=2' "$WORK/build-output-partial" || fail "部分可选包失败应写入 rc=2"
grep -q '部分可选软件包编译失败' "$WORK/build-partial.out" || fail "缺少部分软件包失败告警"
MAKE_ARGS_OUT="$WORK/make-download.args" PATH="$FAKE_MAKE_BIN:$PATH" \
  DOWNLOAD_TOOL_CUSTOM=/opt/zwrt/download-tool.sh \
  bash "$REPO_DIR/scripts/download-sources.sh" "$FAKE_ROOT" > "$WORK/download-sources.out"
grep -Fxq 'CONFIG_DOWNLOAD_TOOL_CUSTOM=/opt/zwrt/download-tool.sh' "$WORK/make-download.args" || fail "make download 未收到镜像工具变量"
grep -Fxq 'download' "$WORK/make-download.args" || fail "download-sources.sh 未调用 make download"
echo "ok - build.sh 要求镜像/内核/SDK/ImageBuilder/工具链齐全，部分可选包失败记 rc=2；make 命令行变量正确"

echo "== 2d. Ubuntu apt 源切换到中科大镜像，兼容 deb822 与传统格式且可重复执行 =="
APT_ROOT="$WORK/apt-root"
mkdir -p "$APT_ROOT/etc/apt/sources.list.d"
cat > "$APT_ROOT/etc/apt/sources.list.d/ubuntu.sources" <<'EOF'
Types: deb
URIs: http://archive.ubuntu.com/ubuntu/
Suites: noble noble-updates
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: http://security.ubuntu.com/ubuntu/
Suites: noble-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
cat > "$APT_ROOT/etc/apt/sources.list" <<'EOF'
deb http://us.archive.ubuntu.com/ubuntu noble main restricted
deb https://security.ubuntu.com/ubuntu noble-security main restricted
EOF
ZWRT_APT_ROOT="$APT_ROOT" bash "$REPO_DIR/scripts/configure-apt-mirror.sh" > "$WORK/apt-mirror.out"
grep -q '共更新 2 个文件' "$WORK/apt-mirror.out" || fail "apt 源改写计数错误"
[ "$(grep -c 'URIs: http://mirrors.ustc.edu.cn/ubuntu/' "$APT_ROOT/etc/apt/sources.list.d/ubuntu.sources")" = 2 ] || fail "deb822 apt 源未全部切到中科大"
[ "$(grep -c '^deb .*mirrors.ustc.edu.cn/ubuntu noble' "$APT_ROOT/etc/apt/sources.list")" = 2 ] || fail "传统 apt 源未全部切到中科大"
if grep -qE '(archive|security)\.ubuntu\.com' "$APT_ROOT/etc/apt/sources.list" "$APT_ROOT/etc/apt/sources.list.d/ubuntu.sources"; then fail "仍残留 Ubuntu 官方 apt 主机"; fi
APT_HASH="$(sha256sum "$APT_ROOT/etc/apt/sources.list" | cut -d' ' -f1)"
ZWRT_APT_ROOT="$APT_ROOT" bash "$REPO_DIR/scripts/configure-apt-mirror.sh" > "$WORK/apt-mirror-again.out"
grep -q '已是中科大镜像或无需改写' "$WORK/apt-mirror-again.out" || fail "已切换的 apt 源不应重复改写"
[ "$APT_HASH" = "$(sha256sum "$APT_ROOT/etc/apt/sources.list" | cut -d' ' -f1)" ] || fail "重复执行改变了 apt 源内容"
echo "ok - deb822 与传统 apt 源均切换到中科大，已有配置保持不变"

echo "== 2e. 作业内 Git 全局加速只允许 gh-proxy.com，且重复执行保持单条规则 =="
GIT_HOME="$WORK/git-home"
mkdir -p "$GIT_HOME"
HOME="$GIT_HOME" RAW_GITHUB_PROXY="https://gh-proxy.com/" \
  bash "$REPO_DIR/scripts/configure-github-proxy.sh" > "$WORK/git-proxy.out"
GIT_KEY="url.https://gh-proxy.com/https://github.com/.insteadOf"
[ "$(HOME="$GIT_HOME" git config --global --get "$GIT_KEY")" = "https://github.com/" ] || fail "GitHub 克隆未重写到 gh-proxy.com"
HOME="$GIT_HOME" RAW_GITHUB_PROXY="https://gh-proxy.com" \
  bash "$REPO_DIR/scripts/configure-github-proxy.sh" >/dev/null
[ "$(grep -c 'insteadOf = https://github.com/' "$GIT_HOME/.gitconfig")" = 1 ] || fail "重复配置产生了重复 insteadOf 规则"
if HOME="$GIT_HOME" RAW_GITHUB_PROXY="https://gh-proxy.org/" \
  bash "$REPO_DIR/scripts/configure-github-proxy.sh" > "$WORK/git-proxy-bad.out" 2>&1; then
  fail "应拒绝非 gh-proxy.com 的 GitHub 加速源"
fi
grep -q '只允许 https://gh-proxy.com/' "$WORK/git-proxy-bad.out" || fail "拒绝原因不明确"
if grep -q 'gh-proxy.org' "$GIT_HOME/.gitconfig"; then fail "拒绝的加速源不应写入 gitconfig"; fi
echo "ok - 作业内写入并校验 gh-proxy.com Git 加速规则，非法源被拒绝"
HOME="$GIT_HOME" bash "$REPO_DIR/scripts/configure-cargo-mirror.sh" > "$WORK/cargo-mirror.out"
grep -Fq 'replace-with = "ustc"' "$GIT_HOME/.cargo/config.toml" || fail "Cargo 未切换到中科大镜像"
grep -Fq 'sparse+https://mirrors.ustc.edu.cn/crates.io-index/' "$GIT_HOME/.cargo/config.toml" || fail "Cargo 稀疏索引地址不正确"
echo "ok - 作业内写入中科大 Cargo 稀疏索引配置"

echo "== 3. 新建 Gitea Release：先草稿上传全部附件，最后发布 =="
ASSETS="$WORK/assets"
mkdir -p "$ASSETS"
printf '# 发布说明\n\n测试附件。\n' > "$ASSETS/README.md"
printf 'firmware\n' > "$ASSETS/firmware-a.bin"
printf 'packages\n' > "$ASSETS/packages+build.tar.gz"
printf 'log\n' > "$ASSETS/build log.txt"
start_server publish-new
GITEA_TOKEN="test-token" bash "$REPO_DIR/scripts/publish-release.sh" "$ASSETS" \
  "CI_20261226_210000" "CI 20261226_210000" "testowner/testrepo" > "$WORK/publish-new.out" 2> "$WORK/publish-new.err"
grep -q '已发布 http://gitea.test/testowner/testrepo/releases/tag/CI_20261226_210000' "$WORK/publish-new.out" || fail "缺少发布 URL"
if grep -q 'test-token' "$WORK/publish-new.out" "$WORK/publish-new.err" "$AUDIT_LOG"; then fail "令牌泄露到输出或审计日志"; fi
[ -z "$(ls -A "$TMPDIR")" ] || fail "临时文件未清理"
python3 - "$AUDIT_LOG" <<'PY'
import json
import sys

events = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8")]
assert events[0]["path"] == "release-by-tag" and events[0].get("status") == 404
create = [e for e in events if e["path"] == "create-release"]
assert len(create) == 1 and create[0]["draft"] is True and create[0]["tag"] == "CI_20261226_210000"
assets = [e for e in events if e["path"] == "asset" and e["ok"]]
assert {a["name"] for a in assets} == {"firmware-a.bin", "packages+build.tar.gz", "build log.txt"}, assets
assert all(a["multipart"] for a in assets)
assert events[-1]["path"] == "release" and events[-1]["draft"] is False, events[-1]
assert events[-2]["path"] == "asset", "全部附件上传完成后才能撤销草稿"
assert not [e for e in events if e["method"] == "DELETE"], "新发布不应删除任何对象"
print("ok - 中文与带加号/空格的文件名全部上传，草稿最后发布，未泄露令牌")
PY
stop_server

echo "== 4. 同名发布覆盖：先删除旧 Release 与标签，再创建新版本 =="
STATE="$WORK/existing.json"
cat > "$STATE" <<'JSON'
{"releases":[{"id":7,"tag_name":"CI_EXISTING","name":"旧发布","body":"old","draft":false,"prerelease":false,"assets":[{"id":1,"name":"old.bin","size":3}]}],"tags":["CI_EXISTING"],"branches":["main"]}
JSON
start_server publish-existing "$STATE"
GITEA_TOKEN="test-token" bash "$REPO_DIR/scripts/publish-release.sh" "$ASSETS" \
  "CI_EXISTING" "CI 新名称" "testowner/testrepo" > "$WORK/publish-existing.out" 2> "$WORK/publish-existing.err"
grep -q '已存在（Release ID 7），将替换其产物' "$WORK/publish-existing.out" || fail "未提示覆盖旧发布"
python3 - "$AUDIT_LOG" <<'PY'
import json
import sys

events = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8")]
assert events[0]["path"] == "release-by-tag" and events[0].get("status") is None
assert [(e["method"], e["path"]) for e in events[:4]] == [
    ("GET", "release-by-tag"), ("DELETE", "release"), ("DELETE", "tag"), ("POST", "create-release"),
], events[:4]
assert events[1]["id"] == 7 and events[1]["existed"]
assert events[2]["tag"] == "CI_EXISTING" and events[2]["existed"]
assert events[3]["draft"] is True and events[3]["id"] != 7
assert events[-1]["path"] == "release" and events[-1]["draft"] is False
print("ok - 覆盖时清理旧 Release 与标签，再上传新附件并发布")
PY
stop_server

echo "== 5. 附件上传失败：不发布草稿，自动删除半成品 Release =="
FAIL_DIR="$WORK/fail-assets"
mkdir -p "$FAIL_DIR"
printf '# 失败回滚测试\n' > "$FAIL_DIR/README.md"
printf 'ok\n' > "$FAIL_DIR/aa-ok.bin"
printf 'fail\n' > "$FAIL_DIR/zz-fail.bin"
start_server publish-fail "" "zz-fail.bin"
set +e
GITEA_TOKEN="test-token" bash "$REPO_DIR/scripts/publish-release.sh" "$FAIL_DIR" \
  "CI_FAIL_ROLLBACK" "CI 失败回滚" "testowner/testrepo" > "$WORK/publish-fail.out" 2> "$WORK/publish-fail.err"
RC=$?
set -e
[ "$RC" -ne 0 ] || fail "附件注入失败时脚本应非零退出"
grep -q '上传附件 zz-fail.bin 失败' "$WORK/publish-fail.err" || fail "错误信息未指出失败附件"
if grep -q 'test-token' "$WORK/publish-fail.out" "$WORK/publish-fail.err"; then fail "失败路径泄露令牌"; fi
python3 - "$AUDIT_LOG" <<'PY'
import json
import sys

events = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8")]
assert events[0]["path"] == "release-by-tag" and events[0].get("status") == 404
assert events[1]["path"] == "create-release" and events[1]["draft"] is True
failed = [e for e in events if e["path"] == "asset" and not e["ok"]]
assert [e["name"] for e in failed] == ["zz-fail.bin"], failed
assert events[-1]["method"] == "DELETE" and events[-1]["path"] == "release" and events[-1]["existed"], events
assert not [e for e in events if e["path"] == "release" and e["method"] == "PATCH"], "上传失败绝不能发布"
print("ok - 失败后删除草稿，未产生对外可见的半成品 Release")
PY
stop_server

echo "== 6. 分支清理跨页读取，只保留字典序最新的 N 个 ci-artifact 分支 =="
BR_STATE="$WORK/branches.json"
python3 - "$BR_STATE" <<'PY'
import json
import sys

names = ["main", "feature/other"]
names += [f"ci-artifact/20260101-{i:06d}" for i in range(57)]
json.dump({"branches": names}, open(sys.argv[1], "w", encoding="utf-8"))
PY
start_server prune "$BR_STATE"
GITEA_TOKEN="test-token" bash "$REPO_DIR/scripts/prune-branches.sh" testowner/testrepo 4 > "$WORK/prune.out"
grep -q '现有 ci-artifact 分支 57 个，保留最近 4 个' "$WORK/prune.out" || fail "分支计数错误"
grep -q '清理完成，剩余 4 个' "$WORK/prune.out" || fail "保留计数错误"
if grep -q 'test-token' "$WORK/prune.out"; then fail "清理输出泄露令牌"; fi
python3 - "$AUDIT_LOG" <<'PY'
import json
import sys

events = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8")]
gets = [e for e in events if e["path"] == "branches"]
assert [g["page"] for g in gets] == [1, 2], gets
deletes = [e["name"] for e in events if e["method"] == "DELETE"]
expected = {f"ci-artifact/20260101-{i:06d}" for i in range(53)}
assert set(deletes) == expected and len(deletes) == 53, (len(deletes), set(deletes) ^ expected)
assert "main" not in deletes and "feature/other" not in deletes
print("ok - 分页读取 57 个产物分支，删除 53 个较旧分支，其他分支不受影响")
PY
GITEA_TOKEN="test-token" bash "$REPO_DIR/scripts/prune-branches.sh" testowner/testrepo 4 > "$WORK/prune-noop.out"
grep -q '无需清理' "$WORK/prune-noop.out" || fail "保留数以内应直接跳过清理"
stop_server

echo "全部 Gitea CI 迁移回归测试通过。"

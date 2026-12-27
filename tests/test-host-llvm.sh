#!/usr/bin/env bash
# 宿主机 LLVM 登记与 CI 编排回归：不安装 LLVM、不编译，只构造假的 LLVM 工具目录，
# 验证 setup-host-llvm.sh 的路径登记、版本校验、幂等与错误分支；同时检查工作流已把
# llvm-bpf 源码编译替换为预编译登记；工作流只保留无缓存的全量构建，不再单独构建 SDK。
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-host-llvm-test.XXXXXX")"
cleanup() { [ "${KEEP_WORK:-0}" = 1 ] && { echo "保留测试目录: $WORK" >&2; return 0; }; rm -rf "$WORK"; }
trap cleanup EXIT

make_fake_llvm() {
  local dir="$1" version="$2" tool
  rm -rf "$dir"
  mkdir -p "$dir"
  cat > "$dir/clang" <<EOF
#!/usr/bin/env bash
echo "Ubuntu clang version $version (1ubuntu1)"
EOF
  chmod +x "$dir/clang"
  for tool in llc opt llvm-dis llvm-strip; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dir/$tool"
    chmod +x "$dir/$tool"
  done
}

ROOT="$WORK/zwrt"
mkdir -p "$ROOT"
FAKE="$WORK/llvm/bin"
make_fake_llvm "$FAKE" "18.1.3"

echo "== 1. 登记宿主机 LLVM =="
HOST_LLVM_BIN="$FAKE" bash "$REPO_DIR/scripts/setup-host-llvm.sh" "$ROOT" > "$WORK/ok.log"
test -L "$ROOT/llvm-bpf/bin"
test "$(readlink "$ROOT/llvm-bpf/bin")" = "$FAKE"
test "$(cat "$ROOT/llvm-bpf/.llvm-version")" = "18.1.3"
grep -q "clang 18.1.3" "$WORK/ok.log"

echo "== 2. 幂等重跑 =="
HOST_LLVM_BIN="$FAKE" bash "$REPO_DIR/scripts/setup-host-llvm.sh" "$ROOT" >/dev/null
test -L "$ROOT/llvm-bpf/bin"
test "$(readlink "$ROOT/llvm-bpf/bin")" = "$FAKE"

echo "== 3. 缺少配套工具时报错 =="
BAD="$WORK/bad-llvm/bin"
BAD_ROOT="$WORK/zwrt-bad"
mkdir -p "$BAD" "$BAD_ROOT"
cp "$FAKE/clang" "$BAD/clang"
if HOST_LLVM_BIN="$BAD" bash "$REPO_DIR/scripts/setup-host-llvm.sh" "$BAD_ROOT" > "$WORK/bad.log" 2>&1; then
  echo "FAIL: 缺少 llc/opt/llvm-dis/llvm-strip 时应当失败" >&2
  exit 1
fi
grep -q "未找到可用的宿主机 LLVM 工具链" "$WORK/bad.log"

echo "== 4. clang 版本低于 12 时报错且不破坏已有登记 =="
OLD="$WORK/old-llvm/bin"
make_fake_llvm "$OLD" "10.0.0"
if HOST_LLVM_BIN="$OLD" bash "$REPO_DIR/scripts/setup-host-llvm.sh" "$ROOT" > "$WORK/old.log" 2>&1; then
  echo "FAIL: 旧版 clang 应当失败" >&2
  exit 1
fi
grep -q "要求 >= 12" "$WORK/old.log"
test "$(readlink "$ROOT/llvm-bpf/bin")" = "$FAKE"
test "$(cat "$ROOT/llvm-bpf/.llvm-version")" = "18.1.3"

echo "== 5. 工作流编排与校验脚本 =="
python3 - "$REPO_DIR" <<'PY'
from pathlib import Path
import re
import sys

repo = Path(sys.argv[1])
text = (repo / ".gitea/workflows/zwrt-autobuild.yml").read_text(encoding="utf-8")

def job_block(name):
    m = re.search(rf"^  {re.escape(name)}:\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)", text, re.M | re.S)
    assert m, f"未找到 job {name}"
    return m.group(1)

prepare = job_block("prepare")
build = job_block("build")
assert "build-sdk" not in text, "独立的 build-sdk 作业应已删除"
assert "actions/cache" not in text, "工作流不应再使用 Actions 缓存"
assert "sdk-key" not in text and "sdk-staging" not in text and "sdk-artifact" not in text, "SDK 缓存键、打包与兜底步骤应已删除"

assert "resolve-commit.sh" in prepare, "prepare 仍应解析提交"
assert "id: date" in prepare and "steps.date.outputs.date" in prepare

assert "timeout-minutes: 720" in build, "全量构建应保留 720 分钟余量"
assert "- name: 清理上次构建残留" in build, "build 必须先清理上次残留"
assert "rm -rf zwrt out dist" in build, "清理步骤应删除源码树与旧产物"
assert build.index("清理上次构建残留") < build.index("检出本仓库") < build.index("checkout-zwrt.sh zwrt"), "清理必须发生在检出源码之前"
assert "tools/compile" not in build and "toolchain/compile" not in build, "不应再单独编译工具链，应交给 make world"
assert "gcc_final_installed" not in build and "tools_compile" not in build, "不应再注入缓存 stamp"
assert "uses: actions/download-artifact" not in build, "全量构建 job 不应下载任何缓存产物"
assert "actions/checkout@v7" in build
assert build.count("- name: 配置宿主 LLVM 作为 BPF 工具链") == 1
assert "bash repo/scripts/setup-host-llvm.sh zwrt" in build
assert "steps.resolve" not in build, "不应再重复解析提交"
assert "steps.builddate" not in build, "不应再重复计算日期"
assert "resolve-commit.sh" not in build, "不应再调用 resolve-commit.sh"
assert "python3 repo/scripts/gen-config.py zwrt" in build, "build 应生成固定全量配置"
assert "BUILD_DATE: ${{ needs.prepare.outputs.date }}" in build, "构建日期应取自 prepare"
assert "needs.prepare.outputs.sha" in build, "应使用 prepare 解析的提交"
assert "needs.prepare.outputs.short" in build, "应使用 prepare 解析的短哈希"
for removed in ("BUILD_ALL_PACKAGES", "BUILD_ALL_KMODS", "inputs.build_packages", "inputs.build_all_kmods", "inputs.devices"):
    assert removed not in text, f"工作流不应再保留 {removed}"

for sym in ("ZWRT_SHA: ${{ needs.prepare.outputs.sha }}",
            "ZWRT_SHA_SHORT: ${{ needs.prepare.outputs.short }}",
            "ZWRT_REF_RESOLVED: ${{ github.event.inputs.ref || 'next' }}"):
    assert sym in build, f"build 作业级 env 缺少 {sym}"

validate = (repo / "scripts/validate-config.sh").read_text(encoding="utf-8")
assert "CONFIG_USE_LLVM_BUILD=y" in validate, "validate-config 应拦截 llvm-bpf 源码编译"
assert "CONFIG_USE_LLVM_PREBUILT=y" in validate, "validate-config 应检查预编译 BPF 工具链"
deps = (repo / "scripts/install-deps.sh").read_text(encoding="utf-8")
tokens = [tok for line in deps.splitlines() if line.startswith("  ") and not line.lstrip().startswith("#") for tok in line.replace("\\", " ").split()]
assert "clang" in tokens, "install-deps 应安装 clang"
assert "llvm" in tokens, "install-deps 应安装 llvm"
print("ok - 工作流已登记宿主 LLVM，无 SDK 独立作业与缓存；每个 target 由单次从零全量构建产出全部产物")
PY

echo "全部宿主机 LLVM 与 CI 编排回归测试通过。"

#!/usr/bin/env bash
# 宿主机 LLVM 登记与 CI 编排回归：不安装 LLVM、不编译，只构造假的 LLVM 工具目录，
# 验证 setup-host-llvm.sh 的路径登记、版本校验、幂等与错误分支；同时检查工作流已把
# llvm-bpf 源码编译替换为预编译登记、拆分 SDK 编译步骤、去掉重复的提交/日期步骤。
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
text = (repo / ".github/workflows/zwrt-autobuild.yml").read_text(encoding="utf-8")

def job_block(name):
    m = re.search(rf"^  {re.escape(name)}:\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)", text, re.M | re.S)
    assert m, f"未找到 job {name}"
    return m.group(1)

prepare = job_block("prepare")
sdk = job_block("build-sdk")
build = job_block("build")

assert "resolve-commit.sh" in prepare, "prepare 仍应解析提交"
assert "id: date" in prepare and "steps.date.outputs.date" in prepare

assert "timeout-minutes: 180" in sdk, "build-sdk 应保留 180 分钟余量"
assert "- name: 编译宿主机工具" in sdk and "tools/compile" in sdk
assert "- name: 编译交叉工具链" in sdk and "toolchain/compile" in sdk
assert "tools/compile toolchain/compile" not in text, "编译不应再合在一条 make 命令里"

for name, block in (("build-sdk", sdk), ("build", build)):
    assert block.count("- name: 配置宿主 LLVM 作为 BPF 工具链") == 1, f"{name}: 缺少宿主 LLVM 登记步骤"
    assert "bash repo/scripts/setup-host-llvm.sh zwrt" in block, name
    assert "steps.resolve" not in block, f"{name}: 不应再重复解析提交"
    assert "steps.builddate" not in block, f"{name}: 不应再重复计算日期"
    assert "resolve-commit.sh" not in block, f"{name}: 不应再调用 resolve-commit.sh"
    assert "BUILD_DATE: ${{ needs.prepare.outputs.date }}" in block, f"{name}: 构建日期应取自 prepare"
    assert "needs.prepare.outputs.sha" in block, f"{name}: 应使用 prepare 解析的提交"
    assert "needs.prepare.outputs.short" in block, f"{name}: 应使用 prepare 解析的短哈希"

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
print("ok - 工作流已登记宿主 LLVM、拆分 SDK 编译步骤并移除重复的解析/日期步骤")
PY

echo "全部宿主机 LLVM 与 CI 编排回归测试通过。"

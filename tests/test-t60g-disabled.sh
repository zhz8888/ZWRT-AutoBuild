#!/usr/bin/env bash
# T60G 暂时停建回归：用合成的最小上游 image 目录调用 gen-config.py，
# 不访问网络、不执行真实编译。验证停建贯穿矩阵、配置、包列表与手动输入。
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-t60g-disabled-test.XXXXXX")"
cleanup() { [ "${KEEP_WORK:-0}" = 1 ] && { echo "保留测试目录: $WORK" >&2; return 0; }; rm -rf "$WORK"; }
trap cleanup EXIT
ROOT="$WORK/zwrt"
PAUSED="ruijie_t60g"
OTHERS=("zte_f4610u" "zte_f7610m0" "zte_f7610u")
GEN="$REPO_DIR/scripts/gen-config.py"

mkdir -p "$ROOT/target/linux/zte/image/boards/community" "$ROOT/target/linux/zx279131/image/boards"
cat > "$ROOT/target/linux/zte/image/boards/community/test.mk" <<'EOF'
TARGET_DEVICES += zte_g7606v6
EOF
cat > "$ROOT/target/linux/zx279131/image/boards/$PAUSED.mk" <<EOF
TARGET_DEVICES += $PAUSED
EOF
cat > "$ROOT/target/linux/zx279131/image/boards/others.mk" <<EOF
TARGET_DEVICES += zte_f4610u
TARGET_DEVICES += zte_f7610m0
TARGET_DEVICES += zte_f7610u
EOF

run_gen() {
  local target="$1" devices="$2" name="$3"
  GITHUB_ENV="$WORK/github-env-$name" ZWRT_TARGET="$target" DEVICES_INPUT="$devices" \
  EXTRA_PACKAGES="" BUILD_ALL_PACKAGES=0 BUILD_ALL_KMODS=0 \
  ZWRT_SHA_SHORT=abcdef012345 BUILD_DATE=20261223 \
    python3 "$GEN" "$ROOT" > "$WORK/$name.log" 2> "$WORK/$name.err"
  cp "$ROOT/.config" "$WORK/$name.config"
}

echo "== 1. 全量配置：T60G 从 zx279131/generic 中排除，其余 3 款仍构建 =="
run_gen "zx279131/generic" "" "generic-full"
run_gen "zte/zx279133" "" "zte-full"

echo "== 2. 全量矩阵：两个 target 都还有可构建机型，因此仍各自排队 =="
DEVICES_INPUT="" python3 "$GEN" --matrix "$ROOT" > "$WORK/matrix.json"

echo "== 3. 仅有 T60G 的 zx target 不再进入构建矩阵 =="
ROOT2="$WORK/zwrt-only-paused-zx"
mkdir -p "$ROOT2/target/linux/zte/image" "$ROOT2/target/linux/zx279131/image/boards"
printf "TARGET_DEVICES += zte_g7606v6\n" > "$ROOT2/target/linux/zte/image/test.mk"
cat > "$ROOT2/target/linux/zx279131/image/boards/$PAUSED.mk" <<EOF
TARGET_DEVICES += $PAUSED
EOF
DEVICES_INPUT="" python3 "$GEN" --matrix "$ROOT2" > "$WORK/matrix-only-paused.json"

echo "== 4. 手动点名 T60G：矩阵与配置生成都明确报“暂时停建” =="
if DEVICES_INPUT="$PAUSED" python3 "$GEN" --matrix "$ROOT" > "$WORK/matrix-paused.out" 2> "$WORK/matrix-paused.err"; then
  echo "FAIL: 手动点名停建机型时 --matrix 不应成功" >&2; exit 1
fi
if GITHUB_ENV="$WORK/github-env-paused" ZWRT_TARGET="zx279131/generic" DEVICES_INPUT="$PAUSED" \
  EXTRA_PACKAGES="" BUILD_ALL_PACKAGES=0 BUILD_ALL_KMODS=0 ZWRT_SHA_SHORT=abcdef012345 BUILD_DATE=20261223 \
  python3 "$GEN" "$ROOT" > "$WORK/gen-paused.out" 2> "$WORK/gen-paused.err"; then
  echo "FAIL: 手动点名停建机型时配置生成不应成功" >&2; exit 1
fi
grep -q "已暂时停建" "$WORK/matrix-paused.err" || { cat "$WORK/matrix-paused.err" >&2; echo "FAIL: 矩阵错误未说明停建" >&2; exit 1; }
grep -q "已暂时停建" "$WORK/gen-paused.err" || { cat "$WORK/gen-paused.err" >&2; echo "FAIL: 配置错误未说明停建" >&2; exit 1; }

python3 - "$WORK" "$PAUSED" "${OTHERS[@]}" <<'PY'
import json
import sys
from pathlib import Path

work = Path(sys.argv[1])
paused = sys.argv[2]
others = sys.argv[3:]

# 全量矩阵仍应包含两个 target（每个 target 都还有可构建机型）。
entries = json.loads((work / "matrix.json").read_text())["include"]
assert [e["target"] for e in entries] == ["zte/zx279133", "zx279131/generic"], entries
# 只有停建机型的 target 必须被跳过。
entries2 = json.loads((work / "matrix-only-paused.json").read_text())["include"]
assert [e["target"] for e in entries2] == ["zte/zx279133"], entries2

generic = (work / "generic-full.config").read_text().splitlines()
symbol = "CONFIG_TARGET_DEVICE_zx279131_generic_DEVICE_" + paused
assert f"# {symbol} is not set" in generic, "停建机型缺少显式的 Kconfig not set"
assert not any(l.startswith(symbol + "=") for l in generic), "停建机型不能被启用"
assert not any(l.startswith("CONFIG_TARGET_ALL_PROFILES=") for l in generic), "停建 target 不能依赖 ALL_PROFILES 默认启用"
assert not any(l.startswith("CONFIG_TARGET_DEVICE_PACKAGES_") and f"_DEVICE_{paused}=" in l for l in generic), "停建机型不应生成附加包列表"
assert not any("DEVICE_" + paused in l and not l.startswith("#") for l in generic), "停建机型不应有任何启用的 DEVICE 符号"
for dev in others:
    assert f"CONFIG_TARGET_DEVICE_zx279131_generic_DEVICE_{dev}=y" in generic, f"同 target 的正常机型 {dev} 丢失"
log = (work / "generic-full.log").read_text()
assert f"暂时停建机型 {paused}:" in log, log
assert "已选择 3 / 3 个机型" in log, log
env = (work / "github-env-generic-full").read_text().splitlines()
assert "ZWRT_DEVICES=" + " ".join(others) in env, env
assert "ZWRT_DEVICES_ALL=" + " ".join(others) in env, env
assert not any(paused in l for l in env), "停建机型不能进入 GITHUB_ENV 输出"

# 其他 target 的原有全量配置语义保持不变。
zte = (work / "zte-full.config").read_text().splitlines()
assert "CONFIG_TARGET_ALL_PROFILES=y" in zte
assert "CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_zte_g7606v6=y" in zte
assert not any(paused in l for l in zte)

for err_name in ("matrix-paused.err", "gen-paused.err"):
    err = (work / err_name).read_text()
    assert "已暂时停建" in err and paused in err and "kernel0" in err, err

print("ok - T60G 不进入矩阵/配置/包列表，同 target 其他机型及其他 target 保持构建；手动点名会明确报暂时停建")
PY

echo "全部 T60G 暂时停建回归测试通过。"

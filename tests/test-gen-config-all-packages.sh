#!/usr/bin/env bash
# 全量构建配置回归：用最小 target/linux 夹具调用 gen-config.py，验证两个 target
# 始终启用全部用户态包、内核模块与构建工具打包，且不受旧 BUILD_ALL_* 开关影响。
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-all-packages-test.XXXXXX")"
cleanup() { [ "${KEEP_WORK:-0}" = 1 ] && { echo "保留测试目录: $WORK" >&2; return 0; }; rm -rf "$WORK"; }
trap cleanup EXIT
ROOT="$WORK/zwrt"
GEN="$REPO_DIR/scripts/gen-config.py"

mkdir -p "$ROOT/target/linux/zte/image/boards" "$ROOT/target/linux/zx279131/image/boards"
cat > "$ROOT/target/linux/zte/image/boards/test.mk" <<'EOF'
TARGET_DEVICES += zte_g7606v6
EOF
cat > "$ROOT/target/linux/zx279131/image/boards/test.mk" <<'EOF'
TARGET_DEVICES += zte_f4610u
EOF

run_gen() {
  local target="$1" name="$2"
  # 旧 BUILD_ALL_* 开关设为 0 时，仍必须生成全量配置。
  GITHUB_ENV="$WORK/github-env-$name" ZWRT_TARGET="$target" DEVICES_INPUT="" \
  EXTRA_PACKAGES="luci-app-prism luci-app-fwupdate luci-theme-aurora luci-app-aurora-config luci-app-lucky lucky" \
  BUILD_ALL_PACKAGES=0 BUILD_ALL_KMODS=0 \
  ZWRT_SHA_SHORT=abcdef012345 BUILD_DATE=20261223 \
    python3 "$GEN" "$ROOT" > "$WORK/$name.log" 2> "$WORK/$name.err"
  cp "$ROOT/.config" "$WORK/$name.config"
}

echo "== 生成两个 target 的全量配置 =="
run_gen "zte/zx279133" "zte-all"
run_gen "zx279131/generic" "generic-all"

python3 - "$WORK" "$REPO_DIR" <<'PY'
import sys
from pathlib import Path

work = Path(sys.argv[1])
repo = Path(sys.argv[2])

def read(name):
    return (work / f"{name}.config").read_text().splitlines()

required = [
    "CONFIG_ALL=y",
    "CONFIG_ALL_NONSHARED=y",
    "CONFIG_ALL_KMODS=y",
    "CONFIG_SDK=y",
    "CONFIG_IB=y",
    "CONFIG_MAKE_TOOLCHAIN=y",
]
conflict_disables = [
    "# CONFIG_PACKAGE_miniupnpd-iptables is not set",
    "# CONFIG_PACKAGE_libwebsockets-openssl is not set",
    "# CONFIG_MOSQUITTO_LWS is not set",
]
conflict_symbols = [
    "CONFIG_PACKAGE_miniupnpd-iptables",
    "CONFIG_PACKAGE_libwebsockets-openssl",
    "CONFIG_MOSQUITTO_LWS",
]

for name in ("zte-all", "generic-all"):
    lines = read(name)
    for item in required:
        assert lines.count(item) == 1, f"{name}: {item!r} 应恰好出现一次"
    for item in conflict_disables:
        assert lines.count(item) == 1, f"{name}: 缺少或重复 {item!r}"
    for sym in conflict_symbols:
        active = [l for l in lines if l.startswith(sym + "=")]
        assert not active, f"{name}: {sym} 仍有启用赋值 {active}"
    for sym in ("miniupnpd-nftables", "ttyd", "luci-app-upnp", "luci-app-ttyd", "firewall4"):
        assert f"CONFIG_PACKAGE_{sym}=y" in lines, f"{name}: 缺少 CONFIG_PACKAGE_{sym}=y"
    assert "# CONFIG_PACKAGE_firewall is not set" in lines, f"{name}: firewall 未显式关闭"
    assert "# CONFIG_PACKAGE_luci-theme-design is not set" in lines, f"{name}: design 主题未显式关闭"
    for pkg in ("luci-app-zte-iptv", "luci-i18n-zte-iptv-zh-cn", "zte-iptv-msd", "zte-iptv-omcproxy"):
        assert f"CONFIG_PACKAGE_{pkg}=m" in lines, f"{name}: IPTV 包 {pkg} 应仍为 m"
    log = (work / f"{name}.log").read_text()
    assert "内核模块: 全量（CONFIG_ALL_KMODS=y）" in log, f"{name}: 日志未标明全量内核模块"
    assert "用户态软件包: 全量（CONFIG_ALL=y, CONFIG_ALL_NONSHARED=y）" in log, f"{name}: 日志未标明全量用户态"
    assert "构建工具: SDK、ImageBuilder、独立工具链（CONFIG_SDK / CONFIG_IB / CONFIG_MAKE_TOOLCHAIN =y）" in log, \
        f"{name}: 日志未标明 SDK/ImageBuilder/工具链打包"

gen_config = (repo / "scripts/gen-config.py").read_text(encoding="utf-8")
assert "BUILD_ALL_PACKAGES" not in gen_config, "配置生成不再读取 BUILD_ALL_PACKAGES 开关"
assert "BUILD_ALL_KMODS" not in gen_config, "配置生成不再读取 BUILD_ALL_KMODS 开关"
validate = (repo / "scripts/validate-config.sh").read_text(encoding="utf-8")
assert "for opt in ALL ALL_NONSHARED ALL_KMODS SDK IB MAKE_TOOLCHAIN" in validate, \
    "validate-config 应在 defconfig 后校验全部全量开关"
print("ok - 两个 target 始终生成全量配置，互斥变体关闭，SDK/ImageBuilder/工具链打包齐备")
PY

echo "全部全量构建配置回归测试通过。"

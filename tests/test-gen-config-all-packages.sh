#!/usr/bin/env bash
# 全量用户态包冲突回归：只构造最小 target/linux 目录调用 gen-config.py，
# 不访问网络、不执行编译。验证 BUILD_ALL_PACKAGES=1 时 CONFIG_ALL 拉入的
# 互斥变体被显式关闭，同时镜像需要的 nftables/ttyd 选项不变，默认模式不受影响。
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
  local target="$1" all_packages="$2" all_kmods="$3" name="$4"
  GITHUB_ENV="$WORK/github-env-$name" ZWRT_TARGET="$target" DEVICES_INPUT="" \
  EXTRA_PACKAGES="luci-app-prism luci-app-fwupdate luci-theme-aurora luci-app-aurora-config luci-app-lucky lucky" \
  BUILD_ALL_PACKAGES="$all_packages" BUILD_ALL_KMODS="$all_kmods" \
  ZWRT_SHA_SHORT=abcdef012345 BUILD_DATE=20261223 \
    python3 "$GEN" "$ROOT" > "$WORK/$name.log" 2> "$WORK/$name.err"
  cp "$ROOT/.config" "$WORK/$name.config"
}

echo "== 生成全量模式与默认模式配置 =="
run_gen "zte/zx279133" 1 1 "zte-all"
run_gen "zx279131/generic" 1 0 "generic-all"
run_gen "zte/zx279133" 0 0 "zte-default"

python3 - "$WORK" <<'PY'
import sys
from pathlib import Path

work = Path(sys.argv[1])

def read(name):
    return (work / f"{name}.config").read_text().splitlines()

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

for name, expect_kmods in (("zte-all", True), ("generic-all", False)):
    lines = read(name)
    assert "CONFIG_ALL=y" in lines, f"{name}: 缺少 CONFIG_ALL=y"
    assert "CONFIG_ALL_NONSHARED=y" in lines, f"{name}: 缺少 CONFIG_ALL_NONSHARED=y"
    assert ("CONFIG_ALL_KMODS=y" in lines) == expect_kmods, f"{name}: CONFIG_ALL_KMODS 不符合预期"
    for item in conflict_disables:
        assert lines.count(item) == 1, f"{name}: 缺少或重复 {item!r}"
    for sym in conflict_symbols:
        active = [l for l in lines if l.startswith(sym + "=")]
        assert not active, f"{name}: {sym} 仍有启用赋值 {active}"
    # 全量模式不能把镜像所需的 nftables/ttyd 选项改掉，也不能覆盖全局 =y 列表。
    for sym in ("miniupnpd-nftables", "ttyd", "luci-app-upnp", "luci-app-ttyd", "firewall4"):
        assert f"CONFIG_PACKAGE_{sym}=y" in lines, f"{name}: 缺少 CONFIG_PACKAGE_{sym}=y"
    assert "# CONFIG_PACKAGE_firewall is not set" in lines, f"{name}: firewall 未显式关闭"
    assert "# CONFIG_PACKAGE_luci-theme-design is not set" in lines, f"{name}: design 主题未显式关闭"
    for pkg in ("luci-app-zte-iptv", "luci-i18n-zte-iptv-zh-cn", "zte-iptv-msd", "zte-iptv-omcproxy"):
        assert f"CONFIG_PACKAGE_{pkg}=m" in lines, f"{name}: IPTV 包 {pkg} 应仍为 m"
    log = (work / f"{name}.log").read_text()
    assert "用户态软件包: 全量（CONFIG_ALL=y）" in log, f"{name}: 日志未标明全量用户态"

default_lines = read("zte-default")
assert "CONFIG_ALL=y" not in default_lines, "默认模式不应开启 CONFIG_ALL"
assert not any(l.startswith("CONFIG_ALL") and l.endswith("=y") for l in default_lines), "默认模式不应带 CONFIG_ALL*"
for sym in conflict_symbols:
    assert not any(l.startswith(sym + "=") or l == f"# {sym} is not set" for l in default_lines), \
        f"默认模式不应出现冲突变体规则 {sym}"
print("ok - 全量模式显式关闭 miniupnpd-iptables / libwebsockets-openssl / MOSQUITTO_LWS，默认模式不变")
PY

echo "全部全量用户态包冲突回归测试通过。"

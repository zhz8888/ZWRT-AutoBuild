#!/usr/bin/env bash
# IPTV 套件隔离回归：用最小 target/linux 夹具检查 gen-config.py 生成的 .config，
# 验证 IPTV 四包只编译为 m、纯路由器不携带，且旧 EXTRA_PACKAGES 调用不会使其全局启用。
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-iptv-test.XXXXXX")"
cleanup() { [ "${KEEP_WORK:-0}" = 1 ] && { echo "保留测试目录: $WORK" >&2; return 0; }; rm -rf "$WORK"; }
trap cleanup EXIT
ROOT="$WORK/zwrt"
mkdir -p "$ROOT/target/linux/zte/image/boards/community" "$ROOT/target/linux/zx279131/image/boards"
cat > "$ROOT/target/linux/zte/image/boards/community/test-devices.mk" <<'EOF'
TARGET_DEVICES += zte_zxslc-sr1010
TARGET_DEVICES += zte_zxslc-sr1010-max
TARGET_DEVICES += zte_zxslc-sr7420
TARGET_DEVICES += star_sg350h
TARGET_DEVICES += zte_g7606v6
TARGET_DEVICES += cmdc_hx5-fm1pro
EOF
cat > "$ROOT/target/linux/zx279131/image/test-device.mk" <<'EOF'
TARGET_DEVICES += ruijie_t60g
TARGET_DEVICES += zte_f4610u
EOF

EXTRAS="luci-app-prism luci-app-fwupdate luci-theme-aurora luci-app-aurora-config luci-app-lucky lucky"

run_gen() {
  local target="$1" devices="$2" extras="$3" name="$4"
  GITHUB_ENV="$WORK/github-env-$name" ZWRT_TARGET="$target" \
  DEVICES_INPUT="$devices" EXTRA_PACKAGES="$extras" \
  ZWRT_SHA_SHORT=abcdef012345 BUILD_DATE=20261222 \
    python3 "$REPO_DIR/scripts/gen-config.py" "$ROOT" > "$WORK/$name.log"
  cp "$ROOT/.config" "$WORK/$name.config"
}

echo "== 生成 4 组配置：全矩阵、仅纯路由器、ZX279131 光猫、旧版含 IPTV 的 EXTRA_PACKAGES =="
run_gen "zte/zx279133" "" "$EXTRAS" "zte-full"
run_gen "zte/zx279133" "zte_zxslc-sr1010 zte_zxslc-sr1010-max zte_zxslc-sr7420" "$EXTRAS" "routers-only"
run_gen "zx279131/generic" "" "$EXTRAS" "generic-full"
run_gen "zte/zx279133" "" "luci-app-zte-iptv $EXTRAS" "legacy-extras"

python3 - "$WORK" "$REPO_DIR" <<'PY'
from pathlib import Path
import re
import sys

work = Path(sys.argv[1])
repo = Path(sys.argv[2])
iptv = ["luci-app-zte-iptv", "luci-i18n-zte-iptv-zh-cn", "zte-iptv-msd", "zte-iptv-omcproxy"]
lucidev = iptv[:2]
excluded = {"zte_zxslc-sr1010", "zte_zxslc-sr1010-max", "zte_zxslc-sr7420"}

def read(name):
    return (work / f"{name}.config").read_text().splitlines()

def assert_iptv_only_m(lines, name):
    for pkg in iptv:
        hits = [l for l in lines if l.startswith(f"CONFIG_PACKAGE_{pkg}=")]
        assert hits == [f"CONFIG_PACKAGE_{pkg}=m"], f"{name}: {pkg} 应为唯一的 =m，实际 {hits}"

def per_device(lines):
    found = {}
    for l in lines:
        m = re.match(r"^CONFIG_TARGET_DEVICE_PACKAGES_[^=]+_DEVICE_([^=]+)=\"(.*)\"$", l)
        if m:
            found[m.group(1)] = m.group(2).split()
    return found

# 工作流全局 EXTRA_PACKAGES 不得包含 luci-app-zte-iptv。
wf = (repo / ".gitea/workflows/zwrt-autobuild.yml").read_text().splitlines()
extra_line = next(l for l in wf if l.startswith("  EXTRA_PACKAGES:"))
assert "luci-app-zte-iptv" not in extra_line, extra_line

c = read("zte-full")
assert_iptv_only_m(c, "zte-full")
for pkg in ["luci-app-prism", "luci-app-fwupdate", "luci-theme-aurora", "luci-app-aurora-config"]:
    assert f"CONFIG_PACKAGE_{pkg}=y" in c, f"zte-full: {pkg} 应保持 =y"
for pkg in ["luci-app-lucky", "lucky"]:
    assert f"CONFIG_PACKAGE_{pkg}=m" in c, f"zte-full: {pkg} 应保持 =m"
extras = per_device(c)
assert excluded <= set(extras), f"zt-full: 应已生成三款路由器按机型行 {extras.keys()}"
for dev in excluded:
    assert not (excluded and set(extras[dev]) & set(iptv)), f"{dev} 不应带 IPTV: {extras[dev]}"
for dev in ["star_sg350h", "zte_g7606v6", "cmdc_hx5-fm1pro"]:
    assert set(lucidev) <= set(extras[dev]), f"{dev} 缺少 IPTV 成对包: {extras.get(dev)}"
    assert "lucky" in extras[dev], f"{dev} 仍应带 lucky"

c = read("routers-only")
assert_iptv_only_m(c, "routers-only")
extras = per_device(c)
assert set(extras) == excluded, extras.keys()
for dev in excluded:
    assert not set(extras[dev]) & set(iptv), f"{dev} 不应带 IPTV: {extras[dev]}"

c = read("generic-full")
assert_iptv_only_m(c, "generic-full")
assert not any("DEVICE_ruijie_t60g" in l and not l.startswith("#") for l in c), "停建的 ruijie_t60g 不应有任何启用的 DEVICE 符号"
assert not any(l.startswith("CONFIG_TARGET_ALL_PROFILES=") for l in c), "有停建机型的 target 不应全局启用 ALL_PROFILES"
extras = per_device(c)
assert set(extras) == {"zte_f4610u"}, extras.keys()
assert set(lucidev) <= set(extras["zte_f4610u"]), extras.get("zte_f4610u")
assert "lucky" in extras["zte_f4610u"]

c = read("legacy-extras")
assert_iptv_only_m(c, "legacy-extras")
extras = per_device(c)
for dev in excluded:
    assert not set(extras[dev]) & set(iptv), f"legacy {dev} 不应带 IPTV: {extras[dev]}"

print("ok - IPTV 四包始终为 m，纯路由器按机型列表不含 IPTV，光口机型成对安装，旧 EXTRA 调用也不会回退为 y")
PY

echo "全部 IPTV 隔离回归测试通过。"

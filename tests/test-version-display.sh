#!/usr/bin/env bash
# 版本显示去重回归：生成的配置必须保留版本号进入文件名，并关闭上游 VERSION_CODE
# 文件名列；上游显示模板补丁应用后系统主显示、镜像名前缀只保留一段短哈希，
# 同时 DISTRIB_REVISION、BUILD_ID 等内部兼容字段仍保留上游修订号。
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-version-display-test.XXXXXX")"
cleanup() { [ "${KEEP_WORK:-0}" = 1 ] && { echo "保留测试目录: $WORK" >&2; return 0; }; rm -rf "$WORK"; }
trap cleanup EXIT

ROOT="$WORK/zwrt"
mkdir -p "$ROOT/target/linux/zte/image/boards"
cat > "$ROOT/target/linux/zte/image/boards/test.mk" <<'EOF'
TARGET_DEVICES += zte_f7005tv3
EOF

GITHUB_ENV="$WORK/github-env" ZWRT_TARGET="zte/zx279133" DEVICES_INPUT="" \
EXTRA_PACKAGES="" ZWRT_SHA_SHORT=235d0a4deadbeef BUILD_DATE=20261227 \
  python3 "$REPO_DIR/scripts/gen-config.py" "$ROOT" > "$WORK/gen-config.log" 2> "$WORK/gen-config.err"

echo "== 生成配置中的版本文件名开关 =="
python3 - "$ROOT/.config" "$REPO_DIR/scripts/validate-config.sh" <<'PY'
from pathlib import Path
import sys

config = Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()
for item in (
    "CONFIG_IMAGEOPT=y",
    "CONFIG_VERSIONOPT=y",
    'CONFIG_VERSION_DIST="ZWRT"',
    'CONFIG_VERSION_NUMBER="v4.0 20261227 235d0a4"',
    "CONFIG_VERSION_FILENAMES=y",
    "# CONFIG_VERSION_CODE_FILENAMES is not set",
):
    assert config.count(item) == 1, f"配置应恰好包含一次 {item!r}"
assert not any(line.startswith("CONFIG_VERSION_CODE_FILENAMES=") for line in config), \
    "VERSION_CODE_FILENAMES 不得被启用"
assert not any(line == "CONFIG_VERSION_CODE_FILENAMES=y" for line in config), \
    "上游版本代码不得作为第二段进入文件名"

validate = Path(sys.argv[2]).read_text(encoding="utf-8")
assert "grep -q '^CONFIG_VERSION_FILENAMES=y$' .config" in validate, \
    "validate-config 应校验版本号仍参与文件名"
assert "grep -qx '# CONFIG_VERSION_CODE_FILENAMES is not set' .config" in validate, \
    "validate-config 应校验 VERSION_CODE_FILENAMES 被显式关闭"
print("ok - gen-config 固定 VERSION_FILENAMES=y、VERSION_CODE_FILENAMES 关闭，校验脚本覆盖两者")
PY

echo "== 上游版本显示模板补丁 =="
PATCH="$REPO_DIR/scripts/patches/fix-version-display-duplicate-hash.patch"
PATCH_ROOT="$WORK/upstream"
mkdir -p "$PATCH_ROOT/package/base-files/files/etc" "$PATCH_ROOT/package/base-files/files/usr/lib"
cat > "$PATCH_ROOT/package/base-files/files/etc/banner" <<'EOF'
 ________      _______ _____
|___  /\ \    / /  __ \__   __|
   / /  \ \  / /| |__) | | |
  / /    \ \/ / |  _  /  | |
 / /__    \  /  | | \ \  | |
/_____|    \/   |_|  \_\ |_|
 -----------------------------------------------------
 %D %V, %C
 -----------------------------------------------------
EOF
cat > "$PATCH_ROOT/package/base-files/files/etc/openwrt_version" <<'EOF'
%C
EOF
cat > "$PATCH_ROOT/package/base-files/files/etc/openwrt_release" <<'EOF'
DISTRIB_ID='%D'
DISTRIB_RELEASE='%V'
DISTRIB_REVISION='%R'
DISTRIB_TARGET='%S'
DISTRIB_ARCH='%A'
DISTRIB_DESCRIPTION='%D %V %C'
DISTRIB_TAINTS='%t'
EOF
cat > "$PATCH_ROOT/package/base-files/files/usr/lib/os-release" <<'EOF'
NAME="%D"
VERSION="%V"
ID="%d"
ID_LIKE="lede openwrt"
PRETTY_NAME="%D %V"
VERSION_ID="%v"
HOME_URL="%u"
BUG_URL="%b"
SUPPORT_URL="%s"
FIRMWARE_URL="%f"
BUILD_ID="%R"
OPENWRT_BOARD="%S"
OPENWRT_ARCH="%A"
OPENWRT_TAINTS="%t"
OPENWRT_DEVICE_MANUFACTURER="%M"
OPENWRT_DEVICE_MANUFACTURER_URL="%m"
OPENWRT_DEVICE_PRODUCT="%P"
OPENWRT_DEVICE_REVISION="%h"
OPENWRT_RELEASE="%D %V %C"
OPENWRT_BUILD_DATE="%B"
EOF

git -C "$PATCH_ROOT" init -q
git -C "$PATCH_ROOT" apply --check "$PATCH"
git -C "$PATCH_ROOT" apply "$PATCH"
git -C "$PATCH_ROOT" apply --reverse --check "$PATCH"

python3 - "$PATCH_ROOT" "$PATCH" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
patch_text = Path(sys.argv[2]).read_text(encoding="utf-8")
values = {
    "%D": "ZWRT",
    "%V": "v4.0 20261227 235d0a4",
    "%v": "v4.0_20261227_235d0a4",
    "%C": "r0-235d0a4",
    "%R": "r0-235d0a4",
}

def render(rel):
    text = (root / rel).read_text(encoding="utf-8")
    for old, new in values.items():
        text = text.replace(old, new)
    return text

release = {}
for line in render("package/base-files/files/etc/openwrt_release").splitlines():
    m = re.fullmatch(r"([A-Z_]+)='([^']*)'", line)
    assert m, f"openwrt_release 行格式异常: {line!r}"
    release[m.group(1)] = m.group(2)
assert release["DISTRIB_RELEASE"] == "v4.0 20261227 235d0a4"
assert release["DISTRIB_REVISION"] == "r0-235d0a4", "内部 DISTRIB_REVISION 应保持上游修订号"
assert release["DISTRIB_DESCRIPTION"] == "ZWRT v4.0 20261227 235d0a4", release["DISTRIB_DESCRIPTION"]
assert release["DISTRIB_DESCRIPTION"].count("235d0a4") == 1 and "r0-" not in release["DISTRIB_DESCRIPTION"]

banner = render("package/base-files/files/etc/banner")
version_lines = [line.strip() for line in banner.splitlines() if "ZWRT" in line]
assert version_lines == ["ZWRT v4.0 20261227 235d0a4"], version_lines
assert banner.count("235d0a4") == 1 and "r0-" not in banner and ", r0" not in banner
assert "-----------------------------------------------------" in banner

osrel = {}
for line in render("package/base-files/files/usr/lib/os-release").splitlines():
    m = re.fullmatch(r'([A-Z_]+)="(.*)"', line)
    assert m, f"os-release 行格式异常: {line!r}"
    osrel[m.group(1)] = m.group(2)
assert osrel["VERSION"] == "v4.0 20261227 235d0a4"
assert osrel["VERSION_ID"] == "v4.0_20261227_235d0a4"
assert osrel["PRETTY_NAME"] == "ZWRT v4.0 20261227 235d0a4"
assert osrel["OPENWRT_RELEASE"] == "ZWRT v4.0 20261227 235d0a4", osrel["OPENWRT_RELEASE"]
assert osrel["OPENWRT_RELEASE"].count("235d0a4") == 1 and "r0-" not in osrel["OPENWRT_RELEASE"]
assert osrel["BUILD_ID"] == "r0-235d0a4", "内部 BUILD_ID 应保持上游修订号"
assert render("package/base-files/files/etc/openwrt_version").strip() == "r0-235d0a4", \
    "/etc/openwrt_version 的内部 %C 修订号应保持不变"

# 关闭 VERSION_CODE_FILENAMES 后，上游 IMG_PREFIX 只由版本号的一段短哈希构成。
prefix = "zwrt-" + "v4.0 20261227 235d0a4".replace(" ", "-") + "-zte-zx279133-zte_f7005tv3"
assert prefix == "zwrt-v4.0-20261227-235d0a4-zte-zx279133-zte_f7005tv3"
assert prefix.count("235d0a4") == 1 and "r0-" not in prefix
assert prefix + "-squashfs-sysupgrade.bin" == \
    "zwrt-v4.0-20261227-235d0a4-zte-zx279133-zte_f7005tv3-squashfs-sysupgrade.bin"
for rel in (
    "package/base-files/files/etc/banner",
    "package/base-files/files/etc/openwrt_release",
    "package/base-files/files/usr/lib/os-release",
):
    assert f"diff --git a/{rel} b/{rel}" in patch_text, f"补丁缺少目标文件 {rel}"
print("ok - 系统主显示与镜像名前缀均只剩一段短哈希，DISTRIB_REVISION/BUILD_ID 等内部字段保留")
PY

echo "全部版本显示去重回归测试通过。"

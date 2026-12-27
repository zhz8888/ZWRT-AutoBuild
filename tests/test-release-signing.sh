#!/usr/bin/env bash
# 发布签名工具链回归测试：只用临时测试密钥，不接触生产固件私钥。
# 用法：bash tests/test-release-signing.sh   （需要 git、gcc、sha256sum、diff）
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-sign-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

USIGN="${USIGN:-$REPO_DIR/tools/usign/usign}"
if [ ! -x "$USIGN" ]; then
  USIGN="$WORK/usign"
  bash "$REPO_DIR/scripts/build-usign-host.sh" "$USIGN" >/dev/null
fi

"$USIGN" -G -p "$WORK/test.pub" -s "$WORK/test.key" -c "regression test key" 2>/dev/null
"$USIGN" -G -p "$WORK/rogue.pub" -s "$WORK/rogue.key" -c "wrong key" 2>/dev/null
chmod 600 "$WORK/test.key" "$WORK/rogue.key"

ASSETS="$WORK/release"
mkdir -p "$ASSETS"
printf 'firmware payload\n' > "$ASSETS/zwrt-v4.0-20261221-abcdef1-r0-abcdef1-zte-zx279133-test-squashfs-sysupgrade.bin"
printf '{"metadata_version":"1.1"}\n' > "$ASSETS/profiles.json"
printf 'CONFIG_TARGET_zte=y\n' > "$ASSETS/config.buildinfo"
printf 'sdk archive\n' > "$ASSETS/zwrt-sdk-zte-zx279133-gcc-test.tar.zst"
printf 'imagebuilder archive\n' > "$ASSETS/zwrt-imagebuilder-zte-zx279133-test.tar.zst"
printf 'toolchain archive\n' > "$ASSETS/zwrt-toolchain-zte-zx279133-gcc-test.tar.zst"
printf 'apk public key fixture\n' > "$ASSETS/public-key.pem"
bash "$REPO_DIR/scripts/compose-release.sh" "$ASSETS" CI_TEST "CI TEST" >/dev/null
grep -q '  \./profiles.json$' "$ASSETS/sha256sums.txt"
grep -q '  \./config.buildinfo$' "$ASSETS/sha256sums.txt"

expect_fail() {
  local name="$1"; shift
  if "$@" >"$WORK/last.log" 2>&1; then
    echo "FAIL: $name 应当失败但成功" >&2
    exit 1
  fi
  echo "ok - $name 被拒绝"
}

echo "== 签名 =="
# 私钥与公钥不配对时必须拒绝，且不产生签名。
expect_fail "错误私钥签名" env USIGN="$USIGN" FIRMWARE_SIGN_KEY="$(cat "$WORK/rogue.key")" \
  bash "$REPO_DIR/scripts/sign-release.sh" "$ASSETS" "$WORK/test.pub"
[ ! -e "$ASSETS/sha256sums.txt.sig" ]
expect_fail "缺少私钥" env -u FIRMWARE_SIGN_KEY USIGN="$USIGN" \
  bash "$REPO_DIR/scripts/sign-release.sh" "$ASSETS" "$WORK/test.pub"
[ ! -e "$ASSETS/sha256sums.txt.sig" ]
# 不用 grep -q：pipefail 下 grep 提前退出会让仍在输出的脚本收到 SIGPIPE。
env USIGN="$USIGN" FIRMWARE_SIGN_KEY="$(cat "$WORK/test.key")" \
  bash "$REPO_DIR/scripts/sign-release.sh" "$ASSETS" "$WORK/test.pub" | grep '已签名发布清单' >/dev/null
env USIGN="$USIGN" bash "$REPO_DIR/scripts/verify-release.sh" "$ASSETS" "$WORK/test.pub" >/dev/null
echo "ok - 有效签名通过验签"

echo "== 篡改与密钥错误 =="
expect_fail "错误公钥" env USIGN="$USIGN" bash "$REPO_DIR/scripts/verify-release.sh" "$ASSETS" "$WORK/rogue.pub"
cp -a "$ASSETS" "$WORK/tampered-file"
printf x >> "$WORK/tampered-file/zwrt-v4.0-20261221-abcdef1-r0-abcdef1-zte-zx279133-test-squashfs-sysupgrade.bin"
expect_fail "篡改镜像" env USIGN="$USIGN" bash "$REPO_DIR/scripts/verify-release.sh" "$WORK/tampered-file" "$WORK/test.pub"
cp -a "$ASSETS" "$WORK/tampered-manifest"
printf "\n" >> "$WORK/tampered-manifest/sha256sums.txt"
expect_fail "篡改清单" env USIGN="$USIGN" bash "$REPO_DIR/scripts/verify-release.sh" "$WORK/tampered-manifest" "$WORK/test.pub"
cp -a "$ASSETS" "$WORK/tampered-profiles"
printf "\n" >> "$WORK/tampered-profiles/profiles.json"
expect_fail "篡改 profiles.json" env USIGN="$USIGN" bash "$REPO_DIR/scripts/verify-release.sh" "$WORK/tampered-profiles" "$WORK/test.pub"
cp -a "$ASSETS" "$WORK/extra"
printf unsigned > "$WORK/extra/extra.bin"
expect_fail "夹带未签名附件" env USIGN="$USIGN" bash "$REPO_DIR/scripts/verify-release.sh" "$WORK/extra" "$WORK/test.pub"
cp -a "$ASSETS" "$WORK/removed-sig"
rm "$WORK/removed-sig/sha256sums.txt.sig"
expect_fail "缺少签名文件" env USIGN="$USIGN" bash "$REPO_DIR/scripts/verify-release.sh" "$WORK/removed-sig" "$WORK/test.pub"

echo "全部发布签名回归测试通过。"

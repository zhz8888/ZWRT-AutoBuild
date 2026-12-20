#!/usr/bin/env bash
# 验证 ZWRT Release 的分离式签名与全部发布文件。
#
# 用法：verify-release.sh <发布目录> [公钥文件]
#   USIGN 可指定已编译的 usign；未指定时依次尝试仓库 tools/、PATH，
#   都没有则在临时目录按锁定提交编译（需要 git 和 C 编译器）。
#
# 校验顺序很重要：先验 sha256sums.txt 的签名，再信任清单中的 SHA-256。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS="$(cd "${1:?用法: verify-release.sh <发布目录> [公钥文件]}" && pwd)"
PUBKEY="${2:-$REPO_DIR/keys/firmware-signing.pub}"
MANIFEST="$ASSETS/sha256sums.txt"
SIGNATURE="$MANIFEST.sig"

if [ ! -s "$MANIFEST" ] || [ ! -s "$SIGNATURE" ]; then
  echo "验证失败：缺少 sha256sums.txt 或其签名 sha256sums.txt.sig" >&2
  exit 1
fi
if [ ! -s "$PUBKEY" ]; then
  echo "验证失败：缺少固定公钥 $PUBKEY" >&2
  exit 1
fi

if [ -z "${USIGN:-}" ]; then
  for candidate in "$REPO_DIR/tools/usign/usign" "$(command -v usign 2>/dev/null || true)"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
      USIGN="$candidate"
      break
    fi
  done
fi
USIGN_TMP=""
if [ -z "${USIGN:-}" ]; then
  # 私有临时目录（mktemp 默认 0700）：不执行可被其他本地用户预置的固定 /tmp 路径。
  USIGN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-usign.XXXXXX")"
  USIGN="$USIGN_TMP/usign"
  bash "$SCRIPT_DIR/build-usign-host.sh" "$USIGN" >&2
fi
if [ ! -x "$USIGN" ]; then
  [ -n "$USIGN_TMP" ] && rm -rf "$USIGN_TMP"
  echo "验证失败：usign 不可执行：$USIGN" >&2
  exit 1
fi

LISTED="$(mktemp "${TMPDIR:-/tmp}/zwrt-listed.XXXXXX")"
ACTUAL="$(mktemp "${TMPDIR:-/tmp}/zwrt-actual.XXXXXX")"
cleanup() { rm -f "$LISTED" "$ACTUAL"; [ -z "$USIGN_TMP" ] || rm -rf "$USIGN_TMP"; }
trap cleanup EXIT

if ! "$USIGN" -q -V -m "$MANIFEST" -p "$PUBKEY" -x "$SIGNATURE"; then
  echo "验证失败：sha256sums.txt 的 Ed25519 签名无效或清单已被篡改" >&2
  exit 1
fi
echo "签名有效：$(basename "$PUBKEY") 指纹 $("$USIGN" -F -p "$PUBKEY")"

# 清单必须覆盖发布目录中除说明、清单与签名本身以外的所有文件，防止夹带未签名附件。
awk '{ p=$2; sub(/^\.\//, "", p); if (p != "") print p }' "$MANIFEST" | LC_ALL=C sort > "$LISTED"
( cd "$ASSETS" && find . -maxdepth 1 -type f ! -name README.md ! -name sha256sums.txt ! -name sha256sums.txt.sig -printf '%f\n' ) | LC_ALL=C sort > "$ACTUAL"
if ! diff -u "$LISTED" "$ACTUAL" >/dev/null; then
  echo "验证失败：发布目录存在未签名或缺失的清单条目：" >&2
  diff -u "$LISTED" "$ACTUAL" >&2 || true
  exit 1
fi

( cd "$ASSETS" && sha256sum -c sha256sums.txt )
echo "验证通过：签名、清单覆盖范围及全部文件 SHA-256 均正确。"

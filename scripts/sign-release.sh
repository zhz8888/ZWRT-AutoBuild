#!/usr/bin/env bash
# 用 Ed25519 私钥为发布校验清单 sha256sums.txt 生成 usign 兼容的分离式签名。
#
# 用法：sign-release.sh <发布目录> [公钥文件]
# 环境变量：
#   FIRMWARE_SIGN_KEY  必填，usign 私钥全文；CI 中来自仓库 Secret。
#   USIGN              usign 可执行文件路径；默认在仓库 tools/ 或 PATH 中查找。
#
# 签名文件为 <发布目录>/sha256sums.txt.sig，与密钥分别管理。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS="$(cd "${1:?用法: sign-release.sh <发布目录> [公钥文件]}" && pwd)"
PUBKEY="${2:-$REPO_DIR/keys/firmware-signing.pub}"
MANIFEST="$ASSETS/sha256sums.txt"
SIGNATURE="$MANIFEST.sig"

if [ -z "${FIRMWARE_SIGN_KEY:-}" ]; then
  echo "::error::未配置 FIRMWARE_SIGN_KEY，拒绝发布未签名的固件清单" >&2
  exit 1
fi
if [ ! -s "$MANIFEST" ]; then
  echo "::error::缺少非空校验清单 $MANIFEST" >&2
  exit 1
fi
if [ ! -s "$PUBKEY" ]; then
  echo "::error::缺少固件验签公钥 $PUBKEY" >&2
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
if [ -z "${USIGN:-}" ] || [ ! -x "$USIGN" ]; then
  echo "::error::找不到 usign；请先运行 scripts/build-usign-host.sh 并设置 USIGN" >&2
  exit 1
fi

KEY_FILE="$(mktemp "${TMPDIR:-/tmp}/zwrt-firmware-key.XXXXXX")"
cleanup() { rm -f "$KEY_FILE"; }
trap cleanup EXIT
( umask 077; printf '%s' "$FIRMWARE_SIGN_KEY" > "$KEY_FILE" )

# 先确认私钥与仓库固定公钥配对，避免用错密钥签出无人能验证的发布。
KEY_FP="$("$USIGN" -F -s "$KEY_FILE" 2>/dev/null || true)"
PUB_FP="$("$USIGN" -F -p "$PUBKEY" 2>/dev/null || true)"
if [ -z "$KEY_FP" ] || [ "$KEY_FP" != "$PUB_FP" ]; then
  echo "::error::FIRMWARE_SIGN_KEY 与 $PUBKEY 不配对（或不是有效 usign 私钥）" >&2
  exit 1
fi

rm -f "$SIGNATURE"
"$USIGN" -S -m "$MANIFEST" -s "$KEY_FILE" -x "$SIGNATURE" -c "ZWRT firmware release manifest" 2>/dev/null
chmod 0644 "$SIGNATURE"

# 立即用发布公钥复验；失败时移除半成品签名并阻止发布。
if ! "$USIGN" -q -V -m "$MANIFEST" -p "$PUBKEY" -x "$SIGNATURE"; then
  rm -f "$SIGNATURE"
  echo "::error::固件清单签名生成后自检失败" >&2
  exit 1
fi
echo "已签名发布清单：$(basename "$MANIFEST") -> $(basename "$SIGNATURE")"
echo "固件验签公钥指纹：$PUB_FP"

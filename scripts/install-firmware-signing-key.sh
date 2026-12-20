#!/usr/bin/env bash
# 把仓库固定的固件发布验签公钥铺进 ZWRT 源码树的 fwupdate 包，供镜像内嵌。
#
# 仅公钥进入源码树与固件；对应私钥只保存在本地 .keys/ 或 CI Secret 中。
# 用法：install-firmware-signing-key.sh <ZWRT 源码目录>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ROOT="$(cd "${1:?用法: install-firmware-signing-key.sh <ZWRT 源码目录>}" && pwd)"
PUBKEY="$REPO_DIR/keys/firmware-signing.pub"
DEST="$ROOT/package/utils/fwupdate/files/firmware-signing.pub"

if [ ! -s "$PUBKEY" ]; then
  echo "::error::缺少固件验签公钥 $PUBKEY" >&2
  exit 1
fi
if [ ! -d "$ROOT/package/utils/fwupdate/files" ]; then
  echo "::error::$ROOT 不是预期的 ZWRT 源码树（缺少 fwupdate 包）" >&2
  exit 1
fi
# usign 公钥文件只有两行：untrusted comment 与 Base64；严格校验避免误把私钥嵌入镜像。
mapfile -t lines < "$PUBKEY"
if [ "${#lines[@]}" -ne 2 ] || [[ "${lines[0]}" != "untrusted comment: "* ]] || [ -z "${lines[1]}" ]; then
  echo "::error::$PUBKEY 不是受支持的 usign 公钥格式" >&2
  exit 1
fi
if printf '%s' "${lines[1]}" | base64 -d 2>/dev/null | wc -c | grep -qvx '42'; then
  echo "::error::$PUBKEY 公钥载荷长度不是 42 字节（Ed + 指纹 + 公钥）" >&2
  exit 1
fi

install -m 0644 "$PUBKEY" "$DEST"
echo "已写入镜像内嵌验签公钥: $DEST"

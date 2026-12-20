#!/usr/bin/env bash
# 在宿主机上编译 OpenWrt usign 的独立版本，供 CI 签名和用户验签使用。
#
# 用法：build-usign-host.sh <输出路径>
# 输出文件已存在且可执行时直接复用；设置 FORCE=1 可强制重编。
set -euo pipefail

OUT="${1:?用法: build-usign-host.sh <输出路径>}"
USIGN_COMMIT="c4c72b1b07945ee192361dc751291a7c98d6adcd"
USIGN_REPO="${USIGN_REPO:-https://github.com/openwrt/usign.git}"
CC_BIN="${CC:-cc}"

if [ -x "$OUT" ] && [ "${FORCE:-0}" != "1" ]; then
  echo "复用已编译的 usign: $OUT"
  exit 0
fi

if ! command -v "$CC_BIN" >/dev/null 2>&1; then
  echo "::error::找不到 C 编译器 $CC_BIN，无法编译 usign" >&2
  exit 1
fi
if ! command -v git >/dev/null 2>&1; then
  echo "::error::找不到 git，无法获取 usign 源码" >&2
  exit 1
fi

WORK="$(mktemp -d)"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

git init -q "$WORK/src"
git -C "$WORK/src" remote add origin "$USIGN_REPO"
# 上游 GitHub 仓库可能启用了协议限速，只拉取锁定提交所需对象。
git -C "$WORK/src" fetch -q --depth 1 origin "$USIGN_COMMIT"
git -C "$WORK/src" checkout -q --detach FETCH_HEAD
ACTUAL="$(git -C "$WORK/src" rev-parse HEAD)"
if [ "$ACTUAL" != "$USIGN_COMMIT" ]; then
  echo "::error::usign 提交不匹配：期望 $USIGN_COMMIT，实际 $ACTUAL" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")"
# USE_LIBUBOX 不启用时使用源码自带的 base64.c，不依赖 OpenWrt libubox。
"$CC_BIN" -O2 -std=gnu99 -Wall -Werror -I"$WORK/src" \
  "$WORK/src/ed25519.c" "$WORK/src/edsign.c" "$WORK/src/f25519.c" \
  "$WORK/src/fprime.c" "$WORK/src/sha512.c" "$WORK/src/main.c" \
  "$WORK/src/base64.c" -o "$OUT.tmp"
chmod 0755 "$OUT.tmp"
mv -f "$OUT.tmp" "$OUT"
echo "已从锁定提交 ${USIGN_COMMIT:0:12} 编译 usign: $OUT"

#!/usr/bin/env bash
# 校验生成的 .config：额外软件包与原版主题没有被依赖裁剪掉，
# 且至少选中了一个机型。
#
# 用法: validate-config.sh <ZWRT 源码目录>
set -euo pipefail

ROOT="$(cd "${1:?用法: validate-config.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

make defconfig

rc=0

# 逐个确认额外软件包与两个原版主题仍然被选中
for pkg in ${EXTRA_PACKAGES} luci-theme-bootstrap luci-theme-design; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 被 defconfig 裁剪掉了（依赖不满足？）"
    rc=1
  fi
done

enabled=$(grep -c '^CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_.*=y$' .config || true)
total=$(wc -w <<< "${ZWRT_DEVICES}")
echo "已启用的机型: ${enabled:-0} / ${total}"

if [ "${enabled:-0}" -eq 0 ]; then
  echo "::error::没有任何机型被选中"
  rc=1
elif [ "${enabled:-0}" -lt "$total" ]; then
  echo "::warning::只有 ${enabled:-0} / ${total} 个机型被启用"
fi

exit ${rc}

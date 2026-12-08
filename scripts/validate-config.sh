#!/usr/bin/env bash
# 校验生成的 .config：额外软件包与原版主题没有被依赖裁剪掉，
# 防火墙只有 nftables 版本、且至少选中了一个机型。
#
# 用法: validate-config.sh <ZWRT 源码目录>
set -euo pipefail

# 必须在 cd 之前解析脚本所在目录：BASH_SOURCE 可能是相对路径（CI 里就是
# repo/scripts/validate-config.sh），cd 进源码树后再拼会指向错误位置。
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ROOT="$(cd "${1:?用法: validate-config.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

make defconfig

rc=0

# 逐个确认额外软件包与两个原版主题仍然被选中
# EXTRA_PACKAGES 在 CI 里由工作流 env 提供；本地直跑时可能没设，
# 用 :- 兜底避免 set -u 中断。空值时只校验两个原版主题。
for pkg in ${EXTRA_PACKAGES:-} luci-theme-bootstrap luci-theme-design; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 被 defconfig 裁剪掉了（依赖不满足？）"
    rc=1
  fi
done

# firewall 与 firewall4 都 PROVIDES:=uci-firewall，而 luci-app-firewall 依赖
# uci-firewall。两个包同时进仓库时，apk 解析出两个提供者、版本号又对不上
# （firewall 2025-10-03 / firewall4 2025-03-17），镜像打包阶段会直接报
#
#   ERROR: unable to select packages:
#     firewall-...: conflicts: firewall4-...[uci-firewall=...]
#
# OpenWrt 25.x 用的是 nftables 的 firewall4，这里强制只保留它。
if grep -q '^CONFIG_PACKAGE_firewall=y$' .config; then
  echo "::error::firewall（旧版 iptables）被选中，会与 firewall4 冲突；应只保留 firewall4"
  rc=1
fi
if ! grep -q '^CONFIG_PACKAGE_firewall4=' .config; then
  echo "::error::firewall4 未被选中，镜像将没有防火墙"
  rc=1
fi

enabled=$(grep -c '^CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_.*=y$' .config || true)
# ZWRT_DEVICES 由 gen-config.py 写进 GITHUB_ENV，只在 CI 里存在。
# 本地直跑时该变量为空，这里退化为只报告实际启用的机型数，不做分母比较。
if [ -n "${ZWRT_DEVICES:-}" ]; then
  total=$(wc -w <<< "${ZWRT_DEVICES}")
  echo "已启用的机型: ${enabled:-0} / ${total}"
else
  total=""
  echo "已启用的机型: ${enabled:-0}（未提供 ZWRT_DEVICES，跳过分母比较）"
fi

if [ "${enabled:-0}" -eq 0 ]; then
  echo "::error::没有任何机型被选中"
  rc=1
elif [ -n "$total" ] && [ "${enabled:-0}" -lt "$total" ]; then
  echo "::warning::只有 ${enabled:-0} / ${total} 个机型被启用"
fi

# defconfig 会把上游 default y 的子选项一并展开（passwall 的 Xray 在 aarch64
# 上默认开启、rclone 的 webui 也是）。本体包没选中时这些项仍出现在 .config
# 里，虽然不产出包，但会让人误判已装对应功能。放在 defconfig 之后清理，
# 再跑一次 defconfig 让 kconfig 确认这些显式关闭不被覆盖。
if [ "$rc" -eq 0 ]; then
  python3 "$SCRIPT_DIR/gen-config.py" --prune "$ROOT"
  make defconfig >/dev/null
  rebound=$(grep -cE '^CONFIG_PACKAGE_[A-Za-z0-9_.+-]+_INCLUDE_.*=y$' .config || true)
  if [ "${rebound:-0}" -gt 0 ]; then
    echo "::warning::仍有 ${rebound} 个 _INCLUDE_ 子选项为 y，请人工确认其本体是否已选中"
  fi
fi

exit ${rc}

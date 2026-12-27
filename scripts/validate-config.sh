#!/usr/bin/env bash
# 校验生成的 .config 并执行 defconfig，拦截被依赖裁剪或与构建约束冲突的配置。
# 用法: validate-config.sh <ZWRT 源码目录>（ZWRT_TARGET 默认为 zte/zx279133）。
set -euo pipefail

# 必须在 cd 之前解析脚本所在目录，BASH_SOURCE 可能是相对路径。
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ROOT="$(cd "${1:?用法: validate-config.sh <ZWRT 源码目录>}" && pwd)"
cd "$ROOT"

ZWRT_TARGET="${ZWRT_TARGET:-zte/zx279133}"
case "$ZWRT_TARGET" in
  zte/zx279133) device_re='^CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_.*=y$' ;;
  zx279131/generic) device_re='^CONFIG_TARGET_DEVICE_zx279131_generic_DEVICE_.*=y$' ;;
  *) echo "::error::不支持的 ZWRT_TARGET: ${ZWRT_TARGET}"; exit 1 ;;
esac

IPTV_BUILD_PACKAGES=(
  luci-app-zte-iptv
  luci-i18n-zte-iptv-zh-cn
  zte-iptv-msd
  zte-iptv-omcproxy
)
IPTV_LUCI_PACKAGES=(luci-app-zte-iptv luci-i18n-zte-iptv-zh-cn)
# 与 gen-config.py 的 IPTV_EXCLUDED_DEVICES 保持一致。
IPTV_EXCLUDED_DEVICES=(zte_zxslc-sr1010 zte_zxslc-sr1010-max zte_zxslc-sr7420)

make defconfig

rc=0

# defconfig 后确认固定全量开关仍全部开启。
for opt in ALL ALL_NONSHARED ALL_KMODS SDK IB MAKE_TOOLCHAIN; do
  if ! grep -q "^CONFIG_${opt}=y$" .config; then
    actual=$(grep "^CONFIG_${opt}=" .config || echo "(未设置)")
    echo "::error::CONFIG_${opt} 未开启（实际为 ${actual}）；每次构建必须全量编译软件包并产出 SDK、ImageBuilder 与工具链"
    rc=1
  fi
done

# 拦截 llvm-bpf 源码编译；启用预编译时确认所需工具可用。
if grep -q '^CONFIG_USE_LLVM_BUILD=y$' .config; then
  echo "::error::CONFIG_USE_LLVM_BUILD=y 会从源码编译 llvm-bpf；请先运行 scripts/setup-host-llvm.sh 登记宿主机 LLVM"
  rc=1
fi
if grep -q '^CONFIG_USE_LLVM_PREBUILT=y$' .config; then
  for tool in clang llc opt llvm-dis llvm-strip; do
    if [ ! -x "$ROOT/llvm-bpf/bin/$tool" ]; then
      echo "::error::CONFIG_USE_LLVM_PREBUILT=y 但 llvm-bpf/bin/$tool 不可用；请先运行 scripts/setup-host-llvm.sh"
      rc=1
    fi
  done
fi

# 额外软件包与 Bootstrap 必须保持 =y；lucky/IPTV 套件例外，下方按 =m 校验。
for pkg in ${EXTRA_PACKAGES:-} luci-theme-bootstrap; do
  case "$pkg" in
    luci-app-lucky|lucky|luci-app-zte-iptv|luci-i18n-zte-iptv-zh-cn|zte-iptv-msd|zte-iptv-omcproxy) continue ;;
  esac
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 被 defconfig 裁剪掉了（依赖不满足？）"
    rc=1
  fi
done

# 主题移除补丁必须生效，否则 defconfig 会把 design 重新拉回 =y。
if grep -qE '^CONFIG_PACKAGE_luci-theme-design=[ym]$' .config; then
  echo "::error::luci-theme-design 仍被选中；scripts/patches/remove-luci-theme-design.patch 可能没应用"
  rc=1
fi

# 在线更新必须内置 usign 与固定的固件验签公钥。
if ! grep -q '^CONFIG_PACKAGE_usign=y$' .config; then
  echo "::error::CONFIG_PACKAGE_usign 未选中；fwupdate 依赖或固件签名补丁未生效"
  rc=1
fi
if [ ! -s "$ROOT/package/utils/fwupdate/files/firmware-signing.pub" ]; then
  echo "::error::fwupdate 包缺少内嵌固件验签公钥；请先运行 scripts/install-firmware-signing-key.sh"
  rc=1
fi

# 只允许 firewall4；旧版 firewall 与它冲突。
if grep -q '^CONFIG_PACKAGE_firewall=y$' .config; then
  echo "::error::firewall（旧版 iptables）被选中，会与 firewall4 冲突；应只保留 firewall4"
  rc=1
fi
if ! grep -q '^CONFIG_PACKAGE_firewall4=' .config; then
  echo "::error::firewall4 未被选中，镜像将没有防火墙"
  rc=1
fi

enabled=$(grep -cE "${device_re}" .config || true)
# ZWRT_DEVICES 由 CI 提供；未设置时跳过分母比较。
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

# 清理 defconfig 展开出的孤立 _INCLUDE_ 子选项，再运行 defconfig 确认。
if [ "$rc" -eq 0 ]; then
  python3 "$SCRIPT_DIR/gen-config.py" --prune "$ROOT"
  make defconfig >/dev/null
  # 只统计本体明确未选中的 _INCLUDE_ 子选项；本体已选中的合法子选项不应告警。
  rebound=$(python3 "$SCRIPT_DIR/gen-config.py" --count-orphans "$ROOT")
  if [ "${rebound:-0}" -gt 0 ]; then
    echo "::warning::仍有 ${rebound} 个孤立 _INCLUDE_ 子选项，请人工确认其本体是否已选中"
  fi
fi

# 版本字段依赖默认关闭的 IMAGEOPT 与 VERSIONOPT，缺少时会被 defconfig 丢弃。
# 文件名只保留一段短哈希：VERSION_NUMBER 必须参与文件名，VERSION_CODE_FILENAMES
# 必须在 defconfig 后仍关闭，否则上游 REVISION 的 r0-<同一哈希> 会再次追加。
for opt in IMAGEOPT VERSIONOPT; do
  if ! grep -q "^CONFIG_${opt}=y$" .config; then
    echo "::error::CONFIG_${opt} 未开启；版本号会被 defconfig 丢弃"
    rc=1
  fi
done

if ! grep -q '^CONFIG_VERSION_FILENAMES=y$' .config; then
  actual=$(grep '^CONFIG_VERSION_FILENAMES=' .config || echo "(未设置)")
  echo "::error::CONFIG_VERSION_FILENAMES 未开启；版本号中的短哈希会从文件名消失，实际为 ${actual}"
  rc=1
fi

if ! grep -qx '# CONFIG_VERSION_CODE_FILENAMES is not set' .config || grep -q '^CONFIG_VERSION_CODE_FILENAMES=' .config; then
  actual=$(grep 'CONFIG_VERSION_CODE_FILENAMES' .config || echo "(未设置)")
  echo "::error::CONFIG_VERSION_CODE_FILENAMES 必须关闭；否则上游 REVISION 的 r0-<短哈希> 会重复进入文件名，实际为 ${actual}"
  rc=1
fi

if ! grep -q '^CONFIG_VERSION_NUMBER="v4\.0 [0-9]\{8\} [0-9a-f]\{7,40\}"$' .config; then
  actual=$(grep '^CONFIG_VERSION_NUMBER=' .config || echo "(未设置)")
  echo "::error::CONFIG_VERSION_NUMBER 不是预期的 v4.0 <YYYYMMDD> <短哈希>，实际为 ${actual}"
  rc=1
fi

if ! grep -q '^CONFIG_VERSION_DIST="ZWRT"$' .config; then
  actual=$(grep '^CONFIG_VERSION_DIST=' .config || echo "(未设置)")
  echo "::error::CONFIG_VERSION_DIST 应为 ZWRT（设备上拼出 \"ZWRT v4.0 ...\"），实际为 ${actual}"
  rc=1
fi

# SR1010 固件头 H_VERSION 只有 32 字节，两段版本串加空格必须小于 32 字节。
if grep -q '^CONFIG_VERSION_NUMBER=' .config && grep -q '^CONFIG_VERSION_DIST=' .config; then
  v_dist=$(grep '^CONFIG_VERSION_DIST=' .config | sed 's/^CONFIG_VERSION_DIST=//;s/^"//;s/"$//')
  v_num=$(grep '^CONFIG_VERSION_NUMBER=' .config | sed 's/^CONFIG_VERSION_NUMBER=//;s/^"//;s/"$//')
  v_hdr="${v_dist} ${v_num}"
  v_len=$(printf '%s' "$v_hdr" | wc -c)
  if [ "$v_len" -ge 32 ]; then
    echo "::error::固件头版本串 '${v_hdr}' 共 ${v_len} 字节，超过 SR1010 H_VERSION 字段可容纳的 31 字节"
    rc=1
  else
    echo "固件版本: ${v_hdr}（固件头 ${v_len} 字节）"
  fi
fi

# 全机型 LuCI 语言包、应用及其依赖必须全部选中。
for pkg in luci-i18n-diskman-zh-cn luci-i18n-ramfree-zh-cn \
           luci-i18n-upnp-zh-cn luci-app-diskman luci-app-ramfree \
           luci-app-upnp miniupnpd-nftables \
           luci-i18n-ttyd-zh-cn luci-app-ttyd ttyd; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 未选中（依赖不满足或被 defconfig 裁剪）"
    rc=1
  fi
done

# ttyd 依赖的 libwebsockets-full 与 libwebsockets-openssl 互斥。
if grep -qE '^CONFIG_PACKAGE_libwebsockets-openssl=[ym]$' .config; then
  echo "::error::libwebsockets-openssl 与 ttyd 依赖的 libwebsockets-full 互斥"
  rc=1
fi

# 只允许 miniupnpd-nftables；iptables 版会与 firewall4 冲突。
if grep -qE '^CONFIG_PACKAGE_miniupnpd-iptables=[ym]$' .config; then
  echo "::error::miniupnpd-iptables 被选中，应只用 miniupnpd-nftables"
  rc=1
fi

# USB 专属包必须为 =m，避免 =y 进入所有机型共用的 rootfs。
for pkg in luci-app-cifs-mount luci-i18n-cifs-mount-zh-cn \
           luci-app-samba4 luci-i18n-samba4-zh-cn; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=m$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 不是 m；=y 会污染无 USB 机型的 rootfs"
    rc=1
  fi
done

# IPTV 四包必须为 =m，仅由按机型包配置选择安装。
for pkg in "${IPTV_BUILD_PACKAGES[@]}"; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=m$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 不是 m；=y 会把 IPTV 套件带进纯路由器镜像"
    rc=1
  fi
done

# lucky 两包必须为 =m；=y 会进入共享 rootfs，且无法按机型 apk del。
for pkg in luci-app-lucky lucky; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=m$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 不是 m；=y 会让 SR1010 超槽位"
    rc=1
  fi
done

# 纯路由器不得带 IPTV 包；其余选中的光口机型必须含 IPTV 界面与中文语言包。
iptv_devices_checked=0
while IFS= read -r dev; do
  [ -n "$dev" ] || continue
  pkg_line=$(grep "^CONFIG_TARGET_DEVICE_PACKAGES_.*_DEVICE_${dev}=\"" .config || true)
  excluded=0
  for skip_dev in "${IPTV_EXCLUDED_DEVICES[@]}"; do
    if [ "$dev" = "$skip_dev" ]; then excluded=1; break; fi
  done
  if [ "$excluded" -eq 1 ]; then
    if grep -qE 'luci-app-zte-iptv|luci-i18n-zte-iptv|zte-iptv-(msd|omcproxy)' <<< "$pkg_line"; then
      echo "::error::$dev 是无光口纯路由器，按机型包配置里不应出现 IPTV 套件"
      rc=1
    fi
  else
    iptv_devices_checked=$((iptv_devices_checked + 1))
    for pkg in "${IPTV_LUCI_PACKAGES[@]}"; do
      if ! grep -qw "$pkg" <<< "$pkg_line"; then
        echo "::error::$dev 是光口机型，按机型包配置里缺少 ${pkg}"
        rc=1
      fi
    done
  fi
done < <(grep -E '^CONFIG_TARGET_DEVICE_.*_DEVICE_.*=y$' .config | sed -E 's/^CONFIG_TARGET_DEVICE_.*_DEVICE_(.*)=y$/\1/')
echo "已核对 ${iptv_devices_checked} 个选中光口机型的 IPTV 按机型包配置；纯路由器排除"

# 至少应有一条非空的按机型追加包配置。
usb_extra=$(grep -c '^CONFIG_TARGET_DEVICE_PACKAGES_.*_DEVICE_.*=".*"' .config || true)
if [ "${usb_extra:-0}" -eq 0 ]; then
  echo "::error::没有任何机型被追加专属包"
  rc=1
else
  echo "已为 ${usb_extra} 个机型追加按机型包配置"
fi

# SR1010 必须不带 lucky，避免固定固件槽位超出容量。
if grep -q '^CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_zte_zxslc-sr1010=y$' .config; then
  sr1010_line=$(grep '^CONFIG_TARGET_DEVICE_PACKAGES_zte_zx279133_DEVICE_zte_zxslc-sr1010="' .config || true)
  if [ -z "$sr1010_line" ]; then
    echo "::error::SR1010 没有按机型包配置行；lucky 会进镜像并超出 41 MiB 槽位"
    rc=1
  else
    if grep -q 'lucky' <<< "$sr1010_line"; then
      echo "::error::SR1010 的按机型包配置里出现 lucky，镜像将超出 41 MiB 槽位"
      rc=1
    fi
    if ! grep -q 'luci-app-cifs-mount' <<< "$sr1010_line"; then
      echo "::error::SR1010 是 USB 机型，按机型包配置里应有 luci-app-cifs-mount"
      rc=1
    fi
  fi
fi

# SR1010-Max 走 UBI 卷，应当带 lucky。
if grep -q '^CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_zte_zxslc-sr1010-max=y$' .config; then
  sr1010max_line=$(grep '^CONFIG_TARGET_DEVICE_PACKAGES_zte_zx279133_DEVICE_zte_zxslc-sr1010-max="' .config || true)
  if [ -z "$sr1010max_line" ]; then
    echo "::error::SR1010-Max 没有按机型包配置行"
    rc=1
  elif ! grep -q 'lucky' <<< "$sr1010max_line"; then
    echo "::error::SR1010-Max 应当带 lucky；它走 UBI 卷，不受 41 MiB 槽位限制"
    rc=1
  fi
fi

# SR7420 也使用固定 rootfs 槽位，应排除 lucky。
if grep -q '^CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_zte_zxslc-sr7420=y$' .config; then
  sr7420_line=$(grep '^CONFIG_TARGET_DEVICE_PACKAGES_zte_zx279133_DEVICE_zte_zxslc-sr7420="' .config || true)
  if [ -n "$sr7420_line" ] && grep -q 'lucky' <<< "$sr7420_line"; then
    echo "::error::SR7420 的按机型包配置里出现 lucky，固定 rootfs 槽位可能超出"
    rc=1
  fi
fi

exit ${rc}

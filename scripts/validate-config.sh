#!/usr/bin/env bash
# 校验生成的 .config：额外软件包与原版主题没有被依赖裁剪掉，
# 防火墙只有 nftables 版本、且至少选中了一个机型。
#
# 用法: validate-config.sh <ZWRT 源码目录>
# 环境变量 ZWRT_TARGET 指定当前校验的 target（默认 zte/zx279133）。
set -euo pipefail

# 必须在 cd 之前解析脚本所在目录：BASH_SOURCE 可能是相对路径（CI 里就是
# repo/scripts/validate-config.sh），cd 进源码树后再拼会指向错误位置。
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
# 与 gen-config.py 的 IPTV_EXCLUDED_DEVICES 保持一致：三款无光口纯路由器。
IPTV_EXCLUDED_DEVICES=(zte_zxslc-sr1010 zte_zxslc-sr1010-max zte_zxslc-sr7420)

make defconfig

rc=0

# 每次构建都是全量、无裁剪的完整构建：确认 defconfig 之后这些开关仍然开启。
# 缺任一项都会让镜像、SDK、ImageBuilder、独立工具链或全量软件包被悄悄省略。
for opt in ALL ALL_NONSHARED ALL_KMODS SDK IB MAKE_TOOLCHAIN; do
  if ! grep -q "^CONFIG_${opt}=y$" .config; then
    actual=$(grep "^CONFIG_${opt}=" .config || echo "(未设置)")
    echo "::error::CONFIG_${opt} 未开启（实际为 ${actual}）；每次构建必须全量编译软件包并产出 SDK、ImageBuilder 与工具链"
    rc=1
  fi
done

# 全量软件包会拉起 BPF 依赖；上游默认会从源码编译一整份 llvm-bpf，
# 实测 60–86 分钟。必须由 scripts/setup-host-llvm.sh 登记宿主机 LLVM，
# 走预编译 BPF 工具链，避免每次从零构建浪费时间在这份工具链上。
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

# 逐个确认额外软件包仍然被选中。
# EXTRA_PACKAGES 在 CI 里由工作流 env 提供；本地直跑时可能没设，
# 用 :- 兜底避免 set -u 中断。空值时只校验 Bootstrap 主题。
#
# lucky / IPTV 套件例外：它们是 =m，单独在下方校验；即便本地旧命令仍把
# IPTV 包写进 EXTRA_PACKAGES，也必须按 =m 检查，不能要求 =y。
#
# luci-theme-design 不在校验范围：它已由
# scripts/patches/remove-luci-theme-design.patch 从 DEVICE_PACKAGES 移除，
# 这里反过来要求它必须没有被选中（见下方单独校验）。
for pkg in ${EXTRA_PACKAGES:-} luci-theme-bootstrap; do
  case "$pkg" in
    luci-app-lucky|lucky|luci-app-zte-iptv|luci-i18n-zte-iptv-zh-cn|zte-iptv-msd|zte-iptv-omcproxy) continue ;;
  esac
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 被 defconfig 裁剪掉了（依赖不满足？）"
    rc=1
  fi
done

# luci-theme-design 必须缺席。若补丁没打上，defconfig 会按 DEVICE_PACKAGES
# 把它重新拉回 =y，而它占 SR1010 squashfs 0.28 MB、槽位余量本就紧张。
if grep -qE '^CONFIG_PACKAGE_luci-theme-design=[ym]$' .config; then
  echo "::error::luci-theme-design 仍被选中；scripts/patches/remove-luci-theme-design.patch 可能没应用"
  rc=1
fi

# 固件在线更新必须内置 usign 与固定验签公钥。补丁会给 fwupdate 增加
# +usign 依赖并安装公钥；如果配置裁剪或铺设脚本漏跑，在这里直接拦住，
# 避免产出无法验证签名、或悄悄沿用旧公钥的固件。
if ! grep -q '^CONFIG_PACKAGE_usign=y$' .config; then
  echo "::error::CONFIG_PACKAGE_usign 未选中；fwupdate 依赖或固件签名补丁未生效"
  rc=1
fi
if [ ! -s "$ROOT/package/utils/fwupdate/files/firmware-signing.pub" ]; then
  echo "::error::fwupdate 包缺少内嵌固件验签公钥；请先运行 scripts/install-firmware-signing-key.sh"
  rc=1
fi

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

enabled=$(grep -cE "${device_re}" .config || true)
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
  # 只统计「本体明确未选中」的孤立项；本体已选中的 _INCLUDE_ 子选项
  # （例如 luci-app-diskman 的 btrfs_progs/lsblk）是合法配置，不应告警。
  rebound=$(python3 "$SCRIPT_DIR/gen-config.py" --count-orphans "$ROOT")
  if [ "${rebound:-0}" -gt 0 ]; then
    echo "::warning::仍有 ${rebound} 个孤立 _INCLUDE_ 子选项，请人工确认其本体是否已选中"
  fi
fi

# 固件版本：设备上显示 "ZWRT v4.0 <YYYYMMDD> <短哈希>"。
# 它由两个符号拼成（DISTRIB_DESCRIPTION 是 "%D %V %C"）：
#   CONFIG_VERSION_DIST   = ZWRT
#   CONFIG_VERSION_NUMBER = v4.0 <YYYYMMDD> <短哈希>
# 经 include/version.mk 的 %D/%V 替换写进 /etc/openwrt_release、
# /usr/lib/os-release、/etc/openwrt_version 与 /etc/banner。
#
# 两者都位于 image-config.in 的 "if VERSIONOPT" 块内，VERSIONOPT
# 又依赖 IMAGEOPT，两者默认都是 n。缺任一个 defconfig 都会把值丢掉，
# 固件静默显示上游默认的 25.12-SNAPSHOT —— 所以都要校验。
for opt in IMAGEOPT VERSIONOPT; do
  if ! grep -q "^CONFIG_${opt}=y$" .config; then
    echo "::error::CONFIG_${opt} 未开启；版本号会被 defconfig 丢弃"
    rc=1
  fi
done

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

# 固件头长度：sr1010-mkfw.py 的 H_VERSION 只有 32 字节，put_str() 在
# len >= 32 时 sys.exit 且不截断。mkfw 收到的 -v 是
# "$(VERSION_DIST) $(VERSION_NUMBER)"，两段加空格必须 < 32 字节。
# 超长会让 target/linux install 失败，而顶层 make 只打一句
# "ERROR: target/linux failed to build."，真实原因被吞掉（踩过两次）。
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

# 全机型 LuCI 语言包及其本体：i18n 包的 DEPENDS 是本体的包名，
# 本体被裁掉时 i18n 也装不进镜像，这里成对检查。
for pkg in luci-i18n-diskman-zh-cn luci-i18n-ramfree-zh-cn \
           luci-i18n-upnp-zh-cn luci-app-diskman luci-app-ramfree \
           luci-app-upnp miniupnpd-nftables \
           luci-i18n-ttyd-zh-cn luci-app-ttyd ttyd; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=y$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 未选中（依赖不满足或被 defconfig 裁剪）"
    rc=1
  fi
done

# ttyd 依赖 libwebsockets-full，它与 libwebsockets-openssl 互斥。
# 只有 mosquitto 的 MOSQUITTO_LWS 会引入 openssl 变体，确认它没被选中。
if grep -qE '^CONFIG_PACKAGE_libwebsockets-openssl=[ym]$' .config; then
  echo "::error::libwebsockets-openssl 与 ttyd 依赖的 libwebsockets-full 互斥"
  rc=1
fi

# miniupnpd 有两个实现都 PROVIDES:=miniupnpd，必须只用 nftables 版：
# iptables 版会拖入 iptables/libip4tc，与 firewall4 的 nftables 体系冲突。
# 未选中时该行形如「# CONFIG_PACKAGE_xxx is not set」或根本不存在，
# 只有 =y / =m 才算被选中。
if grep -qE '^CONFIG_PACKAGE_miniupnpd-iptables=[ym]$' .config; then
  echo "::error::miniupnpd-iptables 被选中，应只用 miniupnpd-nftables"
  rc=1
fi

# USB 专属包必须是 m：=y 会被装进所有机型共用的 root.orig-<board>，
# 连没有 USB 口的机型也会带上 cifs-mount/samba4。
for pkg in luci-app-cifs-mount luci-i18n-cifs-mount-zh-cn \
           luci-app-samba4 luci-i18n-samba4-zh-cn; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=m$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 不是 m；=y 会污染无 USB 机型的 rootfs"
    rc=1
  fi
done

# IPTV 套件只允许按机型安装：四个包都必须是 m。若写 =y 会进入共享
# root.orig-<board>，三款无光口纯路由器也会被打进 IPTV 套件。
for pkg in "${IPTV_BUILD_PACKAGES[@]}"; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=m$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 不是 m；=y 会把 IPTV 套件带进纯路由器镜像"
    rc=1
  fi
done

# lucky 一族必须是 m（只编出 .apk 进包仓库），装进哪些机型由
# CONFIG_TARGET_DEVICE_PACKAGES_* 决定。
# 不能用 =y：=y 会进所有机型共用的 root.orig-<board>，而 luci-app-lucky
# 硬依赖 lucky，按机型 apk del 会被依赖检查拒绝（且被 image.mk 的
# `-$(apk_target) del` 静默忽略），SR1010 的 41 MiB 槽位必然超限。
for pkg in luci-app-lucky lucky; do
  if ! grep -q "^CONFIG_PACKAGE_${pkg}=m$" .config; then
    echo "::error::CONFIG_PACKAGE_${pkg} 不是 m；=y 会让 SR1010 超槽位"
    rc=1
  fi
done

# 按机型检查 IPTV：三款纯路由器不得出现任何 IPTV 包；其余选中的光口机型
# 必须成对带上 luci-app-zte-iptv 与中文语言包（msd/omcproxy 由 apk 自动拉取）。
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

# 按机型追加/移除包：只有带 USB 的机型该有 cifs-mount/samba4，
# 非 LUCKY_EXCLUDED 的机型该有 lucky。
usb_extra=$(grep -c '^CONFIG_TARGET_DEVICE_PACKAGES_.*_DEVICE_.*=".*"' .config || true)
if [ "${usb_extra:-0}" -eq 0 ]; then
  echo "::error::没有任何机型被追加专属包"
  rc=1
else
  echo "已为 ${usb_extra} 个机型追加按机型包配置"
fi

# SR1010（非 Max）必须**不带** lucky：它的 rootfs 要塞进 41 MiB 固件槽位，
# lucky 静态二进制占 13.6 MB 且 xz 压不动。
# devices 输入可以只选择部分机型，因此只在 SR1010 确实被选中时检查。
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

# SR1010-Max 走 sysupgrade-tar（rootfs 在 106 MiB UBI 卷），应当带 lucky。
# 同样只在当前配置选中 SR1010-Max 时检查，避免影响其他机型子集。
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

# SR7420 也是固定 rootfs 槽位（sr7420-mkfw.py HEADER_OFS-FS_OFS = 51.875 MiB），
# 与 SR1010 同样排除 lucky。只在当前配置选中 SR7420 时检查。
if grep -q '^CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_zte_zxslc-sr7420=y$' .config; then
  sr7420_line=$(grep '^CONFIG_TARGET_DEVICE_PACKAGES_zte_zx279133_DEVICE_zte_zxslc-sr7420="' .config || true)
  if [ -n "$sr7420_line" ] && grep -q 'lucky' <<< "$sr7420_line"; then
    echo "::error::SR7420 的按机型包配置里出现 lucky，固定 rootfs 槽位可能超出"
    rc=1
  fi
fi

exit ${rc}

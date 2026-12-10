#!/usr/bin/env python3
"""生成 ZWRT 编译用的 .config，并把选中的机型写入 GITHUB_ENV。

用法: gen-config.py <ZWRT 源码目录>

镜像与软件包必须在同一次构建中产出：kmod 包依赖
kernel (=<版本>~<vermagic>-r<发布号>)，而 vermagic 是内核配置的 md5。
若分开构建且一边开了 CONFIG_ALL_KMODS、另一边没开，两者 vermagic 不同，
软件包将无法安装到镜像上。因此这里只生成一份统一配置。

编译范围按用途分两层，不追求「全量」：
  - 内核模块：默认只编固件实际需要的（由 DEVICE_PACKAGES 及依赖决定）。
    全量编 CONFIG_ALL_KMODS 会逐个撞上内核 7.3 与 ZWRT 上游的 FILES/DEPENDS
    声明不一致，这些缺陷不影响固件本身，只阻断构建。确需完整 kmod 仓库时
    用 BUILD_ALL_KMODS=1 开启。
  - 用户态软件包：只编镜像实际用到的（DEVICE_PACKAGES + EXTRA_PACKAGES
    及其依赖），不开 CONFIG_ALL。
    CONFIG_ALL 会把 feeds 里上千个包全部拉进来，其中 rust、net-tools、
    softethervpn、atm-* 等与 ZTE 光猫无关，还会因工具链版本、缺依赖
    等原因大批失败，既拖长构建又让日志淹没在噪声里。

环境变量:
  EXTRA_PACKAGES      每台设备额外追加的软件包（空格分隔）
  DEVICES_INPUT       手动指定的机型子集（空格分隔，留空表示全部）
  BUILD_ALL_PACKAGES  1 表示额外编出全量用户态软件包仓库（CONFIG_ALL）
  BUILD_ALL_KMODS     1 表示全量编出内核模块（CONFIG_ALL_KMODS）
  ZWRT_SHA_SHORT      本次构建的 ZWRT 提交短哈希（resolve-commit.sh 产出）
  BUILD_DATE          固件版本里的构建日期，格式 YYYYMMDD（北京时间）
  GITHUB_ENV          GitHub Actions 环境文件，用于输出 ZWRT_DEVICES
"""

import os
import pathlib
import re
import sys
from datetime import datetime, timedelta, timezone

# ---------------------------------------------------------------------------
# 所有机型都装的 LuCI 中文语言包。
#
# 只放纯用户态、且本体是「光猫上也用得着」的应用。四个都不碰内核：
#   diskman  磁盘/分区管理，配合 USB 存储与内置 flash 都有用
#   ramfree  查看与释放内存
#   upnp     UPnP IGD / NAT-PMP 端口映射
#   ttyd     Web 终端（luci-app-ttyd 依赖 ttyd 二进制，纯用户态）
# ---------------------------------------------------------------------------
GLOBAL_LUCI_I18N = [
    "luci-i18n-diskman-zh-cn",
    "luci-i18n-ramfree-zh-cn",
    "luci-i18n-upnp-zh-cn",
    "luci-i18n-ttyd-zh-cn",
]

# 上面四个语言包的本体。i18n 包的 DEPENDS 是 $(PKG_NAME)（见 luci.mk 的
# LuciTranslation），本体没选中时 kconfig 会把 i18n 裁成 m/n，镜像打包时
# 报缺依赖。所以必须成对选中。
#
# miniupnpd-nftables 是 luci-app-upnp 的依赖：luci-app-upnp 依赖虚拟名
# miniupnpd，而 feeds 里 miniupnpd-iptables 与 miniupnpd-nftables 都
# PROVIDES:=miniupnpd。本仓库只用 nftables 的 firewall4（见下方防火墙段），
# 必须显式选 nftables 版，否则会选到 iptables 版并与 firewall4 冲突。
#
# ttyd 是 luci-app-ttyd 的依赖（LUCI_DEPENDS:=+luci-base +ttyd）。ttyd 自身
# 依赖 libwebsockets-full，它与 libwebsockets-openssl 互斥；本仓库没有选中
# 会引入 openssl 变体的包（只有 mosquitto 的 MOSQUITTO_LWS 会，默认关），
# 因此不冲突。
GLOBAL_LUCI_APPS = [
    "luci-app-diskman",
    "luci-app-ramfree",
    "luci-app-upnp",
    "luci-app-ttyd",
    "ttyd",
    "miniupnpd-nftables",
]

# ---------------------------------------------------------------------------
# 只在带 USB 接口的机型上装。
#
# 为什么不能简单用 CONFIG_PACKAGE_*=y：=y 的包会被装进所有机型共用的
# root.orig-<board>（见 include/rootfs.mk 的 TARGET_DIR_ORIG），每台设备的
# rootfs 都是从它复制出来的，无法按机型区分。按机型追加只能走两条路：
#   1. 包用 =m（只编译出 .apk，不进全局 rootfs）
#   2. 机型上写 CONFIG_TARGET_DEVICE_PACKAGES_zte_zx279133_DEVICE_<slug>
#      （include/image.mk 的 DEVICE_EXTRA_PACKAGES，需 TARGET_PER_DEVICE_ROOTFS）
# 镜像打包时 target-dir-% 规则会从本地包仓库 apk add 这些包。
# ---------------------------------------------------------------------------
USB_LUCI_PACKAGES = [
    "luci-app-cifs-mount",
    "luci-i18n-cifs-mount-zh-cn",
    "luci-app-samba4",
    "luci-i18n-samba4-zh-cn",
]

# 确实带 USB 接口的机型。判定依据是各机型的 DTS（target/linux/zte/files/
# arch/arm64/boot/dts/zte/），逐个看过 &usb2/&usb3 的 status 与文件头注释：
#
#   star_sg350h          &usb2 okay，LED 绑 usb2_port1/usb3_port1
#   cmdc_hx5-9salite     &usb2 okay（注释说明第二个口挂在 15008000）
#   zte_f7005mv3         1x USB3 + 1x USB2，注释与 LED 均印证
#   zte_g7615            Dual USB 3.0 xHCI，&usb2 okay
#   zte_zxslc-sr1010     &usb3 okay，COMMON_PACKAGES 已含 kmod-usb-storage
#   zte_zxslc-sr1010-max 继承 sr1010.dts，同上
#   skyworth_sk-d840n    Dual USB 3.1 xHCI
#   skyworth_sk-d849n    Dual xHCI
#   zte_f7015uv3b        Dual xHCI
#   zte_f7615uv3b        Dual xHCI
#   zte_g7615av5         2x xHCI
#   zte_g7615v2          Dual xHCI
#
# 不在名单里的三台及其依据：
#   zte_f7005tv3  DTS 注释「Verified usb=0 on F7005TV3」，&usb2/&usb3 均 disabled
#   zte_f7015tv3  DTS 注释「no external USB ports」，&usb2 是继承来的，无外置口
#   zte_g7715v5   只 include zx279133.dtsi，没有任何 &usb 覆盖，默认 disabled
USB_DEVICES = [
    "star_sg350h",
    "cmdc_hx5-9salite",
    "zte_f7005mv3",
    "zte_g7615",
    "zte_zxslc-sr1010",
    "zte_zxslc-sr1010-max",
    "skyworth_sk-d840n",
    "skyworth_sk-d849n",
    "zte_f7015uv3b",
    "zte_f7615uv3b",
    "zte_g7615av5",
    "zte_g7615v2",
]

# ---------------------------------------------------------------------------
# 不装 lucky 的机型。
#
# lucky 与 luci-app-lucky 由 EXTRA_PACKAGES 提供，但只编成 =m（见 main()
# 里 lucky_pkgs 处注释），装不装由本列表决定。
#
# 为什么必须按机型区分，而不是全局 =y 再按机型剔除：
#   luci-app-lucky 的 LUCI_DEPENDS 写死了 +lucky，apk del lucky 会被依赖
#   检查拒绝；而 include/image.mk 里是 `-$(apk_target) del ...`，减号让失败
#   被静默忽略，构建照常往下跑、rootfs 里 lucky 仍在，最后依旧超槽位。
#
# 为什么只排除 SR1010（非 Max）：
#   它是唯一把 rootfs 塞进固定固件槽位的机型 —— sr1010-firmware 走
#   sr1010-mkfw.py，SLOT_SIZE = 0x2900000（41 MiB），扣掉 8 个坏块预留后
#   上限 0x27e0000（39.88 MiB）。lucky 是静态链接的 aarch64 单文件，
#   xz -9e 压缩后体积不变，在 squashfs 里占 13.6 MB（实测含它 23.37 MB、
#   不含 9.73 MB）。
#   其余机型（含 SR1010-Max）都走 sysupgrade-tar，rootfs 落在 UBI 卷
#   （106 MiB 或更大），不受这个槽位限制。
LUCKY_EXCLUDED_DEVICES = [
    "zte_zxslc-sr1010",
]


def discover_devices(root: pathlib.Path) -> list[str]:
    """扫描镜像定义目录，收集全部机型 slug。"""
    found: list[str] = []
    image_dir = root / "target/linux/zte/image"
    for mk in sorted(image_dir.rglob("*.mk")):
        if mk.name == "Makefile":
            continue
        text = mk.read_text(encoding="utf-8", errors="ignore")
        for m in re.finditer(r"^\s*TARGET_DEVICES\s*\+=\s*(.+)$", text, re.M):
            for dev in m.group(1).split():
                if dev not in found:
                    found.append(dev)
    return found


def build_version() -> tuple[str, str] | None:
    """拼出写进固件的版本信息，返回 (VERSION_DIST, VERSION_NUMBER)。

    为什么拆成两段：SR1010 固件头只有 32 字节，而 mkfw 收到的 -v 参数是
    "$(VERSION_DIST) $(VERSION_NUMBER)"（见 target/linux/zte/image/Makefile），
    两段加空格合起来必须短于 32 字节。

    上游默认 VERSION_DIST=ImmortalWrt（12 字节），若 VERSION_NUMBER 再写
    "ZWRT Weekly <日期> <哈希>"，合起来 40 字节，打包 SR1010 镜像时
    sr1010-mkfw.py 的 put_str() 直接 sys.exit("value too long")，
    而顶层 make 只打一句 "ERROR: target/linux failed to build."，极难定位。

    因此把 VERSION_DIST 设为 "ZWRT"，VERSION_NUMBER 只放
    "Weekly <YYYYMMDD> <7位哈希>"。设备上的 DISTRIB_DESCRIPTION 是
    "%D %V %C"，正好拼出 "ZWRT Weekly 20261210 ad4ee5a"，
    而固件头只占 28 字节。

    日期取北京时间，与发布标签、ci-artifact 分支名同一天。CI 里由工作流
    传入 BUILD_DATE，本地直跑时回退到当前北京时间。
    短哈希取 ZWRT_SHA_SHORT 的前 7 位（git 标准短哈希长度）。
    """
    build_date = os.environ.get("BUILD_DATE", "").strip()
    if not build_date:
        # 本地直跑：按北京时间取当天。CI 上始终由工作流传入，走不到这里。
        build_date = datetime.now(timezone(timedelta(hours=8))).strftime("%Y%m%d")
    if not re.fullmatch(r"\d{8}", build_date):
        print(f"错误：BUILD_DATE 必须是 YYYYMMDD，实际为 {build_date!r}", file=sys.stderr)
        return None

    short = os.environ.get("ZWRT_SHA_SHORT", "").strip()
    if not re.fullmatch(r"[0-9a-f]{7,40}", short):
        print("错误：ZWRT_SHA_SHORT 缺失或格式不对（应为 7–40 位十六进制）。"
              "它由 scripts/resolve-commit.sh 写入 GITHUB_ENV，"
              "本地直跑时需自行设置。", file=sys.stderr)
        return None

    dist = "ZWRT"
    number = f"Weekly {build_date} {short[:7]}"
    # put_str() 要求 len(raw) < size，32 字节字段最多放 31 字节
    header = f"{dist} {number}"
    if len(header.encode("ascii")) >= 32:
        print(f"错误：固件头版本串 {header!r} 共 {len(header)} 字节，"
              "超过 SR1010 固件头 32 字节 H_VERSION 字段可容纳的 31 字节",
              file=sys.stderr)
        return None
    return dist, number


def main() -> int:
    # --prune 是给 validate-config.sh 在 defconfig 之后调用的后处理入口：
    # 生成配置时还不存在孤立子选项，它们要到 defconfig 展开上游 default y
    # 时才出现，所以不能塞进主流程。
    if len(sys.argv) == 3 and sys.argv[1] == "--prune":
        root = pathlib.Path(sys.argv[2]).resolve()
        prune_orphan_suboptions(root / ".config")
        return 0

    if len(sys.argv) == 3 and sys.argv[1] == "--count-orphans":
        root = pathlib.Path(sys.argv[2]).resolve()
        print(len(find_orphan_suboptions(root / ".config")))
        return 0

    if len(sys.argv) != 2:
        print("用法: gen-config.py <ZWRT 源码目录>\n"
              "      gen-config.py --prune <ZWRT 源码目录>\n"
              "      gen-config.py --count-orphans <ZWRT 源码目录>", file=sys.stderr)
        return 2

    root = pathlib.Path(sys.argv[1]).resolve()
    extras = os.environ.get("EXTRA_PACKAGES", "").split()
    wanted = os.environ.get("DEVICES_INPUT", "").split()
    # 默认不编全量用户态包：与工作流的 build_packages 默认值保持一致。
    # 只有明确传入 1 / true 才开启，其余（0 / false / 空）一律关闭。
    all_packages = os.environ.get("BUILD_ALL_PACKAGES", "").strip().lower() in ("1", "true")
    # 内核模块默认只编固件需要的；全量编会撞上内核 7.3 的 FILES/DEPENDS 缺陷，
    # 详见下方 CONFIG_ALL_KMODS 处的注释。
    all_kmods = os.environ.get("BUILD_ALL_KMODS", "").strip().lower() in ("1", "true")

    version = build_version()
    if version is None:
        return 1
    version_dist, version_number = version

    found = discover_devices(root)
    if not found:
        print("错误：在 target/linux/zte/image 下没有找到任何机型", file=sys.stderr)
        return 1

    # 手动输入只能收窄范围，不能引入仓库里不存在的机型
    if wanted:
        unknown = [d for d in wanted if d not in found]
        if unknown:
            print(f"错误：未知的机型 slug：{' '.join(unknown)}", file=sys.stderr)
            return 1
        devices = wanted
    else:
        devices = found

    lines = [
        "# 由 .github/workflows/zwrt-autobuild.yml 自动生成",
        "CONFIG_TARGET_zte=y",
        "CONFIG_TARGET_zte_zx279133=y",
        # 所有设备共用同一个内核，保证 vermagic 唯一；只有未指定机型子集时
        # 才默认启用全部 profile，否则 DEVICES_INPUT 会被 TARGET_ALL_PROFILES
        # 的默认值反向覆盖，仍然构建全部机型。
        "CONFIG_TARGET_MULTI_PROFILE=y",
    ]
    if not wanted:
        lines.append("CONFIG_TARGET_ALL_PROFILES=y")
    lines += [
        # 每台设备使用独立 rootfs，各自只装自己的 DEVICE_PACKAGES
        "CONFIG_TARGET_PER_DEVICE_ROOTFS=y",
        "CONFIG_TARGET_ROOTFS_SQUASHFS=y",
        "CONFIG_TARGET_ROOTFS_INITRAMFS=y",
        "CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y",
        # 固件版本：设备上显示为 "ZWRT Weekly <YYYYMMDD> <短哈希>"。
        # include/version.mk 把 %D/%V 替换进 /etc/openwrt_release、
        # /usr/lib/os-release、/etc/openwrt_version 与 /etc/banner。
        #
        # 拆成 DIST + NUMBER 两段，是为了同时满足两个约束：
        #   * DISTRIB_DESCRIPTION 是 "%D %V %C"，需要 %D 为 ZWRT、%V 以
        #     Weekly 开头，才能拼出完整的 "ZWRT Weekly ..."
        #   * SR1010 固件头的 H_VERSION 只有 32 字节，而 mkfw 收到的
        #     -v 是 "$(VERSION_DIST) $(VERSION_NUMBER)"，两段加空格必须
        #     短于 32 字节。上游默认 DIST=ImmortalWrt 会把预算吃光。
        #
        # VERSIONOPT 必须显式打开：VERSION_DIST/VERSION_NUMBER 等符号写在
        # package/base-files/image-config.in 的 "if VERSIONOPT" 块内，
        # 而 VERSIONOPT 默认 n，且它自己又依赖 IMAGEOPT（默认也是 n，
        # 见 scripts/package-metadata.pl 的 menuconfig IMAGEOPT）。
        # 只设 CONFIG_VERSION_NUMBER 而不开这两个开关，defconfig 会认为
        # 该符号不可见并把值丢掉，固件静默回落到上游默认的 25.12-SNAPSHOT。
        # 两个都要开，缺一不可（已用 kconfig 实测）。
        "CONFIG_IMAGEOPT=y",
        "CONFIG_VERSIONOPT=y",
        f'CONFIG_VERSION_DIST="{version_dist}"',
        f'CONFIG_VERSION_NUMBER="{version_number}"',
    ]

    # 内核模块默认不全量编出。
    #
    # 曾默认开 CONFIG_ALL_KMODS=y，理由是 kmod 与 vermagic 强绑定、体积小，
    # 用户装包时最常缺的就是某个 kmod。但实测这条路上游缺陷太多：内核 7.3
    # 把若干模块改成内置或拆成多个 .ko，而 ZWRT 的 FILES/DEPENDS 声明没跟上，
    # 全量编会逐个撞到，已发现的有：
    #   - dma-buf：dma-shared-buffer.ko 已并入 dma-buf.o（obj-y 内置）
    #   - libie / libeth：内核拆成 libie_adminq/libie_fwlog、libeth_xdp
    #   - sound-core：snd-compress.ko 因 CONFIG_SOUND 未开而不产出
    #   - iio-bme680、phy-airoha-en8811h、ixgbe：FILES/DEPENDS 不全
    # 这些都不影响固件本身，只在全量编 kmod 时阻断构建。
    #
    # 因此默认只编固件实际需要的 kmod（由 DEVICE_PACKAGES 及依赖决定），
    # 需要完整 kmod 仓库时用 BUILD_ALL_KMODS=1 显式开启。
    if all_kmods:
        lines.append("CONFIG_ALL_KMODS=y")

    if all_packages:
        # 额外编出全量用户态软件包仓库。会拉入 feeds 里上千个包，
        # 其中不少与 ZTE 光猫无关且容易失败，仅在明确需要时开启。
        # 镜像与软件包共用这一份配置，vermagic 才一致。
        lines += [
            "CONFIG_ALL=y",
            "CONFIG_ALL_NONSHARED=y",
        ]

    # 兜底：确保 CRC 模块被编成模块。
    #
    # target/linux/generic/config-7.3 里 CONFIG_CRC_ITU_T 被显式设为 not set。
    # 正常情况下 package-metadata.pl 会因 kmod-lib-crc-itu-t 被 CONFIG_ALL_KMODS
    # 选中而把 .config.override 里对应项提升为 m，这里再加一道显式声明，
    # 避免依赖该机制的隐式行为。
    #
    # 注意：内核 7.3 把 CRC 代码移到了 lib/crc/ 子目录，仅修配置不足以解决问题，
    # 还需 scripts/patches/fix-kernel-7.3-crc-paths.patch 修正 FILES 路径。
    lines += [
        "CONFIG_CRC_ITU_T=m",
    ]

    # 防火墙只保留 nftables 版 firewall4。
    #
    # firewall 与 firewall4 都 PROVIDES:=uci-firewall，而 luci-app-firewall
    # 依赖 uci-firewall。两个包同时进仓库时 apk 解析出两个提供者，版本号
    # 又对不上（firewall 2025-10-03 / firewall4 2025-03-17），镜像打包报：
    #
    #   ERROR: unable to select packages:
    #     firewall-...: conflicts: firewall4-...[uci-firewall=...]
    #
    # OpenWrt 25.x 用的是 nftables，这里显式关闭旧版。
    lines += [
        "# CONFIG_PACKAGE_firewall is not set",
        "CONFIG_PACKAGE_firewall4=y",
    ]

    # 只装 Bootstrap，Aurora 通过 uci-defaults 成为默认主题。
    #
    # luci-theme-design 不再安装：ZWRT 上游把它写死在两处 DEVICE_PACKAGES
    # （pon-onus.mk 的 ZTE_ONU_COMMON_PACKAGES、routers.mk 的
    # ZTE_SR1010_COMMON_PACKAGES），由
    # scripts/patches/remove-luci-theme-design.patch 移除。这里显式写 =n
    # 只是把意图记进 .config，真正的移除靠补丁 —— 单写 =n 会被 defconfig
    # 按 DEVICE_PACKAGES 的依赖重新拉回 =y。
    lines += [
        "CONFIG_PACKAGE_luci-theme-bootstrap=y",
        "# CONFIG_PACKAGE_luci-theme-design is not set",
    ]
    # lucky 一族单独处理：从全局 =y 改成 =m（只编出 .apk），
    # 再按机型 apk add，这样 SR1010 可以不带它们。
    #
    # 为什么不能用「全局 =y + 按机型 -lucky」：luci-app-lucky 的
    # LUCI_DEPENDS 里写死了 +lucky，lucky 是它的硬依赖。打包时
    # apk del lucky 会被依赖检查拒绝，而 include/image.mk 里写的是
    # `-$(apk_target) del ...`，开头的减号把失败静默忽略，构建继续
    # 往下跑、rootfs 里 lucky 还在，最后仍然超槽位。
    #
    # 现在两包都只在包仓库里备好，由 LUCKY_EXCLUDED_DEVICES 决定排除哪些机型。
    lucky_pkgs = {"luci-app-lucky", "lucky"}
    lines += [f"CONFIG_PACKAGE_{p}=m" for p in extras if p in lucky_pkgs]
    lines += [f"CONFIG_PACKAGE_{p}=y" for p in extras if p not in lucky_pkgs]

    # 全机型都装的三个语言包及其本体。
    lines += [f"CONFIG_PACKAGE_{p}=y" for p in GLOBAL_LUCI_APPS]
    lines += [f"CONFIG_PACKAGE_{p}=y" for p in GLOBAL_LUCI_I18N]

    # USB 专属包用 =m：只编出 .apk 进本地包仓库，不进全局 root.orig-<board>。
    # 真正装进哪台设备的镜像由下面的 CONFIG_TARGET_DEVICE_PACKAGES_* 决定。
    lines += [f"CONFIG_PACKAGE_{p}=m" for p in USB_LUCI_PACKAGES]

    # cifs-mount 依赖 kmod-fs-cifs，samba4-server 依赖若干 kmod，这些 kmod
    # 必须编出来才能 apk add 进 USB 机型的镜像。=m 让它们只编译不安装，
    # 是否进镜像同样由机型列表决定。
    # kmod-fs-cifs 的依赖链（fs-smbfs-common、crypto-*、nls-*、dnsresolver 等
    # 共十余个）由 kconfig 自动展开为 m，无需逐个列出。
    lines += [
        "CONFIG_PACKAGE_kmod-fs-cifs=m",
        "CONFIG_PACKAGE_samba4-server=m",
    ]

    lines += [f"CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_{d}=y" for d in devices]

    # 按机型追加包。这里写的是「附加包」字符串，include/image.mk 的
    # DEVICE_EXTRA_PACKAGES 会读它，打包该机型 rootfs 时 apk add
    # （见 include/image.mk 的 mkfs_packages_add）。
    #
    #   USB 机型          → cifs-mount / samba4 一簇
    #   非 LUCKY_EXCLUDED  → lucky 与 luci-app-lucky（两包都只在包仓库里，
    #                       见 lucky_pkgs 处注释）
    per_device: dict[str, list[str]] = {}
    for d in devices:
        if d in USB_DEVICES:
            per_device.setdefault(d, []).extend(USB_LUCI_PACKAGES)
        if d not in LUCKY_EXCLUDED_DEVICES:
            per_device.setdefault(d, []).extend(["luci-app-lucky", "lucky"])
    for d, pkgs in per_device.items():
        lines.append(
            "CONFIG_TARGET_DEVICE_PACKAGES_zte_zx279133_DEVICE_%s=\"%s\""
            % (d, " ".join(pkgs))
        )

    skipped = [d for d in USB_DEVICES if d not in devices]
    if skipped:
        print("未选中、跳过 USB 专属包: %s" % " ".join(skipped))
    if LUCKY_EXCLUDED_DEVICES:
        print("不装 lucky 的机型: %s" % " ".join(LUCKY_EXCLUDED_DEVICES))

    (root / ".config").write_text("\n".join(lines) + "\n", encoding="utf-8")

    github_env = os.environ.get("GITHUB_ENV")
    if github_env:
        with open(github_env, "a", encoding="utf-8") as fh:
            fh.write("ZWRT_DEVICES=%s\n" % " ".join(devices))
            fh.write("ZWRT_DEVICES_ALL=%s\n" % " ".join(found))

    print(f"已选择 {len(devices)} / {len(found)} 个机型: {' '.join(devices)}")
    print(f"固件版本: {version_dist} {version_number}"
          f"（固件头 {len(version_dist) + 1 + len(version_number)} 字节）")
    print("内核模块: %s" % ("全量（CONFIG_ALL_KMODS=y）" if all_kmods
                           else "仅镜像所需及其依赖"))
    print(f"用户态软件包: {'全量（CONFIG_ALL=y）' if all_packages else '仅镜像所需及其依赖'}")
    return 0


def _package_values(cfg_path: pathlib.Path) -> dict[str, str]:
    """读取 .config 中 PACKAGE_ 项的 y/m/n 状态。"""
    cfg: dict[str, str] = {}
    if not cfg_path.exists():
        return cfg
    text = cfg_path.read_text(encoding="utf-8", errors="ignore")
    for line in text.splitlines():
        s = line.strip()
        m = re.match(r"^CONFIG_PACKAGE_([A-Za-z0-9_.+-]+)=([ym])$", s)
        if m:
            cfg[m.group(1)] = m.group(2)
            continue
        m = re.match(r"^# CONFIG_PACKAGE_([A-Za-z0-9_.+-]+) is not set$", s)
        if m:
            cfg[m.group(1)] = "n"
    return cfg


def find_orphan_suboptions(cfg_path: pathlib.Path) -> set[str]:
    """返回仍为 y 且本体明确未选中的 _INCLUDE_ 子选项。"""
    cfg = _package_values(cfg_path)
    return {
        name for name, val in cfg.items()
        if val == "y" and "_INCLUDE_" in name
        and cfg.get(name.split("_INCLUDE_")[0]) == "n"
    }


def prune_orphan_suboptions(cfg_path: pathlib.Path) -> int:
    """关闭「本体未选、子选项却为 y」的孤立配置项。

    feeds 里若干包把子选项写成 default y（passwall 的 Xray 在 aarch64 上默认
    开启，rclone 的 webui 也是 default y）。本体包没被选中时这些子选项仍会
    在 defconfig 后出现在 .config 里，虽然不产出任何包，但会让配置审查时
    误以为装了对应功能。

    只处理 _INCLUDE_ 这类明确的子选项后缀：这类名字的归属本体就是前缀，
    判定可靠。像 knot-resolver_dnstap 这种是上游源码的编译开关（default y
    且不依赖本体包），关掉会改变源码编译行为，不能当孤立项处理。

    必须在 make defconfig 之后调用 —— 孤立项正是 defconfig 展开时才出现的。
    """
    orphans = find_orphan_suboptions(cfg_path)
    if not orphans:
        return 0

    text = cfg_path.read_text(encoding="utf-8", errors="ignore")
    out = []
    for line in text.splitlines():
        m = re.match(r"^CONFIG_PACKAGE_([A-Za-z0-9_.+-]+)=y$", line.strip())
        if m and m.group(1) in orphans:
            out.append(f"# CONFIG_PACKAGE_{m.group(1)} is not set")
        else:
            out.append(line)
    cfg_path.write_text("\n".join(out) + "\n", encoding="utf-8")

    print("已关闭 %d 个孤立子选项: %s"
          % (len(orphans), " ".join(sorted(orphans))))
    return len(orphans)


if __name__ == "__main__":
    sys.exit(main())

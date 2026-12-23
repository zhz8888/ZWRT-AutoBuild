#!/usr/bin/env python3
"""生成 ZWRT 编译用的 .config，并把选中的机型写入 GITHUB_ENV。

用法: gen-config.py <ZWRT 源码目录>

镜像与软件包必须在同一次构建中产出：kmod 包依赖
kernel (=<版本>~<vermagic>-r<发布号>)，而 vermagic 是内核配置的 md5。
若分开构建且一边开了 CONFIG_ALL_KMODS、另一边没开，两者 vermagic 不同，
软件包将无法安装到镜像上。因此这里只生成一份统一配置。

编译范围按用途分两层，不追求「全量」：
  - 内核模块：默认只编固件实际需要的（由 DEVICE_PACKAGES 及依赖决定）。
    上游 next（v4.0）已修复 master 时代内核 7.3 的 FILES/DEPENDS 缺陷；
    仍可用 BUILD_ALL_KMODS=1 额外编出全量内核模块仓库。
  - 用户态软件包：只编镜像实际用到的（DEVICE_PACKAGES + EXTRA_PACKAGES
    及其依赖），不开 CONFIG_ALL。
    CONFIG_ALL 会把 feeds 里上千个包全部拉进来，其中 rust、net-tools、
    softethervpn、atm-* 等与 ZTE 光猫无关，还会因工具链版本、缺依赖
    等原因大批失败，既拖长构建又让日志淹没在噪声里。

环境变量:
  ZWRT_TARGET         本次构建的 target/subtarget（zte/zx279133 或 zx279131/generic）
  EXTRA_PACKAGES      每台设备额外追加的软件包（空格分隔）
  DEVICES_INPUT       手动指定的机型子集（空格分隔，留空表示全部）
  BUILD_ALL_PACKAGES  1 表示额外编出全量用户态软件包仓库（CONFIG_ALL）
  BUILD_ALL_KMODS     1 表示全量编出内核模块（CONFIG_ALL_KMODS）
  ZWRT_SHA_SHORT      本次构建的 ZWRT 提交短哈希（resolve-commit.sh 产出）
  BUILD_DATE          固件版本里的构建日期，格式 YYYYMMDD（北京时间）
  GITHUB_ENV          GitHub Actions 环境文件，用于输出 ZWRT_DEVICES

ZWRT v4.0 的 next 主线有两个互相独立的 target（Kconfig 的 target 是单选，
同一个 .config 不能同时启用两个），因此每次只生成一个 target 的配置：
  * zte/zx279133     ZX279133 / ZX279132 系（32 款）
  * zx279131/generic ZX279131 系（上游当前 4 款；ruijie_t60g 暂时停建，只构建其余 3 款）
工作流用 gen-config.py --matrix <源码目录> 得到需要构建的目标列表，再对每个
目标分别调用本脚本（环境变量 ZWRT_TARGET）。
"""

import os
import pathlib
import re
import sys
import json
from datetime import datetime, timedelta, timezone

# 上游 next（ZWRT v4.0）的两个 target/subtarget。target 选择在 Kconfig 里是
# 单选（choice），不能写在同一份 .config 里同时启用；每个目标单独构建。
TARGETS = ("zte/zx279133", "zx279131/generic")
DEFAULT_TARGET = TARGETS[0]
# 固件版本里的版本号段（CONFIG_VERSION_NUMBER 的前缀）。上游 next 主线即
# ZWRT v4.0；格式为 "v4.0 <YYYYMMDD> <7 位短哈希>"。
RELEASE_VERSION = "v4.0"

# 暂时停建的机型（不再进入构建矩阵与 .config）。
# 键为上游 image/**/*.mk 中 TARGET_DEVICES 的 slug，值为停建原因与恢复条件。
# ruijie_t60g：上游当前仍是原厂 NAND 分区，可写区域只有 28 MiB kernel0 固件槽位
# 与 4 MiB persist 配置区，rootfs 放不下；待上游放开其他分区后删条目恢复。
DISABLED_DEVICES = {
    "ruijie_t60g": "NAND 可写固件槽位仅 28 MiB kernel0（另有 4 MiB persist 仅存配置），rootfs 超出可用空间；待上游放开其他分区后恢复构建",
}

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
# 依赖 libwebsockets-full，它与 libwebsockets-openssl 互斥；mosquitto-ssl
# 的 MOSQUITTO_LWS 实际是 default y，被选中时会通过 select 拉入 openssl
# 变体。默认配置不选 mosquitto-ssl，全量模式（CONFIG_ALL）下由下方显式
# 关闭 MOSQUITTO_LWS 与 libwebsockets-openssl，避免冲突。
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

# 带 USB 接口的机型（判定依据：上游 next 的板级 DTS 注释、USB 控制器状态与 LED）。
# 上游 next 的 30 款 zte/zx279133 机型里只有 cmdc_dcmg150、zte_f7005tv3、
# zte_f7015tv3 没有可用的 USB 口；其余 27 款（含 next 新启用的 zte_g7715v5）
# 都带 USB。zx279131/generic 的 ruijie_t60g 没有 USB。
# 新增带 USB 接口的机型必须同步本列表，否则不会自动追加 cifs/samba 包。
USB_DEVICES = [
    "cmcc_fxm6000",
    "cmdc_hx5-9salite",
    "skyworth_sk-d840n",
    "skyworth_sk-d841n",
    "skyworth_sk-d847n",
    "skyworth_sk-d849n-cu",
    "star_sg651h",
    "star_sg659hz",
    "zte_f7015mv3",
    "zte_f7015uv3b",
    "zte_f7615mv3",
    "zte_f7615mv30",
    "zte_f7615uv3b",
    "zte_g100s-17n3",
    "zte_g7606v6",
    "zte_g7611v2",
    "zte_g7615a",
    "zte_g7615av5",
    "zte_g7615v2",
    "zte_g7715v5",
    "zte_hx5_fm1pro",
    "zte_zxslc-sr7420",
    "star_sg350h",
    "zte_f7005mv3",
    "zte_g7615",
    "zte_zxslc-sr1010",
    "zte_zxslc-sr1010-max",
]

# ---------------------------------------------------------------------------
# 仅光口 / 光猫机型安装的 ZTE IPTV 套件。
#
# SR1010、SR1010 Max 与 SR7420 是无光口的纯路由器，不应携带 IPTV 套件。
# IPTV 相关包必须先用 =m 只编出 .apk，再由 per-device 列表 apk add：
#   * =y 会进入所有机型共用的 root.orig-<board>，纯路由器也会被打进镜像；
#   * luci-app-zte-iptv 的 LUCI_DEPENDS 依赖 zte-iptv-omcproxy 与 zte-iptv-msd，
#     中文语言包则依赖 luci-app-zte-iptv，因此把整组都显式标为 =m。
#
# 新增无光口纯路由器时必须同步 IPTV_EXCLUDED_DEVICES；其余已选机型（含恢复后的
# zx279131/generic 光口机型）默认按光口机型处理。ruijie_t60g 暂时停建，不进入包列表。
# ---------------------------------------------------------------------------
IPTV_LUCI_PACKAGES = [
    "luci-app-zte-iptv",
    "luci-i18n-zte-iptv-zh-cn",
]

IPTV_RUNTIME_PACKAGES = [
    "zte-iptv-msd",
    "zte-iptv-omcproxy",
]

IPTV_BUILD_PACKAGES = IPTV_LUCI_PACKAGES + IPTV_RUNTIME_PACKAGES

IPTV_EXCLUDED_DEVICES = [
    "zte_zxslc-sr1010",
    "zte_zxslc-sr1010-max",
    "zte_zxslc-sr7420",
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
# 排除的是 rootfs 塞进固定固件槽位、放不下 13.6 MB 静态 lucky 的机型：
#   * zte_zxslc-sr1010 —— sr1010-firmware 走 sr1010-mkfw.py，
#     SLOT_SIZE = 0x2900000（41 MiB），扣掉 8 个坏块预留后上限 0x27e0000
#     （39.88 MiB）。lucky 是静态链接的 aarch64 单文件，xz -9e 压缩后体积
#     不变，在 squashfs 里占 13.6 MB（实测含它 23.37 MB、不含 9.73 MB）。
#   * zte_zxslc-sr7420 —— 上游 next 新增，sr7420-mkfw.py 的根文件系统区也是
#     固定槽位（HEADER_OFS - FS_OFS = 51.875 MiB），与 SR1010 同类，先按
#     同样口径排除，留足余量。
#   其余已选机型（含 SR1010-Max）都走 sysupgrade-tar，rootfs 落在 UBI 卷
#   （106 MiB 或更大），不受这个槽位限制。
#   ruijie_t60g 当前被上游改为写固定 kernel0 槽位的 sysupgrade.bin，
#   空间不足，已在 DISABLED_DEVICES 暂时停建，不在本名单与构建矩阵内；
#   恢复时须按届时的槽位与实测占用重新评估 lucky。
LUCKY_EXCLUDED_DEVICES = [
    "zte_zxslc-sr1010",
    "zte_zxslc-sr7420",
]


def _devices_in_image_dir(root: pathlib.Path, target: str) -> list[str]:
    """扫描一个 target 的 image/**/*.mk，收集该目标的机型 slug（保持出现顺序）。"""
    board, subtarget = target.split("/", 1)
    image_dir = root / "target/linux" / board / "image"
    found: list[str] = []
    if not image_dir.is_dir():
        return found
    for mk in sorted(image_dir.rglob("*.mk")):
        if mk.name == "Makefile":
            continue
        text = mk.read_text(encoding="utf-8", errors="ignore")
        for m in re.finditer(r"^\s*TARGET_DEVICES\s*\+=\s*(.+)$", text, re.M):
            for dev in m.group(1).split():
                if dev not in found:
                    found.append(dev)
    return found


def discover_devices(root: pathlib.Path, target: str | None = None) -> list[str]:
    """收集可构建的机型 slug；target 为 None 时汇总所有目标。

    上游 next 目前仍是 zte/zx279133 与 zx279131/generic 两个 target。
    列在 DISABLED_DEVICES 中的机型会被过滤掉，不进入矩阵、配置与包列表。
    """
    targets = (target,) if target else TARGETS
    found: list[str] = []
    for t in targets:
        for dev in _devices_in_image_dir(root, t):
            if dev in DISABLED_DEVICES:
                continue
            if dev not in found:
                found.append(dev)
    return found


def _unknown_devices_message(slugs: list[str]) -> str:
    """区分“暂时停建”和真正未知的 slug，避免把停建误报成拼写错误。"""
    disabled = [d for d in slugs if d in DISABLED_DEVICES]
    unknown = [d for d in slugs if d not in DISABLED_DEVICES]
    parts: list[str] = []
    if disabled:
        parts.append("机型已暂时停建、不进入构建：" +
                     "；".join(f"{d}（{DISABLED_DEVICES[d]}）" for d in disabled))
    if unknown:
        parts.append("未知的机型 slug：" + " ".join(unknown))
    return "；".join(parts)


def resolve_target_from_env() -> str | None:
    target = os.environ.get("ZWRT_TARGET", "").strip() or DEFAULT_TARGET
    if target not in TARGETS:
        print(f"错误：ZWRT_TARGET={target!r} 不是受支持的 target（可选：{' / '.join(TARGETS)}）",
              file=sys.stderr)
        return None
    return target


def build_matrix_entries(root: pathlib.Path, wanted: list[str]) -> list[dict[str, str]]:
    """给 GitHub Actions matrix 返回需要构建的 target 列表（按 DEVICES_INPUT 收窄）。"""
    all_devices: dict[str, list[str]] = {t: discover_devices(root, t) for t in TARGETS}
    known = {d for ds in all_devices.values() for d in ds}
    unknown = [d for d in wanted if d not in known]
    if unknown:
        raise ValueError(_unknown_devices_message(unknown))
    entries = []
    for t in TARGETS:
        # 整个 target 只剩暂时停建的机型时（例如未来只剩 T60G），不再为它排队构建。
        if not all_devices[t]:
            continue
        if wanted and not (set(wanted) & set(all_devices[t])):
            continue
        board, subtarget = t.split("/", 1)
        entries.append({"target": t, "id": t.replace("/", "-"),
                        "board": board, "subtarget": subtarget})
    return entries


def build_version() -> tuple[str, str] | None:
    """拼出写进固件的版本信息，返回 (VERSION_DIST, VERSION_NUMBER)。

    为什么拆成两段：SR1010 固件头只有 32 字节，而 mkfw 收到的 -v 参数是
    "$(VERSION_DIST) $(VERSION_NUMBER)"（见 target/linux/zte/image/Makefile），
    两段加空格合起来必须短于 32 字节。

    上游默认 VERSION_DIST=ImmortalWrt（12 字节），若 VERSION_NUMBER 再写
    "ZWRT v4.0 <日期> <哈希>"，合起来 40 字节，打包 SR1010 镜像时
    sr1010-mkfw.py 的 put_str() 直接 sys.exit("value too long")，
    而顶层 make 只打一句 "ERROR: target/linux failed to build."，极难定位。

    因此把 VERSION_DIST 设为 "ZWRT"，VERSION_NUMBER 只放
    "v4.0 <YYYYMMDD> <7位哈希>"（上游 next 主线为 ZWRT v4.0）。
    设备上的 DISTRIB_DESCRIPTION 是 "%D %V %C"，正好拼出
    "ZWRT v4.0 20261221 44bd614"，而固件头只占 26 字节。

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
    number = f"{RELEASE_VERSION} {build_date} {short[:7]}"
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

    if len(sys.argv) == 3 and sys.argv[1] == "--matrix":
        root = pathlib.Path(sys.argv[2]).resolve()
        wanted = os.environ.get("DEVICES_INPUT", "").split()
        try:
            entries = build_matrix_entries(root, wanted)
        except ValueError as exc:
            print(f"错误：{exc}", file=sys.stderr)
            return 1
        if not entries:
            print("错误：DEVICES_INPUT 没有匹配到任何 target 的机型", file=sys.stderr)
            return 1
        payload = json.dumps({"include": entries}, separators=(",", ":"), ensure_ascii=False)
        print(payload)
        github_output = os.environ.get("GITHUB_OUTPUT")
        if github_output:
            with open(github_output, "a", encoding="utf-8") as fh:
                fh.write("matrix=" + payload + "\n")
        return 0

    if len(sys.argv) != 2:
        print("用法: gen-config.py <ZWRT 源码目录>\n"
              "      gen-config.py --prune <ZWRT 源码目录>\n"
              "      gen-config.py --count-orphans <ZWRT 源码目录>\n"
              "      gen-config.py --matrix <ZWRT 源码目录>", file=sys.stderr)
        return 2

    root = pathlib.Path(sys.argv[1]).resolve()
    extras = os.environ.get("EXTRA_PACKAGES", "").split()
    wanted = os.environ.get("DEVICES_INPUT", "").split()
    target = resolve_target_from_env()
    if target is None:
        return 1
    target_conf = target.replace("/", "_")
    # 默认不编全量用户态包：与工作流的 build_packages 默认值保持一致。
    # 只有明确传入 1 / true 才开启，其余（0 / false / 空）一律关闭。
    all_packages = os.environ.get("BUILD_ALL_PACKAGES", "").strip().lower() in ("1", "true")
    # 内核模块默认只编固件需要的；全量编由 BUILD_ALL_KMODS 显式开启，
    # 详见下方 CONFIG_ALL_KMODS 处的注释。
    all_kmods = os.environ.get("BUILD_ALL_KMODS", "").strip().lower() in ("1", "true")

    version = build_version()
    if version is None:
        return 1
    version_dist, version_number = version

    all_found = discover_devices(root)
    raw_found = _devices_in_image_dir(root, target)
    disabled_here = [d for d in raw_found if d in DISABLED_DEVICES]
    found = discover_devices(root, target)
    if not found:
        paused = "、".join(f"{d}（{DISABLED_DEVICES[d]}）" for d in disabled_here)
        detail = f"；暂时停建：{paused}" if paused else ""
        print(f"错误：在 target/linux/{target}/image 下没有找到任何可构建机型{detail}", file=sys.stderr)
        return 1

    # 手动输入只能收窄范围，不能引入仓库里不存在的机型，也不能跨 target：
    # OpenWrt 的 TARGET 是 Kconfig 单选，一个 .config 只能构建一个 target。
    if wanted:
        unknown = [d for d in wanted if d not in all_found]
        if unknown:
            print(f"错误：{_unknown_devices_message(unknown)}", file=sys.stderr)
            return 1
        other = [d for d in wanted if d not in found]
        if other:
            print(f"错误：机型 {' '.join(other)} 不属于 ZWRT_TARGET={target}；"
                  "工作流会用 gen-config.py --matrix 为每个 target 分别生成配置", file=sys.stderr)
            return 1
        devices = wanted
    else:
        devices = found

    board, subtarget = target.split("/", 1)
    lines = [
        "# 由 .github/workflows/zwrt-autobuild.yml 自动生成",
        f"CONFIG_TARGET_{board}=y",
        f"CONFIG_TARGET_{board}_{subtarget}=y",
        # 同一 target 内的设备共用同一个内核，保证 vermagic 一致；只有未指定
        # 机型子集时才默认启用全部 profile，否则 DEVICES_INPUT 会被
        # TARGET_ALL_PROFILES 的默认值反向覆盖，仍然构建全部机型。
        # 有暂时停建机型的 target 不写 ALL_PROFILES，改由下方逐机型显式 =y/not set，
        # 避免 Kconfig 的 default y if TARGET_ALL_PROFILES 把停建机型重新拉回来。
        "CONFIG_TARGET_MULTI_PROFILE=y",
    ]
    if not wanted and not disabled_here:
        lines.append("CONFIG_TARGET_ALL_PROFILES=y")
    lines += [
        # 每台设备使用独立 rootfs，各自只装自己的 DEVICE_PACKAGES
        "CONFIG_TARGET_PER_DEVICE_ROOTFS=y",
        "CONFIG_TARGET_ROOTFS_SQUASHFS=y",
        "CONFIG_TARGET_ROOTFS_INITRAMFS=y",
        "CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y",
        # 固件版本：设备上显示为 "ZWRT v4.0 <YYYYMMDD> <短哈希>"。
        # include/version.mk 把 %D/%V 替换进 /etc/openwrt_release、
        # /usr/lib/os-release、/etc/openwrt_version 与 /etc/banner。
        #
        # 拆成 DIST + NUMBER 两段，是为了同时满足两个约束：
        #   * DISTRIB_DESCRIPTION 是 "%D %V %C"，需要 %D 为 ZWRT、%V 以
        #     v4.0 开头，才能拼出完整的 "ZWRT v4.0 ..."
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
    # master 时代内核 7.3 的 FILES/DEPENDS 缺陷曾让 CONFIG_ALL_KMODS 默认
    # 不可用；上游 next（v4.0）已在 kmod 定义里修了这些路径与依赖，但全量
    # 编仍会拉入大量与本仓库固件无关的内核模块，拖长构建。因此默认只编
    # 固件实际需要的 kmod（由 DEVICE_PACKAGES 及依赖决定），需要完整
    # kmod 仓库时用 BUILD_ALL_KMODS=1 显式开启。
    if all_kmods:
        lines.append("CONFIG_ALL_KMODS=y")

    if all_packages:
        # 额外编出全量用户态软件包仓库。会拉入 feeds 里上千个包，
        # 其中不少与 ZTE 光猫无关且容易失败，仅在明确需要时开启。
        # 镜像与软件包共用这一份配置，vermagic 才一致。
        #
        # CONFIG_ALL 会把所有普通包默认设为 m，其中两个互斥变体必须显式关掉，
        # 否则 validate-config.sh 会拦截，且会破坏镜像的 nftables / ttyd 体系：
        #   * miniupnpd-iptables 与 miniupnpd-nftables 都 PROVIDES:=miniupnpd，
        #     本仓库只用 firewall4 + miniupnpd-nftables；
        #   * libwebsockets-openssl 与 ttyd 依赖的 libwebsockets-full 互斥，
        #     而 mosquitto-ssl 的 MOSQUITTO_LWS（default y）会通过 select
        #     把 openssl 变体重新拉回来。
        # 显式 not set 在 Kconfig 里优先于 ALL 的 default m，三项保持 n 后
        # 全量仓库不包含这些冲突变体。
        lines += [
            "CONFIG_ALL=y",
            "CONFIG_ALL_NONSHARED=y",
            "# CONFIG_PACKAGE_miniupnpd-iptables is not set",
            "# CONFIG_PACKAGE_libwebsockets-openssl is not set",
            "# CONFIG_MOSQUITTO_LWS is not set",
        ]

    # 兜底：确保 CRC 模块被编成模块。
    #
    # target/linux/generic/config-7.3 里 CONFIG_CRC_ITU_T 被显式设为 not set。
    # 正常情况下 package-metadata.pl 会因 kmod-lib-crc-itu-t 被 CONFIG_ALL_KMODS
    # 选中而把 .config.override 里对应项提升为 m，这里再加一道显式声明，
    # 避免依赖该机制的隐式行为。上游 next 的 lib.mk 已按 kernel_patchver_ge
    # 处理 7.3 的 lib/crc 目录，不再需要额外的路径补丁。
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
    # luci-theme-design 不再安装：ZWRT next 把它写死在三处 DEVICE_PACKAGES
    # （pon-onus.mk 的 ZTE_ONU_COMMON_PACKAGES、routers.mk 的
    # ZTE_SR1010_COMMON_PACKAGES、zx279131-onu.mk 的 ZX279131_ONU_COMMON_PACKAGES），由
    # scripts/patches/remove-luci-theme-design.patch 移除。这里显式写 =n
    # 只是把意图记进 .config，真正的移除靠补丁 —— 单写 =n 会被 defconfig
    # 按 DEVICE_PACKAGES 的依赖重新拉回 =y。
    lines += [
        "CONFIG_PACKAGE_luci-theme-bootstrap=y",
        "# CONFIG_PACKAGE_luci-theme-design is not set",
    ]
    # lucky 与 IPTV 套件单独处理：从全局 =y 改成 =m（只编出 .apk），
    # 再按机型 apk add，这样 SR1010 可以不带 lucky，三款纯路由器也不带 IPTV。
    #
    # 为什么不能用「全局 =y + 按机型 -lucky」：luci-app-lucky 的
    # LUCI_DEPENDS 里写死了 +lucky，lucky 是它的硬依赖。打包时
    # apk del lucky 会被依赖检查拒绝，而 include/image.mk 里写的是
    # `-$(apk_target) del ...`，开头的减号把失败静默忽略，构建继续
    # 往下跑、rootfs 里 lucky 还在，最后仍然超槽位。
    #
    # 现在 lucky 两包只在包仓库里备好，由 LUCKY_EXCLUDED_DEVICES 决定排除哪些机型。
    # IPTV 同理：即便调用方仍把相关包写进 EXTRA_PACKAGES，也只能是 =m，绝不能 =y。
    lucky_pkgs = {"luci-app-lucky", "lucky"}
    module_pkgs = lucky_pkgs | set(IPTV_BUILD_PACKAGES)
    lines += [f"CONFIG_PACKAGE_{p}=m" for p in extras if p in module_pkgs]
    lines += [f"CONFIG_PACKAGE_{p}=y" for p in extras if p not in module_pkgs]
    # IPTV 四包始终显式编成模块；若旧调用方仍传进 EXTRA_PACKAGES，上面已输出 =m，
    # 这里按名单去重，避免同一符号出现两次。
    lines += [f"CONFIG_PACKAGE_{p}=m" for p in IPTV_BUILD_PACKAGES if p not in extras]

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

    # 在 CONFIG_TARGET_MULTI_PROFILE 下，include/image.mk 用
    # CONFIG_TARGET_DEVICE_<board>_<subtarget>_DEVICE_<slug> 判断是否构建该机型；
    # CONFIG_TARGET_DEVICE_PACKAGES_<board>_<subtarget>_DEVICE_<slug> 则依赖它。
    # 两个 target 使用同一规则，不能写成 CONFIG_TARGET_<board>_<subtarget>_DEVICE_<slug>
    # （那是 Kconfig 生成的非 multi-profile 旧符号，defconfig 不会选中实际 profile）。
    # 暂时停建的机型即便仍被上游 TARGET_DEVICES 导出，也必须显式关闭；放到最后
    # 紧挨着选中机型的 =y，方便核对 .config 里不会出现停建机型的启用开关。
    lines += [f"# CONFIG_TARGET_DEVICE_{target_conf}_DEVICE_{d} is not set" for d in disabled_here]
    lines += [f"CONFIG_TARGET_DEVICE_{target_conf}_DEVICE_{d}=y" for d in devices]

    # 按机型追加包。这里写的是「附加包」字符串，include/image.mk 的
    # DEVICE_EXTRA_PACKAGES 会读它，打包该机型 rootfs 时 apk add
    # （见 include/image.mk 的 mkfs_packages_add）。
    #
    #   USB 机型            → cifs-mount / samba4 一簇
    #   非 IPTV_EXCLUDED    → luci-app-zte-iptv 及其中文语言包（仅光口机型；
    #                         msd/omcproxy 依赖由 apk 从本地仓库自动补齐）
    #   非 LUCKY_EXCLUDED   → lucky 与 luci-app-lucky（两包都只在包仓库里，
    #                          见 lucky_pkgs 处注释）
    per_device: dict[str, list[str]] = {}
    for d in devices:
        if d in USB_DEVICES:
            per_device.setdefault(d, []).extend(USB_LUCI_PACKAGES)
        if d not in IPTV_EXCLUDED_DEVICES:
            per_device.setdefault(d, []).extend(IPTV_LUCI_PACKAGES)
        if d not in LUCKY_EXCLUDED_DEVICES:
            per_device.setdefault(d, []).extend(["luci-app-lucky", "lucky"])
    for d, pkgs in per_device.items():
        lines.append(
            "CONFIG_TARGET_DEVICE_PACKAGES_%s_DEVICE_%s=\"%s\""
            % (target_conf, d, " ".join(pkgs))
        )

    for d in disabled_here:
        print(f"暂时停建机型 {d}: {DISABLED_DEVICES[d]}")
    skipped = [d for d in USB_DEVICES if d not in devices]
    if skipped:
        print("未选中、跳过 USB 专属包: %s" % " ".join(skipped))
    if LUCKY_EXCLUDED_DEVICES:
        print("不装 lucky 的机型: %s" % " ".join(LUCKY_EXCLUDED_DEVICES))
    if IPTV_EXCLUDED_DEVICES:
        print("不装 IPTV 的纯路由器: %s" % " ".join(IPTV_EXCLUDED_DEVICES))

    (root / ".config").write_text("\n".join(lines) + "\n", encoding="utf-8")

    github_env = os.environ.get("GITHUB_ENV")
    if github_env:
        with open(github_env, "a", encoding="utf-8") as fh:
            fh.write("ZWRT_DEVICES=%s\n" % " ".join(devices))
            fh.write("ZWRT_DEVICES_ALL=%s\n" % " ".join(found))
            fh.write("ZWRT_TARGET=%s\n" % target)

    print(f"已选择 {len(devices)} / {len(found)} 个机型（{target}）: {' '.join(devices)}")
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

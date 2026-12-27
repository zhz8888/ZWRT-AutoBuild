#!/usr/bin/env python3
"""生成 ZWRT 编译用的 .config，并把选中的机型写入 GITHUB_ENV。

用法: gen-config.py <ZWRT 源码目录>；另支持 --prune、--count-orphans、--matrix。
"""

import os
import pathlib
import re
import sys
import json
from datetime import datetime, timedelta, timezone

# 受支持的 target/subtarget；Kconfig 的 target 是单选，每个目标单独生成配置。
TARGETS = ("zte/zx279133", "zx279131/generic")
DEFAULT_TARGET = TARGETS[0]
# CONFIG_VERSION_NUMBER 的版本前缀；本仓库写入 "v4.0 <YYYYMMDD> <7位短哈希>"。
RELEASE_VERSION = "v4.0"

# 暂时停建的机型（slug -> 原因与恢复条件），不进入构建矩阵与 .config。
DISABLED_DEVICES = {
    "ruijie_t60g": "NAND 可写固件槽位仅 28 MiB kernel0（另有 4 MiB persist 仅存配置），rootfs 超出可用空间；待上游放开其他分区后恢复构建",
}

# 全机型安装的 LuCI 中文语言包。
GLOBAL_LUCI_I18N = [
    "luci-i18n-diskman-zh-cn",
    "luci-i18n-ramfree-zh-cn",
    "luci-i18n-upnp-zh-cn",
    "luci-i18n-ttyd-zh-cn",
]

# 配套的应用与依赖；ttyd 依赖 libwebsockets-full，miniupnpd 选 nftables 版。
GLOBAL_LUCI_APPS = [
    "luci-app-diskman",
    "luci-app-ramfree",
    "luci-app-upnp",
    "luci-app-ttyd",
    "ttyd",
    "miniupnpd-nftables",
]

# 仅在带 USB 接口的机型上追加的软件包；只编译为 =m，由按机型配置装入镜像。
USB_LUCI_PACKAGES = [
    "luci-app-cifs-mount",
    "luci-i18n-cifs-mount-zh-cn",
    "luci-app-samba4",
    "luci-i18n-samba4-zh-cn",
]

# 带 USB 接口的机型；新增此类机型时需同步本列表。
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

# IPTV 套件默认按机型追加；无光口的纯路由器须列入 IPTV_EXCLUDED_DEVICES。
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

# 不安装 lucky 的机型；lucky 与 luci-app-lucky 的安装按本列表排除。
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
    """收集可构建的机型 slug；target 为 None 时汇总全部目标，并过滤暂时停建的机型。"""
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
    """给 Actions matrix 返回需要构建的 target 列表（按 DEVICES_INPUT 收窄）。"""
    all_devices: dict[str, list[str]] = {t: discover_devices(root, t) for t in TARGETS}
    known = {d for ds in all_devices.values() for d in ds}
    unknown = [d for d in wanted if d not in known]
    if unknown:
        raise ValueError(_unknown_devices_message(unknown))
    entries = []
    for t in TARGETS:
        # 没有可构建机型的 target 不进入构建矩阵。
        if not all_devices[t]:
            continue
        if wanted and not (set(wanted) & set(all_devices[t])):
            continue
        board, subtarget = t.split("/", 1)
        entries.append({"target": t, "id": t.replace("/", "-"),
                        "board": board, "subtarget": subtarget})
    return entries


def build_version() -> tuple[str, str] | None:
    """校验版本输入并返回 (VERSION_DIST, VERSION_NUMBER)，拼合后的版本串需适配 SR1010 固件头。"""
    build_date = os.environ.get("BUILD_DATE", "").strip()
    if not build_date:
        # 未提供 BUILD_DATE 时按北京时间取当天。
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
    # defconfig 后由 validate-config.sh 调用：清理或统计此时才展开的孤立子选项。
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

    # DEVICES_INPUT 只能收窄当前 target 的机型范围，不能引入未知或跨 target 机型。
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
        "# 由 .gitea/workflows/zwrt-autobuild.yml 自动生成",
        f"CONFIG_TARGET_{board}=y",
        f"CONFIG_TARGET_{board}_{subtarget}=y",
        # 仅未指定机型且无停建机型时启用 ALL_PROFILES，避免覆盖子集或拉回停建机型。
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
        # 文件名只保留 VERSION_NUMBER 里的一段短哈希：显式让版本号参与固件、SDK、
        # ImageBuilder 与工具链文件名，并关闭上游 VERSION_CODE_FILENAMES，避免
        # 浅克隆下 REVISION 的 r0-<同一哈希> 再次追加。系统主显示去重见
        # scripts/patches/fix-version-display-duplicate-hash.patch。
        # VERSIONOPT 依赖 IMAGEOPT，缺一会被 defconfig 丢弃。
        "CONFIG_IMAGEOPT=y",
        "CONFIG_VERSIONOPT=y",
        f'CONFIG_VERSION_DIST="{version_dist}"',
        f'CONFIG_VERSION_NUMBER="{version_number}"',
        "CONFIG_VERSION_FILENAMES=y",
        "# CONFIG_VERSION_CODE_FILENAMES is not set",
    ]

    # 始终全量构建并打包 SDK、ImageBuilder 与工具链。
    # 显式 not set 优先于 CONFIG_ALL 的默认值，用于禁用冲突变体。
    lines += [
        "CONFIG_ALL=y",
        "CONFIG_ALL_NONSHARED=y",
        "CONFIG_ALL_KMODS=y",
        "CONFIG_SDK=y",
        "CONFIG_IB=y",
        "CONFIG_MAKE_TOOLCHAIN=y",
        "# CONFIG_PACKAGE_miniupnpd-iptables is not set",
        "# CONFIG_PACKAGE_libwebsockets-openssl is not set",
        "# CONFIG_MOSQUITTO_LWS is not set",
    ]

    # 显式编出 CRC_ITU_T 模块，避免依赖 package-metadata.pl 的隐式提升。
    lines += [
        "CONFIG_CRC_ITU_T=m",
    ]

    # 只保留 nftables 版 firewall4，旧版 firewall 会与它冲突。
    lines += [
        "# CONFIG_PACKAGE_firewall is not set",
        "CONFIG_PACKAGE_firewall4=y",
    ]

    # 保留 Bootstrap；design 的移除依赖补丁，单写 not set 会被 defconfig 拉回。
    lines += [
        "CONFIG_PACKAGE_luci-theme-bootstrap=y",
        "# CONFIG_PACKAGE_luci-theme-design is not set",
    ]
    # EXTRA_PACKAGES 中的 lucky 与 IPTV 套件只写 =m；=y 会进入所有机型共用的 rootfs。
    lucky_pkgs = {"luci-app-lucky", "lucky"}
    module_pkgs = lucky_pkgs | set(IPTV_BUILD_PACKAGES)
    lines += [f"CONFIG_PACKAGE_{p}=m" for p in extras if p in module_pkgs]
    lines += [f"CONFIG_PACKAGE_{p}=y" for p in extras if p not in module_pkgs]
    # IPTV 四包始终编为 =m；已在 EXTRA_PACKAGES 中出现的无需重复输出。
    lines += [f"CONFIG_PACKAGE_{p}=m" for p in IPTV_BUILD_PACKAGES if p not in extras]

    # 全机型都装的 LuCI 中文语言包及其应用与依赖。
    lines += [f"CONFIG_PACKAGE_{p}=y" for p in GLOBAL_LUCI_APPS]
    lines += [f"CONFIG_PACKAGE_{p}=y" for p in GLOBAL_LUCI_I18N]

    # USB 专属包只编为 =m，由下方按机型包配置决定是否装入镜像。
    lines += [f"CONFIG_PACKAGE_{p}=m" for p in USB_LUCI_PACKAGES]

    # samba4-server 与 kmod-fs-cifs 只编译为 =m；kmod-fs-cifs 的依赖链由 kconfig 自动展开。
    lines += [
        "CONFIG_PACKAGE_kmod-fs-cifs=m",
        "CONFIG_PACKAGE_samba4-server=m",
    ]

    # MULTI_PROFILE 下使用带 board/subtarget 的 DEVICE 符号；停建机型紧邻启用项显式关闭。
    lines += [f"# CONFIG_TARGET_DEVICE_{target_conf}_DEVICE_{d} is not set" for d in disabled_here]
    lines += [f"CONFIG_TARGET_DEVICE_{target_conf}_DEVICE_{d}=y" for d in devices]

    # 按机型追加软件包：USB_DEVICES 加 cifs/samba，非 IPTV_EXCLUDED 加 IPTV 界面，
    # 非 LUCKY_EXCLUDED 加 lucky。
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
    print("内核模块: 全量（CONFIG_ALL_KMODS=y）")
    print("用户态软件包: 全量（CONFIG_ALL=y, CONFIG_ALL_NONSHARED=y）")
    print("构建工具: SDK、ImageBuilder、独立工具链（CONFIG_SDK / CONFIG_IB / CONFIG_MAKE_TOOLCHAIN =y）")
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
    """关闭本体未选中但 _INCLUDE_ 子选项仍为 y 的孤立配置（需在 defconfig 之后调用）。"""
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

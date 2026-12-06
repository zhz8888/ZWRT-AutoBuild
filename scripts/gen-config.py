#!/usr/bin/env python3
"""生成 ZWRT 编译用的 .config，并把选中的机型写入 GITHUB_ENV。

用法: gen-config.py <ZWRT 源码目录>

镜像与软件包必须在同一次构建中产出：kmod 包依赖
kernel (=<版本>~<vermagic>-r<发布号>)，而 vermagic 是内核配置的 md5。
若分开构建且一边开了 CONFIG_ALL_KMODS、另一边没开，两者 vermagic 不同，
软件包将无法安装到镜像上。因此这里只生成一份统一配置。

环境变量:
  EXTRA_PACKAGES      每台设备额外追加的软件包（空格分隔）
  DEVICES_INPUT       手动指定的机型子集（空格分隔，留空表示全部）
  BUILD_ALL_PACKAGES  1 表示同时编出全量软件包仓库（CONFIG_ALL）
  GITHUB_ENV          GitHub Actions 环境文件，用于输出 ZWRT_DEVICES
"""

import os
import pathlib
import re
import sys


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


def main() -> int:
    if len(sys.argv) != 2:
        print("用法: gen-config.py <ZWRT 源码目录>", file=sys.stderr)
        return 2

    root = pathlib.Path(sys.argv[1]).resolve()
    extras = os.environ.get("EXTRA_PACKAGES", "").split()
    wanted = os.environ.get("DEVICES_INPUT", "").split()
    all_packages = os.environ.get("BUILD_ALL_PACKAGES", "1") != "0"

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
        # 全部机型参与构建，所有设备共用同一个内核，保证 vermagic 唯一
        "CONFIG_TARGET_MULTI_PROFILE=y",
        "CONFIG_TARGET_ALL_PROFILES=y",
        # 每台设备使用独立 rootfs，各自只装自己的 DEVICE_PACKAGES
        "CONFIG_TARGET_PER_DEVICE_ROOTFS=y",
        "CONFIG_TARGET_ROOTFS_SQUASHFS=y",
        "CONFIG_TARGET_ROOTFS_INITRAMFS=y",
        "CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y",
        "CONFIG_CCACHE=y",
    ]

    if all_packages:
        # 全量软件包：所有用户态包与内核模块都编成 m（进仓库，不装进镜像）。
        # 关键点：镜像与软件包共用这一份配置，vermagic 才一致。
        lines += [
            "CONFIG_ALL=y",
            "CONFIG_ALL_KMODS=y",
            "CONFIG_ALL_NONSHARED=y",
        ]

    # 原版主题保持安装，Aurora 通过 uci-defaults 成为默认主题
    lines += [
        "CONFIG_PACKAGE_luci-theme-bootstrap=y",
        "CONFIG_PACKAGE_luci-theme-design=y",
    ]
    lines += [f"CONFIG_PACKAGE_{p}=y" for p in extras]
    lines += [f"CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_{d}=y" for d in devices]

    (root / ".config").write_text("\n".join(lines) + "\n", encoding="utf-8")

    github_env = os.environ.get("GITHUB_ENV")
    if github_env:
        with open(github_env, "a", encoding="utf-8") as fh:
            fh.write("ZWRT_DEVICES=%s\n" % " ".join(devices))
            fh.write("ZWRT_DEVICES_ALL=%s\n" % " ".join(found))

    print(f"已选择 {len(devices)} / {len(found)} 个机型: {' '.join(devices)}")
    print(f"全量软件包: {'是' if all_packages else '否'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

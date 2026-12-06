# ZWRT AutoBuild

为 [fxfall/ZWRT](https://github.com/fxfall/ZWRT) 提供自动化构建与发布流水线的仓库。

每周自动触发一次，也可手动运行：编译 ZTE **zx279133 / zx279132**（ARM64 Cortex-A53）家族
全部机型的固件镜像，同时产出全量用户态软件包仓库与全量内核模块（kmod）仓库，
并把三者一起发布到 GitHub Release。

## 目录结构

```
.
├── .github/workflows/zwrt-autobuild.yml   # 工作流编排（只负责调用脚本）
├── scripts/                              # 构建逻辑，可脱离 CI 单独运行
│   ├── free-disk.sh                      # 释放运行器磁盘空间
│   ├── install-deps.sh                   # 安装宿主编译依赖
│   ├── prepare-tree.sh                   # 克隆 Aurora 主题、更新安装 feeds
│   ├── aurora-default-theme.sh           # 把 Aurora 设为默认 LuCI 主题
│   ├── gen-config.py                     # 扫描机型、生成 .config
│   ├── validate-config.sh                # 校验配置并执行 defconfig
│   ├── download-sources.sh               # 预下载源码包
│   ├── build.sh                          # make world
│   ├── collect-images.sh                 # 收集固件镜像
│   ├── pack-packages.sh                  # 打包软件包与内核模块仓库
│   ├── compose-release.sh                # 展平产物、生成校验和与说明
│   └── publish-release.sh                # 创建或替换 GitHub Release
├── .gitattributes                        # 锁定 LF 换行
├── LICENSE
└── README.md
```

## 触发方式

| 方式 | 说明 |
| :--- | :--- |
| 定时 | 每周一次。UTC 周一 18:00，即**北京时间周二 02:00** |
| 手动 | `workflow_dispatch`，可指定 ZWRT 引用、机型子集、是否编软件包、发布标签 |

> 定时任务用 `0 18 * * 1`（按星期）而不是 `0 18 */7 * *`（按每月第几天）。
> 后者会随月份重置，跨月时可能只隔 1 天或 3 天，并不是真正的 7 天周期。

### 手动运行参数

| 参数 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `ref` | `master` | 要构建的 ZWRT 分支 / 标签 / 提交 |
| `devices` | 空 | 机型 slug，空格分隔；留空表示构建全部机型 |
| `build_packages` | `true` | 是否同时编出全量软件包与内核模块仓库 |
| `release_tag` | 空 | 发布标签，留空则自动使用 `CI_<北京时间>` |

## 支持的机型

机型清单由 `scripts/gen-config.py` 从 ZWRT 源码树的
`target/linux/zte/image/**/*.mk` 中扫描 `TARGET_DEVICES +=` 自动得出，
**仓库新增机型时无需修改本仓库的任何文件**。当前共 14 款：

| 机型 slug | 定义位置 |
| :--- | :--- |
| `zte_zxslc-sr1010` | `image/routers.mk` |
| `zte_zxslc-sr1010-max` | `image/routers.mk` |
| `star_sg350h` | `image/pon-onus.mk` |
| `cmdc_hx5-9salite` | `image/pon-onus.mk` |
| `zte_f7005mv3` | `image/pon-onus.mk` |
| `zte_g7615` | `image/pon-onus.mk` |
| `zte_g7615av5` | `image/boards/community/` |
| `zte_g7615v2` | `image/boards/community/` |
| `zte_f7015tv3` | `image/boards/community/` |
| `zte_f7015uv3b` | `image/boards/community/` |
| `zte_f7615uv3b` | `image/boards/community/` |
| `skyworth_sk-d840n` | `image/boards/community/` |
| `skyworth_sk-d849n-cu` | `image/boards/community/` |
| `zte_g7715v5` | `image/boards/community/` |

## 额外软件包

在每台设备自身 `DEVICE_PACKAGES` 之上，镜像会追加：

- `luci-app-zte-iptv` —— ZTE 专用 IPTV 管理（二层桥接 / fw4 组播代理 / MSD Hub）
- `luci-app-prism` —— 策略路由与 NPU TUN 直通控制器
- `luci-app-fwupdate` —— 基于 GitHub Releases 的固件在线升级
- `luci-theme-aurora` —— 外部主题，[eamonxg/luci-theme-aurora](https://github.com/eamonxg/luci-theme-aurora)
- `luci-app-aurora-config` —— 外部主题配置界面，[eamonxg/luci-app-aurora-config](https://github.com/eamonxg/luci-app-aurora-config)

`defconfig` 之后会逐个校验这些包没有被依赖裁剪掉，缺失即报错。

### 默认主题

Aurora 被设为默认 LuCI 主题，`luci-theme-bootstrap` 与 `luci-theme-design`
仍照常安装，可在 LuCI 中随时切回。

实现方式：`luci-theme-design` 自带的 `30_luci-theme-design` 会无条件把
`luci.main.mediaurlbase` 指向 `/luci-static/design`。`/etc/uci-defaults`
按文件名字母序执行，因此生成 `zz-99-zwrt-aurora` 覆盖层，保证排在最后执行。

## 为什么镜像与软件包必须一次构建

这是本流水线最关键的设计约束，不是可以随意拆分的两个任务。

kmod 包把内核版本与 vermagic 写进了硬依赖（ZWRT 源码 `include/kernel.mk`）：

```make
EXTRA_DEPENDS:=kernel (=$(LINUX_VERSION)~$(LINUX_VERMAGIC)-r$(LINUX_RELEASE))
```

而 vermagic 是内核 `.config` 的 md5（`include/kernel-defaults.mk`）：

```make
grep '=[ym]' $(LINUX_DIR)/.config.set | LC_ALL=C sort | $(MKHASH) md5 > $(LINUX_DIR)/.vermagic
```

`CONFIG_ALL_KMODS=y` 会让所有 kmod 的 `KCONFIG` 从 `is not set` 变成 `=m`，
进而改变 `.config.set`，**vermagic 随之改变**。

因此若把镜像与软件包拆成两次构建、且一边开 `ALL_KMODS` 另一边没开，
两者 vermagic 不同，`opkg` / `apk` 会直接拒装：

```
satisfy_dependencies_for: Cannot satisfy dependency for package kmod-xxx
```

本仓库的做法是**单次构建、一份 `.config`、同时产出全部产物**，
从根本上保证镜像里的 `kernel` 与 `dist/` 里 kmod 包的 vermagic 一致。

关闭 `build_packages` 时只出镜像、不发布软件包仓库，此时也不存在该问题。

## 产物

Release 中会包含：

| 文件 | 说明 |
| :--- | :--- |
| `*-squashfs-sysupgrade.bin` | 各机型固件镜像 |
| `*-initramfs.itb` | 各机型内存引导镜像 |
| `profiles.json` | 机型元数据 |
| `zwrt-packages-aarch64_cortex-a53-<日期>.tar.gz` | 全量用户态软件包仓库 |
| `zwrt-kmods-<内核版本>-aarch64_cortex-a53-<日期>.tar.gz` | 全量内核模块仓库 |
| `sha256sums.txt` | 上述产物的校验和 |

压缩包内部结构与 OpenWrt 软件源保持一致：

```
zwrt-packages-*.tar.gz
└── aarch64_cortex-a53/
    ├── base/  luci/  packages/  ...   # 各 feed
    └── target/                        # 目标平台专属包

zwrt-kmods-*.tar.gz
└── <内核版本>/
    └── kmod-*.apk
```

## 发布命名

标签与名称均使用**北京时间**（`TZ=Asia/Shanghai`），不依赖运行器时区：

| 项目 | 格式 | 示例 |
| :--- | :--- | :--- |
| 标签 | `CI_<YYYMMDD_HHmmss>` | `CI_20261206_183852` |
| 名称 | `CI <YYYMMDD_HHmmss>` | `CI 20261206_183852` |

手动指定 `release_tag` 时沿用该标签，名称仍按同一时刻的北京时间生成。

## 依赖

工作流使用的 Action 均为支持 **Node.js 24** 运行时的最新稳定大版本：

| Action | 版本 |
| :--- | :--- |
| `actions/checkout` | `v7` |
| `actions/cache` | `v6` |
| `actions/upload-artifact` | `v7` |
| `actions/download-artifact` | `v8` |

> `download-artifact` v8 起，摘要校验失败默认报错而非仅告警，用于保障产物完整性。

## 本地复现

脚本不依赖 CI 环境，可在 Linux 或 WSL 中单独运行。以下命令均在**仓库根目录**执行：

```bash
# 1. 准备源码树（需要 AURORA_THEME_REPO / AURORA_CONFIG_REPO）
git clone --depth 1 https://github.com/fxfall/ZWRT.git zwrt
export AURORA_THEME_REPO=https://github.com/eamonxg/luci-theme-aurora.git
export AURORA_CONFIG_REPO=https://github.com/eamonxg/luci-app-aurora-config.git
bash scripts/prepare-tree.sh zwrt

# 2. 生成配置（EXTRA_PACKAGES / DEVICES_INPUT / BUILD_ALL_PACKAGES 可选）
export EXTRA_PACKAGES="luci-app-zte-iptv luci-app-prism luci-app-fwupdate luci-theme-aurora luci-app-aurora-config"
export BUILD_ALL_PACKAGES=1
python3 scripts/gen-config.py zwrt
bash scripts/validate-config.sh zwrt

# 3. 编译（耗时数小时）
bash scripts/download-sources.sh zwrt
bash scripts/build.sh zwrt build.log

# 4. 收集与打包
bash scripts/collect-images.sh zwrt out/images
bash scripts/pack-packages.sh zwrt dist
```

## 说明

- 仓库只包含流水线编排与构建脚本，**不包含** ZWRT 源码本身；构建时从上游检出。
- 编译在 GitHub 托管的 `ubuntu-latest` 运行器上完成，单次全量构建耗时数小时。
- 未在真机上验证过产物的可刷写性，使用前请自行确认机型与分区方案。

## 许可证

本仓库自身的流水线编排与构建脚本采用 [MIT 许可证](LICENSE)，
Copyright (c) 2026 zhz8888。

构建产物来自 [fxfall/ZWRT](https://github.com/fxfall/ZWRT)，
其内容遵循该项目及其上游（OpenWrt、ImmortalWrt 及各软件包）各自的许可证，
**不在本仓库 MIT 许可的覆盖范围内**。

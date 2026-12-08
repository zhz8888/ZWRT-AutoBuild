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
│   ├── resolve-commit.sh                 # 把 ZWRT 引用固化为提交哈希
│   ├── prepare-tree.sh                   # 克隆外部软件包仓库、更新安装 feeds
│   ├── aurora-default-theme.sh           # 把 Aurora 设为默认 LuCI 主题
│   ├── gen-config.py                     # 扫描机型、生成 .config
│   ├── validate-config.sh                # 校验配置并执行 defconfig
│   ├── download-sources.sh               # 预下载源码包
│   ├── build.sh                          # make world
│   ├── collect-images.sh                 # 收集固件镜像
│   ├── pack-packages.sh                  # 打包软件包与内核模块仓库
│   ├── compose-release.sh                # 展平产物、生成校验和与说明
│   ├── publish-release.sh                # 创建或替换 GitHub Release
│   ├── publish-branch.sh                 # 推送产物到 ci-artifact 分支
│   └── prune-branches.sh                 # 清理历史 ci-artifact 分支
├── docs/
│   └── LOCAL-BUILD.md                    # 本地构建指南（验收标准与故障排查）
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

## 提交哈希固化

编译耗时数小时。若直接用分支名（默认 `master`）检出，期间上游推送新提交会导致：
产物与记录的哈希对不上，同一条工作流两次运行也可能编出不同的代码。

因此构建开始前会先执行 [scripts/resolve-commit.sh](scripts/resolve-commit.sh)，
用 `git ls-remote` 把 `ref` 输入解析成 40 位提交哈希，后续检出与记录一律使用该哈希。

解析支持分支名、附注标签（`^{}` 解引用到提交）、轻量标签与完整哈希；
已是完整哈希时跳过网络查询。解析失败会直接终止工作流，而不是退回分支名。

该哈希会显示在 Release 说明与 `ci-artifact` 分支的 `BUILD-INFO.md` 中。

## 支持的机型

机型清单由 `scripts/gen-config.py` 从 ZWRT 源码树的
`target/linux/zte/image/**/*.mk` 中扫描 `TARGET_DEVICES +=` 自动得出，
**仓库新增机型时无需修改本仓库的任何文件**。当前共 14 款：

| 机型型号 | 机型 slug | 定义位置 |
| :--- | :--- | :--- |
| ZTE ZXSLC SR1010 | `zte_zxslc-sr1010` | `image/routers.mk` |
| ZTE ZXSLC SR1010 Max | `zte_zxslc-sr1010-max` | `image/routers.mk` |
| STAR SG350H | `star_sg350h` | `image/pon-onus.mk` |
| CMDC HX5-9saLite | `cmdc_hx5-9salite` | `image/pon-onus.mk` |
| ZTE ZXHN F7005MV3 | `zte_f7005mv3` | `image/pon-onus.mk` |
| ZTE ZXHN G7615 | `zte_g7615` | `image/pon-onus.mk` |
| ZTE ZXHN G7615AV5 | `zte_g7615av5` | `image/boards/community/` |
| ZTE ZXHN G7615V2 | `zte_g7615v2` | `image/boards/community/` |
| ZTE ZXHN F7015TV3 | `zte_f7015tv3` | `image/boards/community/` |
| ZTE ZXHN F7015UV3b | `zte_f7015uv3b` | `image/boards/community/` |
| ZTE ZXHN F7615UV3b | `zte_f7615uv3b` | `image/boards/community/` |
| Skyworth SK-D840N | `skyworth_sk-d840n` | `image/boards/community/` |
| Skyworth SK-D849N CU | `skyworth_sk-d849n-cu` | `image/boards/community/` |
| ZTE ZXHN G7715V5 | `zte_g7715v5` | `image/boards/community/` |

## 额外软件包

在每台设备自身 `DEVICE_PACKAGES` 之上，镜像会追加：

- `luci-app-zte-iptv` —— ZTE 专用 IPTV 管理（二层桥接 / fw4 组播代理 / MSD Hub）
- `luci-app-prism` —— 策略路由与 NPU TUN 直通控制器
- `luci-app-fwupdate` —— 基于 GitHub Releases 的固件在线升级
- `luci-theme-aurora` —— 外部主题，[eamonxg/luci-theme-aurora](https://github.com/eamonxg/luci-theme-aurora)
- `luci-app-aurora-config` —— 外部主题配置界面，[eamonxg/luci-app-aurora-config](https://github.com/eamonxg/luci-app-aurora-config)
- `luci-app-lucky` —— Lucky 的 LuCI 管理界面，[gdy666/luci-app-lucky](https://github.com/gdy666/luci-app-lucky)
- `lucky` —— Lucky 主程序（端口转发 / DDNS / 反代 / ACME），同一仓库提供

外部仓库由 [scripts/prepare-tree.sh](scripts/prepare-tree.sh) 克隆到 `package/external/`，
包扫描器会递归发现其中的 Makefile，无需手动登记每个包。

`defconfig` 之后会逐个校验这些包没有被依赖裁剪掉，缺失即报错。

### 默认主题

Aurora 被设为默认 LuCI 主题，`luci-theme-bootstrap` 与 `luci-theme-design`
仍照常安装，可在 LuCI 中随时切回。

实现方式：`luci-theme-design` 自带的 `30_luci-theme-design` 会无条件把
`luci.main.mediaurlbase` 指向 `/luci-static/design`。`/etc/uci-defaults`
按文件名字母序执行，因此生成 `zz-99-zwrt-aurora` 覆盖层，保证排在最后执行。

## 产物

产物有两条发布渠道：GitHub Release（固件 + 压缩包）与 `ci-artifact/<北京时间>` 分支（固件 + 原始 `.apk`）。

### GitHub Release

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

### ci-artifact 分支

每次构建会把固件、全量 kmod 与全量 Target 软件包推送到一个新分支，
分支名为 `ci-artifact/<北京时间>`，时间格式 `YYYYMMDD-HHmmss`（如 `ci-artifact/20261207-012000`）。

分支目录**完全对齐 immortalwrt 官方软件仓库**的 `targets/` 布局，可直接作为 feeds 源：

```
targets/zte/zx279133/
├── immortalwrt-zte-zx279133-<机型>-squashfs-sysupgrade.bin
├── immortalwrt-zte-zx279133-<机型>-initramfs.itb
├── profiles.json
├── packages/                                     Target 软件包
│   ├── *.apk
│   ├── packages.adb
│   └── index.json
└── kmods/<内核版本>-<发布号>-<vermagic>/          内核模块
    ├── kmod-*.apk
    ├── packages.adb
    └── index.json
```

每个包目录带两份索引，用途不同：

| 文件 | 格式 | 用途 |
| :--- | :--- | :--- |
| `packages.adb` | apk 原生二进制索引 | 固件里的 apk 直接消费 |
| `index.json` | `{version, architecture, packages:{名: 版本}}` | 自建包服务器快速检索 |

`index.json` 由 ZWRT 自带的 `scripts/make-index-json.py` 从 `packages.adb` 派生，
与 immortalwrt 官方仓库格式一致（version 2，包名已剥离 ABI 版本后缀）。
它**只放在各包目录下，不放在分支根目录** —— 该格式单文件只描述单一架构与单一索引，
而 kmod 还绑定 vermagic，合并成一份会丢失这个关键维度。

`kmods/` 子目录名由内核版本、发布号与 vermagic 三段拼成（如 `7.3.7-1-a1b2c3d4e5f6a7b8`），
与官方一致 —— kmod 只能安装到 vermagic 完全相同的内核上，三段缺一不可。

分支根目录另有 `sha256sums.txt` 与 `BUILD-INFO.md`（记录 ZWRT 引用、内核版本、各目录文件数）。

分支使用独立的 git 历史，不污染 `main`；同一分支名重复推送时强制覆盖。
为控制仓库体积，**只保留最近 4 个** `ci-artifact` 分支，更早的会在每次构建后自动删除。

## 发布命名

标签与名称均使用**北京时间**（`TZ=Asia/Shanghai`），不依赖运行器时区：

| 项目 | 格式 | 示例 |
| :--- | :--- | :--- |
| 标签 | `CI_<YYYMMDD_HHmmss>` | `CI_20261206_183852` |
| 名称 | `CI <YYYMMDD_HHmmss>` | `CI 20261206_183852` |

手动指定 `release_tag` 时沿用该标签，名称仍按同一时刻的北京时间生成。

## 本地复现

脚本不依赖 CI 环境，可在 Linux 或 WSL 中单独运行。完整的步骤、验收标准、
常见故障与增量构建方式见 **[docs/LOCAL-BUILD.md](docs/LOCAL-BUILD.md)**。

以下是最短路径，均在**仓库根目录**执行：

```bash
# 1. 准备源码树（需要 AURORA_THEME_REPO / AURORA_CONFIG_REPO / LUCKY_REPO）
git clone --depth 1 https://github.com/fxfall/ZWRT.git zwrt
export AURORA_THEME_REPO=https://github.com/eamonxg/luci-theme-aurora.git
export AURORA_CONFIG_REPO=https://github.com/eamonxg/luci-app-aurora-config.git
export LUCKY_REPO=https://github.com/gdy666/luci-app-lucky.git
bash scripts/prepare-tree.sh zwrt
bash scripts/aurora-default-theme.sh zwrt
bash scripts/apply-patches.sh zwrt

# 2. 生成配置（EXTRA_PACKAGES / DEVICES_INPUT / BUILD_ALL_PACKAGES 可选）
export EXTRA_PACKAGES="luci-app-zte-iptv luci-app-prism luci-app-fwupdate luci-theme-aurora luci-app-aurora-config luci-app-lucky lucky"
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

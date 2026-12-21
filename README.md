# ZWRT AutoBuild

为 [fxfall/ZWRT](https://github.com/fxfall/ZWRT) 提供自动化构建与发布流水线的仓库。

每周自动触发一次，也可手动运行：按上游 **next 主线（ZWRT v4.0）** 的构建体系，
分别编译 `zte/zx279133` 与 `zx279131/generic` 两个 target 的全部机型固件镜像，
并把镜像、软件包仓库与内核模块仓库一起发布。

默认**只编镜像实际需要的**软件包与内核模块，不追求「全量」。两个 target 的
`.config` 不能合并（OpenWrt 的 TARGET 是 Kconfig 单选），工作流按 target 矩阵分别构建。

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
│   ├── apply-patches.sh                  # 应用 scripts/patches/ 下的上游修正补丁
│   ├── patches/                          # luci 与 fwupdate 的上游修正补丁
│   ├── gen-config.py                     # 扫描机型、生成 .config、清理孤立子选项
│   ├── validate-config.sh                # 校验配置并执行 defconfig
│   ├── download-sources.sh               # 预下载源码包（失败时列出清单）
│   ├── build.sh                          # make world
│   ├── diagnose-kernel.sh                # 编译失败时单线程重跑内核以定位真实错误
│   ├── collect-images.sh                 # 收集固件镜像
│   ├── pack-packages.sh                  # 打包软件包与内核模块仓库
│   ├── compose-release.sh                # 展平产物、生成校验和与说明
│   ├── build-usign-host.sh               # 编译锁定提交的 usign，供宿主机签名/验签
│   ├── sign-release.sh                   # 用 Ed25519 私钥签名发布校验清单
│   ├── verify-release.sh                 # 验证发布签名、清单覆盖范围与 SHA-256
│   ├── install-firmware-signing-key.sh   # 把固定公钥铺进 fwupdate 包供镜像内嵌
│   ├── publish-release.sh                # 创建或替换 GitHub Release
│   ├── publish-branch.sh                 # 推送产物到 ci-artifact 分支
│   └── prune-branches.sh                 # 清理历史 ci-artifact 分支
├── keys/
│   └── firmware-signing.pub              # 固件发布验签公钥（仅公钥，私钥不入库）
├── tests/test-release-signing.sh         # 发布签名/验签回归测试（临时测试密钥）
├── docs/
│   ├── LOCAL-BUILD.md                    # 本地构建指南（验收标准与故障排查）
│   └── OFFICIAL-FEED-COMPAT.md           # 官方源能装什么、不能装什么
├── .gitattributes                        # 锁定 LF 换行
├── LICENSE
└── README.md
```

## 触发方式

| 方式 | 说明 |
| :--- | :--- |
| 定时 | 每周一次。UTC 周一 18:00，即**北京时间周二 02:00** |
| 手动 | `workflow_dispatch`，可指定 ZWRT 引用、机型子集、编译范围、发布标签 |

> 定时任务用 `0 18 * * 1`（按星期）而不是 `0 18 */7 * *`（按每月第几天）。
> 后者会随月份重置，跨月时可能只隔 1 天或 3 天，并不是真正的 7 天周期。
>
> 工作流**不监听 push**：单次全量构建要一个多小时，每次提交都触发会白白消耗额度。

### 手动运行参数

| 参数 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `ref` | `next` | 要构建的 ZWRT 分支 / 标签 / 提交 |
| `devices` | 空 | 机型 slug，空格分隔；留空表示构建全部机型 |
| `build_packages` | `false` | 额外编出全量用户态软件包仓库（`CONFIG_ALL`） |
| `build_all_kmods` | `false` | 额外全量编出内核模块（`CONFIG_ALL_KMODS`） |
| `release_tag` | 空 | 发布标签，留空则自动使用 `CI_<北京时间>` |

两个 `build_*` 开关**默认关闭**，只编镜像 `DEVICE_PACKAGES` 及其依赖。
全量编会拉入 feeds 里上千个与光猫无关的包（rust、net-tools、softethervpn 等），
既拖长构建，也会因工具链版本、缺依赖等原因大批失败。

## 提交固化

编译耗时数小时。若直接用分支名（默认 `next`）检出，期间上游推送新提交会导致：
产物与记录的哈希对不上，同一条工作流两次运行也可能编出不同的代码。

因此构建开始前会先执行 [scripts/resolve-commit.sh](scripts/resolve-commit.sh)，
用 `git ls-remote` 把 `ref` 输入解析成 40 位提交哈希，后续检出与记录一律使用该哈希。

解析支持分支名、附注标签（`^{}` 解引用到提交）、轻量标签与完整哈希；
已是完整哈希时跳过网络查询。解析失败会直接终止工作流，而不是退回分支名。

该哈希会显示在 Release 说明与 `ci-artifact` 分支的 `BUILD-INFO.md` 中。

## 上游修正补丁

`scripts/patches/` 下的补丁在检出源码后、生成配置前应用，由
[scripts/apply-patches.sh](scripts/apply-patches.sh) 幂等处理：已应用则跳过，
上游改动导致冲突则明确报错而非静默跳过。

| 补丁 | 修正内容 |
| :--- | :--- |
| `fix-luci-missing-buildpackage.patch` | 13 个 luci 包缺 `BuildPackage` 调用，编译阶段直接失败（v4.0 新增的 zmesh/luci-app-fwupdate/luci-app-lxc/luci-theme-aerowrt/zte-audit/zte-fttr/zx279131-pon 等） |
| `remove-luci-theme-design.patch` | 从三处 `DEVICE_PACKAGES` 移除 design 主题，并删除把默认主题指向它的 uci-defaults |
| `fix-fwupdate-verify-signed-releases.patch` | 本仓库的 fwupdate 签名验签改造（Ed25519 发布清单、目标 profiles、SHA-256 校验） |

上游 next 已修复 master 时代的内核 7.3 kmod FILES/DEPENDS 缺陷和 distfeeds
target 源问题，对应的四个补丁已从本仓库删除。`fix-luci` 被跳过后，镜像打包
会因缺少 luci 包失败。详见 [官方源可用范围](docs/OFFICIAL-FEED-COMPAT.md)。

## 编译范围

三层控制，逐层收窄：

| 层级 | 决定因素 | 默认 |
| :--- | :--- | :--- |
| 机型 | `devices` 输入，留空为全部 31 款（两个 target 分别构建） | 全部 |
| 用户态包 | 各机型 `DEVICE_PACKAGES` + `EXTRA_PACKAGES` 及其依赖 | 仅所需 |
| 内核模块 | 上述包的 kmod 依赖 | 仅所需 |

### 固定追加的 LuCI 包

所有机型都会装这四个中文语言包及其本体（`scripts/gen-config.py` 里的
`GLOBAL_LUCI_APPS` / `GLOBAL_LUCI_I18N`）：

| 语言包 | 本体 | 用途 |
| :--- | :--- | :--- |
| `luci-i18n-diskman-zh-cn` | `luci-app-diskman` | 磁盘/分区管理 |
| `luci-i18n-ramfree-zh-cn` | `luci-app-ramfree` | 查看与释放内存 |
| `luci-i18n-upnp-zh-cn` | `luci-app-upnp` | UPnP IGD / NAT-PMP 端口映射 |
| `luci-i18n-ttyd-zh-cn` | `luci-app-ttyd` | Web 终端（ttyd 二进制） |

`luci-app-upnp` 依赖虚拟名 `miniupnpd`，而 feeds 里 `miniupnpd-iptables` 与
`miniupnpd-nftables` 都 `PROVIDES:=miniupnpd`。本仓库只用 nftables 的
`firewall4`，因此显式选 `miniupnpd-nftables`——选 iptables 版会拖入
`iptables`/`libip4tc` 并与 `firewall4` 冲突。

`luci-app-ttyd` 依赖 `ttyd` 二进制（`LUCI_DEPENDS:=+luci-base +ttyd`），
因此 `ttyd` 也列入 `GLOBAL_LUCI_APPS`。ttyd 依赖 `libwebsockets-full`，
它与 `libwebsockets-openssl` 互斥；只有 `mosquitto` 的 `MOSQUITTO_LWS`
会引入 openssl 变体且默认关闭，故不冲突，`validate-config.sh` 里有对应校验。

### 仅 USB 机型追加的包

下面四个包只装进带 USB 接口的机型，`scripts/gen-config.py` 的
`USB_LUCI_PACKAGES` 即这份清单：

| 包 | 说明 |
| :--- | :--- |
| `luci-app-cifs-mount` | SMB/CIFS 挂载（依赖 `kmod-fs-cifs`） |
| `luci-i18n-cifs-mount-zh-cn` | 上者的中文语言包 |
| `luci-app-samba4` | Samba 4 文件服务器（依赖 `samba4-server`） |
| `luci-i18n-samba4-zh-cn` | 上者的中文语言包 |

不带 USB 的机型一个都不装。机型清单见同文件的 `USB_DEVICES`（27 台，均为
`zte/zx279133` 机型）。没有 USB 的：`cmdc_dcmg150`、`zte_f7005tv3`
（DTS 注释 `usb=0`）、`zte_f7015tv3`（`no external USB ports`）以及
`zx279131/generic` 的 `ruijie_t60g`。

实现上有两个不能省的细节：

- 这些包用 `CONFIG_PACKAGE_*=m`，**不能用 `=y`**。`=y` 会装进所有机型共用的
  `root.orig-<board>`（`include/rootfs.mk` 的 `TARGET_DIR_ORIG`），无 USB 的
  机型也会带上。`=m` 只编出 `.apk`，是否进镜像由机型列表决定。
- 装进镜像靠 `CONFIG_TARGET_DEVICE_PACKAGES_<board>_<subtarget>_DEVICE_<slug>`
  （zte 为 `zte_zx279133`，zx279131 为 `zx279131_generic`），即
  `include/image.mk` 的 `DEVICE_EXTRA_PACKAGES`，需 `CONFIG_TARGET_PER_DEVICE_ROOTFS=y`（本仓库已开）。

语言包不能单独存在：i18n 包的 `DEPENDS` 是它本体的包名（`luci.mk` 的
`LuciTranslation`），所以 app 与 i18n 必须成对出现，四个包一起装。

`kmod-fs-cifs`、`samba4-server` 同样用 `=m` 编出，否则打包该机型 rootfs 时
`apk add` 找不到包。

（上游 next 已在内核 kmod 定义中修复 master 时代 7.3 的 FILES/DEPENDS 缺陷，
不再需要这些规避补丁。）

### 孤立子选项清理

`defconfig` 会把上游 `default y` 的子选项一并展开。例如 passwall 的 `Xray` 在
aarch64 上默认开启、rclone 的 webui 也是，但本体包并未选中——这些 `_INCLUDE_`
项不产出任何包，却会让配置审查误以为装了对应功能。

[scripts/gen-config.py](scripts/gen-config.py) 的 `--prune` 会在 defconfig 之后
关闭这类项，再跑一次 defconfig 确认不被覆盖，仍有残留则输出 warning。

## 支持的机型

机型清单由 `scripts/gen-config.py` 从两个 target 的 `target/linux/<board>/image/**/*.mk` 中扫描
`TARGET_DEVICES +=` 自动得出，新增普通机型时无需修改本仓库；但新增**带 USB 接口**的机型需要同步
`scripts/gen-config.py` 的 `USB_DEVICES`，否则不会自动追加 cifs/samba 包。
当前共 31 款：`zte/zx279133` 30 款、`zx279131/generic` 1 款。

| 机型 slug | 目标 | 定义位置 |
| :--- | :--- | :--- |
| `cmcc_fxm6000` | zte/zx279133 | zte/image/boards/community/cmcc_fxm6000.mk |
| `cmdc_dcmg150` | zte/zx279133 | zte/image/boards/community/cmdc_dcmg150.mk |
| `cmdc_hx5-9salite` | zte/zx279133 | zte/image/boards/community/cmdc_hx5-9salite.mk |
| `skyworth_sk-d840n` | zte/zx279133 | zte/image/boards/community/skyworth_sk-d840n.mk |
| `skyworth_sk-d841n` | zte/zx279133 | zte/image/boards/community/skyworth_sk-d841n.mk |
| `skyworth_sk-d847n` | zte/zx279133 | zte/image/boards/community/skyworth_sk-d847n.mk |
| `skyworth_sk-d849n-cu` | zte/zx279133 | zte/image/boards/community/skyworth_sk-d849n-cu.mk |
| `star_sg651h` | zte/zx279133 | zte/image/boards/community/star_sg651h.mk |
| `star_sg659hz` | zte/zx279133 | zte/image/boards/community/star_sg659hz.mk |
| `zte_f7005tv3` | zte/zx279133 | zte/image/boards/community/zte_f7005tv3.mk |
| `zte_f7015mv3` | zte/zx279133 | zte/image/boards/community/zte_f7015mv3.mk |
| `zte_f7015tv3` | zte/zx279133 | zte/image/boards/community/zte_f7015tv3.mk |
| `zte_f7015uv3b` | zte/zx279133 | zte/image/boards/community/zte_f7015uv3b.mk |
| `zte_f7615mv3` | zte/zx279133 | zte/image/boards/community/zte_f7615mv3.mk |
| `zte_f7615mv30` | zte/zx279133 | zte/image/boards/community/zte_f7615mv30.mk |
| `zte_f7615uv3b` | zte/zx279133 | zte/image/boards/community/zte_f7615uv3b.mk |
| `zte_g100s-17n3` | zte/zx279133 | zte/image/boards/community/zte_g100s-17n3.mk |
| `zte_g7606v6` | zte/zx279133 | zte/image/boards/community/zte_g7606v6.mk |
| `zte_g7611v2` | zte/zx279133 | zte/image/boards/community/zte_g7611v2.mk |
| `zte_g7615a` | zte/zx279133 | zte/image/boards/community/zte_g7615a.mk |
| `zte_g7615av5` | zte/zx279133 | zte/image/boards/community/zte_g7615av5.mk |
| `zte_g7615v2` | zte/zx279133 | zte/image/boards/community/zte_g7615v2.mk |
| `zte_g7715v5` | zte/zx279133 | zte/image/boards/community/zte_g7715v5.mk |
| `zte_hx5_fm1pro` | zte/zx279133 | zte/image/boards/community/zte_hx5_fm1pro.mk |
| `zte_zxslc-sr7420` | zte/zx279133 | zte/image/boards/community/zte_sr7420.mk |
| `star_sg350h` | zte/zx279133 | zte/image/pon-onus.mk |
| `zte_f7005mv3` | zte/zx279133 | zte/image/pon-onus.mk |
| `zte_g7615` | zte/zx279133 | zte/image/pon-onus.mk |
| `zte_zxslc-sr1010` | zte/zx279133 | zte/image/routers.mk |
| `zte_zxslc-sr1010-max` | zte/zx279133 | zte/image/routers.mk |
| `ruijie_t60g` | zx279131/generic | zx279131/image/boards/ruijie_t60g.mk |

上游 next 的 `IMAGES :=` 显式留空的仅内存版机型只产出 `initramfs.itb`，这是正常设计；
`zte_zxslc-sr7420` 需传入 `SR7420_UBOOT_BIN` / `SR7420_HEADER_BIN` 才出 `sysupgrade.bin`。

## 额外软件包

在每台设备自身 `DEVICE_PACKAGES` 之上，镜像会追加：

- `luci-app-zte-iptv` —— ZTE 专用 IPTV 管理（二层桥接 / fw4 组播代理 / MSD Hub）
- `luci-app-prism` —— 策略路由与 NPU TUN 直通控制器
- `luci-app-fwupdate` —— 基于 GitHub Releases 的固件在线升级
- `luci-theme-aurora` —— 外部主题，[eamonxg/luci-theme-aurora](https://github.com/eamonxg/luci-theme-aurora)
- `luci-app-aurora-config` —— 外部主题配置界面，[eamonxg/luci-app-aurora-config](https://github.com/eamonxg/luci-app-aurora-config)
- `luci-app-lucky` —— Lucky 的 LuCI 管理界面，[gdy666/luci-app-lucky](https://github.com/gdy666/luci-app-lucky)
- `lucky` —— Lucky 主程序（端口转发 / DDNS / 反代 / ACME），同一仓库提供

另外有两组固定追加的 LuCI 包，见[编译范围](#固定追加的-luci-包)与
[仅 USB 机型追加的包](#仅-usb-机型追加的包)。

外部仓库由 [scripts/prepare-tree.sh](scripts/prepare-tree.sh) 克隆到 `package/external/`，
包扫描器会递归发现其中的 Makefile，无需手动登记每个包。

`defconfig` 之后会逐个校验这些包没有被依赖裁剪掉，缺失即报错。

### 固定 rootfs 槽位机型不装 lucky

`lucky` 与 `luci-app-lucky` 只编成 `=m`（进包仓库但不进共用 rootfs），
再由 `CONFIG_TARGET_DEVICE_PACKAGES_*` 决定装进哪些机型：除
`zte_zxslc-sr1010`、`zte_zxslc-sr7420` 外的 29 台都装（含 zx279131 的
`ruijie_t60g`，它只有 initramfs，不受固定槽位约束）。

原因：

- SR1010（非 Max）把 rootfs 塞进固定固件槽位：`sr1010-firmware` 走
  `sr1010-mkfw.py`，`SLOT_SIZE = 0x2900000`（41 MiB），扣掉 8 个坏块预留后
  上限 0x27e0000（39.88 MiB）。`lucky` 是静态链接的 aarch64 单文件
  （14.3 MB），`xz -9e` 压缩后体积不变，在 squashfs 里实打实占 13.6 MB——
  实测含它 23.37 MB、不含 9.73 MB。samba4 一族进来后总超限 2.14 MB。
- `zte_zxslc-sr7420` 是 next/v4.0 新增的固定槽位机型：`sr7420-mkfw.py`
  的根文件系统区为 `HEADER_OFS - FS_OFS = 0x33E0000`（51.875 MiB），
  与 SR1010 同类；按同样口径先排除 lucky 留足余量（未在 CI 中实测其占用）。

其余机型（含 SR1010-Max）的 rootfs 落在 UBI 动态卷或只编 initramfs，
不受这个固定槽位限制，lucky 照常安装。

**为什么不能「全局 `=y` + 按机型 `-lucky`」**：`luci-app-lucky` 的
`LUCI_DEPENDS` 写死了 `+lucky`，打包时 `apk del lucky` 会被依赖检查拒绝；
而 `include/image.mk` 里写的是 `-$(apk_target) del ...`，开头的减号让失败
被静默忽略——构建照常往下跑、lucky 仍在 rootfs 里，最后还是超槽位。
这个坑实际踩过一次：那次 rootfs 只降了 0.22 MB（去掉 design 主题的效果），
lucky 的 13.6 MB 分毫未动，仍超限 0.44 MB。

### 默认主题

Aurora 被设为默认 LuCI 主题，`luci-theme-bootstrap` 仍照常安装，可在 LuCI
中随时切回。

`luci-theme-design` 不再安装。它被 ZWRT next 写死在三处 `DEVICE_PACKAGES`
（`pon-onus.mk` 的 `ZTE_ONU_COMMON_PACKAGES`、`routers.mk` 的
`ZTE_SR1010_COMMON_PACKAGES`、`zx279131/image/zx279131-onu.mk` 的
`ZX279131_ONU_COMMON_PACKAGES`），只改 `.config` 会被 `defconfig` 重新拉回，
因此由 [`scripts/patches/remove-luci-theme-design.patch`](scripts/patches/remove-luci-theme-design.patch)
移除，同时删掉把默认主题指向 `/luci-static/design` 的 `99-zx279133-theme`。
实测它在 SR1010 的 squashfs 里占 0.28 MB。

Aurora 的默认主题由 `zz-99-zwrt-aurora` 设置。`/etc/uci-defaults` 按文件名
字母序执行，`zz-` 前缀保证它排在最后，覆盖上游自带的主题设置。

## 产物

产物有两条发布渠道：GitHub Release（固件 + 压缩包）与 `ci-artifact/<北京时间>` 分支（固件 + 原始 `.apk`）。

每个 target 单独编译、单独打包；镜像与包数量随上游机型与 feeds 变化，构建摘要与
`BUILD-INFO.md` 会记录实际数字。上游 next（v4.0）当前扫描到 31 款机型（两个 target），
其中部分机型只有 initramfs。

### GitHub Release

Release 是多个 target 产物的扁平合集：

| 文件 | 说明 |
| :--- | :--- |
| `*-squashfs-sysupgrade.bin` | 各机型固件镜像 |
| `*-initramfs.itb` | 各机型内存引导镜像 |
| `*.manifest` | 镜像内已安装软件包清单（文件名带版本与目标） |
| `profiles.json` | 主目标 `zte/zx279133` 的机型与镜像元数据 |
| `profiles-<目标ID>.json` | 其余目标的元数据，如 `profiles-zx279131-generic.json` |
| `config.buildinfo` / `feeds.buildinfo` / `version.buildinfo` | 主目标的配置、feeds 与版本信息 |
| `<目标ID>-config.buildinfo` 等 | 其余目标的同名元数据按目标加前缀，避免展平重名 |
| `zwrt-packages-<目标ID>-aarch64_cortex-a53-<日期>.tar.gz` | 该目标的用户态软件包仓库（含全局 feeds 与该 target 专属包） |
| `zwrt-kmods-<目标ID>-<内核版本>-aarch64_cortex-a53-<日期>.tar.gz` | 该目标的内核模块仓库 |
| `public-key.pem` | apk 软件包索引签名公钥 |
| `sha256sums.txt` | 上述产物与构建元数据的 SHA-256 清单 |
| `sha256sums.txt.sig` | 用独立固件发布私钥对清单生成的 Ed25519 分离式签名 |

`<目标ID>` 为 `<board>-<subtarget>`：`zte-zx279133`、`zx279131-generic`。
压缩包内部结构与 OpenWrt 软件源保持一致（每个 target 的压缩包各自自包含）：

```
zwrt-packages-<目标ID>-*.tar.gz
└── aarch64_cortex-a53/
    ├── base/  luci/  packages/  ...   # 各 feed
    └── target/                        # 该 target 专属包

zwrt-kmods-<目标ID>-*.tar.gz
└── <内核版本>/
    └── kmod-*.apk
```

### ci-artifact 分支

每次构建会把所有已构建 target 的固件、kmod 与 Target 软件包推送到一个新分支，
每个 target 各占 `targets/<board>/<subtarget>/` 一棵子树（ZX279132 机型的固件仍属于 `zte/zx279133` 目标，
文件名由上游规则加 `zx279132` 前缀）。

分支名为 `ci-artifact/<北京时间>`，时间格式 `YYYYMMDD-HHmmss`（如 `ci-artifact/20261209-092508`）。

分支目录**完全对齐 immortalwrt 官方软件仓库**的 `targets/` 布局，可直接作为 feeds 源：

```
targets/<board>/<subtarget>/                     # 如 zte/zx279133、zx279131/generic
├── zwrt-v4.0-<日期>-<短哈希>-<机型>-squashfs-sysupgrade.bin
├── zwrt-v4.0-<日期>-<短哈希>-<机型>-initramfs.itb
├── *.manifest
├── profiles.json
├── config.buildinfo / feeds.buildinfo / version.buildinfo
├── public-key.pem                                apk 索引签名公钥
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

`index.json` 由 ZWRT 源码树里的 `scripts/make-index-json.py`（**不在本仓库**）
从 `packages.adb` 派生，
与 immortalwrt 官方仓库格式一致（version 2，包名已剥离 ABI 版本后缀）。
它**只放在各包目录下，不放在分支根目录** —— 该格式单文件只描述单一架构与单一索引，
而 kmod 还绑定 vermagic，合并成一份会丢失这个关键维度。

`kmods/` 子目录名由内核版本、发布号与 vermagic 三段拼成
（如实测 zte 目标的 `7.3.9-1-895a4831923f0a14939fff484ee5af86`、zx279131 目标的 `7.3.9-1-7d9587a7944044b6977bff604b20d1f0`），与官方一致 ——
kmod 只能安装到 vermagic 完全相同的内核上，三段缺一不可。

分支根目录另有 `sha256sums.txt` 与 `BUILD-INFO.md`（记录 ZWRT 引用、内核版本、各目录文件数）。

分支使用独立的 git 历史，不污染 `main`；同一分支名重复推送时强制覆盖。
为控制仓库体积，**只保留最近 4 个** `ci-artifact` 分支，更早的会在每次构建后自动删除。

### 软件包签名

apk 软件包索引默认使用 `CONFIG_SIGNED_PACKAGES=y` 签名。CI 不再使用每次构建
临时生成的密钥，而是从仓库 secret `APK_SIGN_KEY` 读取固定的 EC P-256 私钥，
写入构建树根目录的 `private-key.pem`，并派生 `public-key.pem`：

- 同一次构建的镜像会把公钥装进 `/etc/apk/keys/`，因此镜像可以直接信任本次构建的仓库；
- `pack-packages.sh` 重新生成 target 与 kmods 的 `packages.adb` 时用同一把私钥签名；
- Release 与 ci-artifact 分支都会附带 `public-key.pem`，旧镜像可把它复制到
  `/etc/apk/keys/` 后信任新仓库；
- 未配置 `APK_SIGN_KEY` 时工作流会在写入密钥步骤直接失败，避免静默产出未签名索引。

密钥轮换：生成新密钥对后更新 `APK_SIGN_KEY` secret。旧镜像只信任旧公钥，
需要手动把新的 `public-key.pem` 放入 `/etc/apk/keys/`；新构建的镜像会自动包含新公钥。

### 固件发布签名与在线升级验签

apk 索引签名只保护软件包安装；固件镜像、软件包压缩包与更新元数据由另一套
**Ed25519 固件发布密钥**保护，两把密钥不得混用：

- 仓库只保存公钥 [keys/firmware-signing.pub](keys/firmware-signing.pub)（指纹
  `b2718e3acff1112f`）。对应私钥不入库，CI 从 Actions Secret
  **`FIRMWARE_SIGN_KEY`** 读取；本地开发时可放在被 `.gitignore` 忽略的
  `.keys/firmware-signing.key`。
- `compose-release.sh` 生成 `sha256sums.txt`，覆盖全部固件、软件包压缩包、
  `public-key.pem`、各目标的 `profiles*.json`、`*.manifest` 与 `*.buildinfo`。
  `sign-release.sh` 用私钥生成 `sha256sums.txt.sig`；密钥缺失、与仓库公钥不配对或
  签名自检失败时 `publish` job 直接失败，不会发布未签名清单。
- 构建阶段由 `install-firmware-signing-key.sh` 把公钥铺进源码树，
  `fwupdate` 把它安装到设备只读 rootfs 的 `/etc/fwupdate/firmware-signing.pub`，
  并依赖 `usign` 做 Ed25519 验签。公钥不是 conffile，随新固件升级而更新。
- 设备端 `fwupdate` 默认检查 `zhz8888/ZWRT-AutoBuild`；从旧固件升级时若保留了
  上游默认的 `cnjn/immortalwrt` conffile，首次启动会迁移到本仓库且不改动自定义配置。
  每次 `check` 先下载 `sha256sums.txt.sig`、`sha256sums.txt`，按本机
  `DISTRIB_TARGET` 选择已签名的目标元数据：主目标 `zte/zx279133` 用 `profiles.json`，
  其余目标用 `profiles-<board>-<subtarget>.json`（如 `profiles-zx279131-generic.json`）。
  先以内置公钥验签，再核对清单里该目标元数据的 SHA-256，按
  `/tmp/sysinfo/board_name` 只选择本机的 `squashfs` sysupgrade 镜像。
  `download` 与 `sysupgrade` 前的 `verify` 都会重新验证缓存签名、目标元数据、
  机型与落盘镜像 SHA-256；缺签名、错签名、错目标、错机型、缺公钥/工具、
  镜像或元数据被改均拒绝更新，不回退到未签名路径。

宿主机下载发布附件后，在仓库根目录验证：

```bash
# /path/to/release-assets 为下载后的发布目录。首次运行时若未安装 usign，会按锁定提交编译到临时目录。
bash scripts/verify-release.sh /path/to/release-assets
# 输出签名有效后，再人工安装或刷写；不要在验签失败时加 --forced 之类的绕过。
```

`verify-release.sh` 先验 `sha256sums.txt.sig` 的签名，再执行 `sha256sum -c`，
并拒绝目录中夹带的未签名文件。GitHub Release API 提供的 SHA-256 只作额外
参考，不是本项目的信任根。发布脚本自身可用 `bash tests/test-release-signing.sh`
回归（仅生成临时测试密钥，不读取生产私钥）。

**安全边界与密钥管理：**

- 该机制保护“下载到设备/本机的发布附件没有被替换或篡改”，属于签名更新层；
  不改变原厂引导校验链，不防止通过 TTL/TFTP、U-Boot 或编程器绕过系统直接
  刷入其他固件，也不提供设备唯一身份绑定或防降级计数器。
- 攻击者若能同时取得 `FIRMWARE_SIGN_KEY` 并用它重签恶意发布，验签自然失效。
  私钥应仅存放在受保护的 CI 环境/KMS 中，限制仓库写权限与发布环境审批。
  本版本每台设备只内置一把公钥：轮换时先确认旧私钥未泄露，用旧密钥签发
  “内置新公钥”的过渡固件；若旧私钥已泄露，则不能再用它建立新信任，需经可信
  渠道重新刷入受新密钥保护的固件。
- 旧固件内置的是没有验签逻辑的旧版 `fwupdate`；只有刷入包含本改动的固件后，
  在线检查与安装才受设备端签名强制保护。刷入前应先在宿主机用上面的脚本验签。

## 发布命名

标签与名称均使用**北京时间**（`TZ=Asia/Shanghai`），不依赖运行器时区：

| 项目 | 格式 | 示例 |
| :--- | :--- | :--- |
| 标签 | `CI_<YYYMMDD_HHmmss>` | `CI_20261209_092523` |
| 名称 | `CI <YYYMMDD_HHmmss>` | `CI 20261209_092523` |

手动指定 `release_tag` 时沿用该标签，名称仍按同一时刻的北京时间生成。

### 固件内部版本号

固件里显示的版本是 `ZWRT v4.0 <YYYYMMDD> <短哈希>`（上游 next 主线为 ZWRT v4.0），例如：

```
ZWRT v4.0 20261221 44bd614
```

- 日期同样是**北京时间**，与发布标签同一天，跨日时不会出现「标签 12-21、版本 12-20」
- 短哈希取 `ZWRT_SHA_SHORT` 的前 7 位（git 标准的短哈希长度）
- 取不到短哈希时 `gen-config.py` 直接报错退出，不会产出无标识的固件

写入路径：`gen-config.py` 把版本拆成两段写进 `.config`——

```
CONFIG_VERSION_DIST="ZWRT"
CONFIG_VERSION_NUMBER="v4.0 20261221 44bd614"
```

`include/version.mk` 的 `VERSION_SED_SCRIPT` 再把 `%D`/`%V` 替换进 base-files 的
`/etc/openwrt_release`、`/etc/openwrt_version`、`/usr/lib/os-release` 与
`/etc/banner`。因此**不需要改 ZWRT 源码或加补丁**。上游 next 的
`include/version.mk` 默认仍回落到 `25.12-SNAPSHOT`，所以必须由本仓库显式配置版本号。

设备端新版 `fwupdate` 同时解析 `v4.0 <日期> <哈希>` 与旧 `Weekly <日期> <哈希>`
格式，镜像名兼容 `zwrt-v4.0-...` 与旧 `zwrt-weekly-...`。**旧 Weekly 固件内置的
旧版 fwupdate 只认 Weekly 格式**，无法在线升级到 v4.0 发布；需要先用宿主机验签后
一次性手动刷入带本改动的 v4.0 固件，之后的在线更新才走新格式。

### 为什么必须拆成两段

`sr1010-mkfw.py` 的固件头 `H_VERSION` 只有 32 字节，`put_str()` 在
`len >= 32` 时直接 `sys.exit`，**不截断**。而 mkfw 收到的 `-v` 参数是
`"$(VERSION_DIST) $(VERSION_NUMBER)"`（见 `target/linux/zte/image/Makefile`），
两段加空格合起来必须短于 32 字节。

上游默认 `VERSION_DIST=ImmortalWrt`（12 字节）。如果 `VERSION_NUMBER` 再带上
`ZWRT` 前缀写成 `ZWRT v4.0 <日期> <哈希>`，合起来远超 32 字节，打包 SR1010 镜像时直接
`value too long for 0x20-byte field`。更麻烦的是顶层 make 只打一句
`ERROR: target/linux failed to build.`，真实原因被吞掉——这个坑踩了两次。

拆成 `DIST=ZWRT` + `NUMBER=v4.0 <日期> <7位哈希>` 后：

| 位置 | 内容 |
| :--- | :--- |
| 固件头（32 字节限制） | `ZWRT v4.0 20261221 44bd614`（26 字节） |
| `/etc/openwrt_version` | 上游修订号（`%C`） |
| `DISTRIB_DESCRIPTION` | `ZWRT v4.0 20261221 44bd614 <上游修订号>` |
| `/usr/lib/os-release` `PRETTY_NAME` | `ZWRT v4.0 20261221 44bd614` |

`DISTRIB_DESCRIPTION` 是 `%D %V %C` 的拼接，正好得到完整形式。

### 必须同时开的两个开关

`VERSION_DIST`/`VERSION_NUMBER` 位于 `package/base-files/image-config.in`
的 `if VERSIONOPT` 块内，而 `VERSIONOPT` 又依赖 `IMAGEOPT`，两者默认都是 `n`
（见 `scripts/package-metadata.pl`）。少开任一个，`make defconfig` 都会认为
该符号不可见、把值丢掉，固件静默回落到上游默认的 `25.12-SNAPSHOT`——不报错，
只是版本号不对。

`validate-config.sh` 对 `IMAGEOPT`、`VERSIONOPT`、`VERSION_DIST`、
`VERSION_NUMBER` 四项都做校验（版本号必须是 `v4.0 <YYYYMMDD> <短哈希>`），
并额外检查 `DIST + 空格 + NUMBER` 是否 < 32 字节。

设备上查看：

```sh
cat /etc/openwrt_version          # 上游修订号（%C）
. /etc/openwrt_release; echo "$DISTRIB_RELEASE"
# v4.0 20261221 44bd614
. /etc/openwrt_release; echo "$DISTRIB_DESCRIPTION"
# ZWRT v4.0 20261221 44bd614 <上游修订号>
cat /usr/lib/os-release | grep PRETTY_NAME
# PRETTY_NAME="ZWRT v4.0 20261221 44bd614"
```

`DISTRIB_DESCRIPTION` 是 `%D %V %C` 的拼接，所以后面会跟上上游的修订号 `%C`
（`REVISION`，由 `scripts/getver.sh` 从源码树算出）。`/etc/openwrt_version`
只有这个修订号，不含版本串——上游模板里它就是 `%C`。

## 工作流结构

四个 job，prepare 只做一次性解析，build-sdk 与 build 按 target 矩阵并行，publish 汇总：

| job | 超时 | 职责 |
| :--- | ---: | :--- |
| prepare 解析提交与构建目标 | 默认 | 解析唯一的 ZWRT 提交 sha；检出源码扫描两个 target 的机型定义，`gen-config.py --matrix` 输出本次需要构建的 target 列表，并计算北京时间日期 |
| build-sdk 构建 SDK 工具链（矩阵） | 120 分钟 | 每个 target 只编工具链与宿主机工具，把 `staging_dir` 打包进 Actions 缓存；命中缓存时直接复用 |
| build 构建镜像与软件包（矩阵） | 350 分钟 | 每个 target 独立检出、准备、配置、编译、打包、上传 artifact；解压缓存并注入工具链 stamp，跳过工具链重编 |
| publish 发布 Release 与产物分支 | 60 分钟 | 下载全部 target 的 artifact、展平并隔离同名元数据、生成校验和、签名、创建 Release，并推送固件与原始 `.apk` 到 `ci-artifact` 分支 |

为什么按 target 矩阵：上游 next/v4.0 的 `zte/zx279133` 与 `zx279131/generic`
是 OpenWrt Kconfig 里互斥的 TARGET（choice），同一份 `.config` 只能启用其中一个；
并且两个 target 的内核 .config 不同，vermagic 与 kmod 包也不同，必须分别构建、
分别打包、在 Release 与 `ci-artifact` 分支里按目标区分。`devices` 输入若只落在
某个 target，矩阵只包含该 target；未知 slug 在 prepare 阶段直接报错。

SDK 缓存的 key 为 `sdk-zwrt-v3-<目标ID>-...`，由 `toolchain/`、`tools/`、`include/`、
该 target 定义、内核版本与头文件补丁、以及本仓库 `scripts/patches/` 的哈希决定，
不随每周 ZWRT 提交失效；只有工具链、目标或补丁变化时才重建。build job 在签出源码后
用同一算法重算 key 来恢复缓存；所有 job 通过 `needs.prepare.outputs.sha` 使用同一个
ZWRT 提交，避免各 job 解析到不同 commit。矩阵设置 `fail-fast: false`，一个 target
失败不取消另一个，便于同时看到两边结果；publish 要求 build 矩阵整体成功。

每个 target 的 artifact 名为 `images-<目标ID>`、`packages-<目标ID>`、
`log-build-<目标ID>`、`sdk-<目标ID>`。packages artifact 内用
`<board>/<subtarget>/build-meta.env` 记录各自的内核版本、发布号与 vermagic，
publish-branch 按目标读取后放到 `targets/<board>/<subtarget>/kmods/<三段名>/`。

发布步骤合并在一个 job 里：两件事都要下载同一批 artifact、读同一批
`build-meta.env`，拆开等于把相同的准备重复一遍，摘要也会各写一半。

源码包（`zwrt/dl`）**不进缓存**：完整构建后它接近 10 GiB，而公开仓库的
Actions 缓存配额只有 10 GB，保存它会把 SDK 缓存挤出去。
运行器在境外，每次直连下载约 1.2 GB 比维护这份缓存更划算。

`build.sh` 用退出码区分三种结果，工作流据此决定是否继续：

| 码 | 含义 | 工作流行为 |
| :---: | :--- | :--- |
| 0 | 完全成功 | 继续发布 |
| 1 | 关键产物缺失（无镜像或无内核包） | 该 target 构建失败 |
| 2 | 部分包失败，但镜像与内核已产出 | 继续发布，标记 warning |

区分 1 与 2 是有意的：feeds 里相当一批包在较新工具链上本就编不过，与 ZTE 光猫无关；
但内核或镜像缺失意味着产物不可用，必须让工作流红掉，而不是靠 warning 静默过去。

## 本地复现

脚本不依赖 CI 环境，可在 Linux 或 WSL 中单独运行。完整的步骤、验收标准、
常见故障与增量构建方式见 **[docs/LOCAL-BUILD.md](docs/LOCAL-BUILD.md)**。

以下是最短路径，均在**仓库根目录**执行：

```bash
# 1. 准备源码树（上游 next；需要 AURORA_THEME_REPO / AURORA_CONFIG_REPO / LUCKY_REPO）
git clone --depth 1 --branch next https://github.com/fxfall/ZWRT.git zwrt
export AURORA_THEME_REPO=https://github.com/eamonxg/luci-theme-aurora.git
export AURORA_CONFIG_REPO=https://github.com/eamonxg/luci-app-aurora-config.git
export LUCKY_REPO=https://github.com/gdy666/luci-app-lucky.git
bash scripts/prepare-tree.sh zwrt
bash scripts/aurora-default-theme.sh zwrt
bash scripts/apply-patches.sh zwrt
bash scripts/install-firmware-signing-key.sh zwrt

# 2. 生成配置（一次只能编一个 target；另一个 target 用独立源码树/输出目录）
export ZWRT_TARGET=zte/zx279133        # 或 zx279131/generic
export EXTRA_PACKAGES="luci-app-zte-iptv luci-app-prism luci-app-fwupdate luci-theme-aurora luci-app-aurora-config luci-app-lucky lucky"
# 固件版本号要用的两个变量。CI 里由工作流自动提供；
# 本地直跑必须自己给，否则 gen-config.py 会报错退出。
export ZWRT_SHA_SHORT=$(git -C zwrt rev-parse --short=12 HEAD)
export BUILD_DATE=$(TZ=Asia/Shanghai date +%Y%m%d)
python3 scripts/gen-config.py zwrt
bash scripts/validate-config.sh zwrt

# 3. 编译（耗时数小时）
bash scripts/download-sources.sh zwrt
bash scripts/build.sh zwrt build.log

# 4. 收集与打包（输出按目标分目录，保持与 CI artifact 相同的层级）
bash scripts/collect-images.sh zwrt "out/images/$ZWRT_TARGET"
bash scripts/pack-packages.sh zwrt "dist/$ZWRT_TARGET"
```

### 本地特有的开关

CI 用 GitHub 托管运行器，直连各上游正常；国内自建机需要这一项：

| 变量 | 作用 |
| :--- | :--- |
| `RAW_GITHUB_PROXY` | 形如 `https://gh-proxy.com/`。`download-sources.sh` 只对声明了 `raw.githubusercontent.com` 源的失败包逐包经此重试 |

`download-sources.sh` 失败不会中断构建，但**必须看它输出的失败清单**——
缺失的包会拖到编译阶段才失败，届时日志里只有一行与真正原因相距很远的
`missing dependencies`。

## 说明

- 仓库只包含流水线编排与构建脚本，**不包含** ZWRT 源码本身；构建时从上游检出。
- 编译在 GitHub 托管的 `ubuntu-24.04` 运行器上完成；上游 next/v4.0 为两个 target、
  共 31 款机型，工作流矩阵会分别构建，耗时与缓存命中情况需以实际运行为准。
- 未在真机上验证过产物的可刷写性，使用前请自行确认机型与分区方案。

## 许可证

本仓库自身的流水线编排与构建脚本采用 [MIT 许可证](LICENSE)，
Copyright (c) 2026 zhz8888。

构建产物来自 [fxfall/ZWRT](https://github.com/fxfall/ZWRT)，
其内容遵循该项目及其上游（OpenWrt、ImmortalWrt 及各软件包）各自的许可证，
**不在本仓库 MIT 许可的覆盖范围内**。

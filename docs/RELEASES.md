# 发布产物与版本

产物有两条发布渠道：Gitea Release（固件、软件包压缩包与构建工具归档）与
`ci-artifact/<北京时间>` 分支（固件 + 原始 `.apk`）。

每个 target 单独编译、单独打包；镜像与包数量随上游机型与 feeds 变化，构建摘要与
`BUILD-INFO.md` 会记录实际数字。上游 next（v4.0）在两个 target 中声明 36 款机型
（`zte/zx279133` 32 款，另一 target 4 款），其中 1 款暂时停建，实际进入构建矩阵 35 款，
部分机型只有 initramfs。签名、验签与密钥管理不在本文展开，见
[签名与验签](SIGNING.md)。

---

## 一、Gitea Release

Release 发布在 [Gitea 仓库](http://100.113.42.54:3088/zhz8888/ZWRT-AutoBuild/releases)，
是多个 target 产物的扁平合集。发布脚本先创建草稿并上传全部附件，全部成功后才撤销
草稿标记；同名标签再次发布时会替换旧 Release 与旧附件。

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
| `zwrt-sdk-<目标ID>_*.tar.zst` | 该目标由本次源码从零构建出的 SDK 归档 |
| `zwrt-imagebuilder-<目标ID>.*.tar.zst` | 该目标由本次源码从零构建出的 ImageBuilder 归档 |
| `zwrt-toolchain-<目标ID>_*.tar.zst` | 该目标的独立交叉工具链归档 |
| `public-key.pem` | apk 软件包索引签名公钥 |
| `sha256sums.txt` | 上述产物与构建元数据的 SHA-256 清单 |
| `sha256sums.txt.sig` | 用独立固件发布私钥对清单生成的 Ed25519 分离式签名 |

`<目标ID>` 为 `<board>-<subtarget>`：`zte-zx279133`、`zx279131-generic`。
SDK、ImageBuilder 与独立工具链归档只随 Gitea Release 发布，不写入 `ci-artifact` 分支。
压缩包内部结构与 OpenWrt 软件源保持一致（每个 target 的压缩包各自自包含）：

```text
zwrt-packages-<目标ID>-*.tar.gz
└── aarch64_cortex-a53/
    ├── base/  luci/  packages/  ...   # 各 feed
    └── target/                        # 该 target 专属包

zwrt-kmods-<目标ID>-*.tar.gz
└── <内核版本>/
    └── kmod-*.apk
```

固件镜像、软件包压缩包、SDK/ImageBuilder/工具链归档与更新元数据均由固件发布密钥的签名清单保护，宿主机的验签方法见
[宿主机验签](SIGNING.md#三宿主机验签)。

---

## 二、ci-artifact 分支

每次构建会把所有已构建 target 的固件、kmod 与 Target 软件包推送到一个新分支，
每个 target 各占 `targets/<board>/<subtarget>/` 一棵子树（ZX279132 机型的固件仍属于
`zte/zx279133` 目标，文件名由上游规则加 `zx279132` 前缀）。

分支名为 `ci-artifact/<北京时间>`，时间格式 `YYYYMMDD-HHmmss`（如 `ci-artifact/20261209-092508`）。

分支目录**完全对齐 immortalwrt 官方软件仓库**的 `targets/` 布局，可直接作为 feeds 源：

```text
targets/<board>/<subtarget>/                     # 如 zte/zx279133、zx279131/generic
├── zwrt-v4.0-<日期>-<短哈希>-<上游版本代码>-<机型>-squashfs-sysupgrade.bin
├── zwrt-v4.0-<日期>-<短哈希>-<上游版本代码>-<机型>-initramfs.itb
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

CI 在浅克隆中构建，上游 `REVISION` 通常为 `r0-<短哈希>`，因此实际文件名如
`zwrt-v4.0-20261227-235d0a4-r0-235d0a4-zte-zx279133-zte_f7005tv3-squashfs-sysupgrade.bin`：
`v4.0-20261227-235d0a4` 来自本仓库写入的 `CONFIG_VERSION_NUMBER`，`r0-235d0a4` 来自
上游 `REVISION`（`CONFIG_VERSION_CODE` 为空时默认取它，并因 `CONFIG_VERSION_CODE_FILENAMES=y`
进入文件名）。两段短哈希来自同一个提交。完整克隆下 `r<N>` 的计数可能不同，以 `version.buildinfo` 为准。

每个包目录带两份索引，用途不同：

| 文件 | 格式 | 用途 |
| :--- | :--- | :--- |
| `packages.adb` | apk 原生二进制索引 | 固件里的 apk 直接消费 |
| `index.json` | `{version, architecture, packages:{名: 版本}}` | 自建包服务器快速检索 |

`index.json` 由 ZWRT 源码树里的 `scripts/make-index-json.py`（**不在本仓库**）
从 `packages.adb` 派生，与 immortalwrt 官方仓库格式一致（version 2，包名已剥离 ABI
版本后缀）。它**只放在各包目录下，不放在分支根目录**——该格式单文件只描述单一架构与
单一索引，而 kmod 还绑定 vermagic，合并成一份会丢失这个关键维度。

`kmods/` 子目录名由内核版本、发布号与 vermagic 三段拼成
（如实测 zte 目标的 `7.3.9-1-895a4831923f0a14939fff484ee5af86`、zx279131 目标的
`7.3.9-1-7d9587a7944044b6977bff604b20d1f0`），与官方一致——kmod 只能安装到 vermagic
完全相同的内核上，三段缺一不可。

分支根目录另有 `sha256sums.txt` 与 `BUILD-INFO.md`（记录 ZWRT 引用、内核版本、
各目录文件数）。

分支使用独立的 git 历史，不污染 `main`；同一分支名重复推送时强制覆盖。
为控制仓库体积，**只保留最近 4 个** `ci-artifact` 分支，更早的会在每次构建后自动删除。

---

## 三、发布命名

标签与名称均使用**北京时间**（`TZ=Asia/Shanghai`），不依赖运行器时区：

| 项目 | 格式 | 示例 |
| :--- | :--- | :--- |
| 标签 | `CI_<YYYMMDD_HHmmss>` | `CI_20261209_092523` |
| 名称 | `CI <YYYMMDD_HHmmss>` | `CI 20261209_092523` |

手动指定 `release_tag` 时沿用该标签，名称仍按同一时刻的北京时间生成。

---

## 四、固件内部版本号

本仓库通过 `gen-config.py` 向 `.config` 写入两个版本字段：

```text
CONFIG_VERSION_DIST="ZWRT"
CONFIG_VERSION_NUMBER="v4.0 <北京时间 YYYYMMDD> <7 位短哈希>"
```

例如实际构建产物中为 `CONFIG_VERSION_DIST="ZWRT"`、`CONFIG_VERSION_NUMBER="v4.0 20261227 235d0a4"`。
日期与发布标签同一天（北京时间）；短哈希取 `ZWRT_SHA_SHORT` 的前 7 位，取不到时
`gen-config.py` 直接报错退出。

构建系统另外默认 `CONFIG_VERSION_CODE=""`、`CONFIG_VERSION_FILENAMES=y`、
`CONFIG_VERSION_CODE_FILENAMES=y`。`include/version.mk` 在 `CONFIG_VERSION_CODE` 为空时
令 `VERSION_CODE` 等于上游 `REVISION`；CI 的浅克隆经 `scripts/getver.sh` 算出的
`REVISION` 通常形如 `r0-<同一提交的短哈希>`，完整克隆下的 `r<N>` 计数可能不同。
`REVISION` 同时写入 `DISTRIB_REVISION`、`version.buildinfo` 等字段。

### 系统内实际字段

以下为最新实际产物（2026-12-27 构建，上游短哈希 `235d0a4`）解包核对的结果：

| 位置 | 模板/变量 | 实际值示例 |
| :--- | :--- | :--- |
| `DISTRIB_ID` | `%D` | `ZWRT` |
| `DISTRIB_RELEASE` | `%V` | `v4.0 20261227 235d0a4` |
| `DISTRIB_REVISION` | `%R` | `r0-235d0a4` |
| `DISTRIB_DESCRIPTION` | `%D %V %C` | `ZWRT v4.0 20261227 235d0a4 r0-235d0a4` |
| `/etc/openwrt_version` | `%C`（默认取 `REVISION`） | `r0-235d0a4` |
| `/etc/banner` 版本行 | `%D %V, %C` | `ZWRT v4.0 20261227 235d0a4, r0-235d0a4` |
| `/usr/lib/os-release` `PRETTY_NAME` | `%D %V` | `ZWRT v4.0 20261227 235d0a4` |
| `/usr/lib/os-release` `VERSION_ID` | `%v` | `v4.0_20261227_235d0a4` |
| `/usr/lib/os-release` `OPENWRT_RELEASE` | `%D %V %C` | `ZWRT v4.0 20261227 235d0a4 r0-235d0a4` |
| `/usr/lib/os-release` `BUILD_ID` | `%R` | `r0-235d0a4` |
| `fwupdate status` 读取的 `DISTRIB_RELEASE` | `%V` | `v4.0 20261227 235d0a4` |

因此发布版本本体是 `ZWRT v4.0 <YYYYMMDD> <7位短哈希>`，而 LuCI 固件版本与登录横幅使用的
`DISTRIB_DESCRIPTION` / `%D %V %C` 还附带 `%C`（默认是上游 `REVISION`），当前会显示两段来自
同一提交的短哈希。`profiles.json` 同样记录 `version_number="v4.0 20261227 235d0a4"` 与
`version_code="r0-235d0a4"`；镜像文件名中的两段短哈希也分别来自这两个字段。

`include/version.mk` 的 `VERSION_SED_SCRIPT` 把上述占位符替换进 base-files 的
`/etc/openwrt_release`、`/etc/openwrt_version`、`/usr/lib/os-release`、`/etc/banner` 与
`/etc/device_info`。因此不需要改 ZWRT 源码模板。上游 `include/version.mk` 的默认版本号
仍会回落到 `25.12-SNAPSHOT`，所以必须由本仓库显式写入 `CONFIG_VERSION_*`。

设备端新版 `fwupdate` 解析 `DISTRIB_RELEASE` 与签名 `profiles.json` 的 `version_number`，
接受 `v4.0 <日期> <哈希>`，同时兼容旧固件的 `Weekly <日期> <哈希>`。**旧 Weekly 固件内置的
旧版 fwupdate 只认旧格式**，无法在线升级到 v4.0 发布，需先用宿主机验签后一次性手动刷入
带本仓库 fwupdate 改造的 v4.0 固件。

### 为什么拆成两段

`sr1010-mkfw.py` 的固件头 `H_VERSION` 只有 32 字节，`put_str()` 在 `len >= 32` 时直接
`sys.exit`，不会截断。打包 SR1010 时 mkfw 收到的 `-v` 参数是
`"$(VERSION_DIST) $(VERSION_NUMBER)"`（见 `target/linux/zte/image/Makefile`），两段加空格
合起来必须短于 32 字节。

上游默认 `VERSION_DIST=ImmortalWrt`（12 字节）。如果把 `VERSION_DIST` 留作默认值并把
`VERSION_NUMBER` 写成 `ZWRT v4.0 <日期> <哈希>`，合起来会远超 32 字节，打包 SR1010 镜像时
mkfw 报字段超长，顶层 make 只输出 `ERROR: target/linux failed to build.`。拆成
`DIST="ZWRT"` + `NUMBER="v4.0 <日期> <7位哈希>"` 后，固件头为
`ZWRT v4.0 20261227 235d0a4`，共 26 字节；`DISTRIB_DESCRIPTION`、横幅等其它位置则在
运行时再拼接 `%C`，不受此固件头长度限制。

### 必须同时开的两个开关

`CONFIG_VERSION_DIST`、`CONFIG_VERSION_NUMBER` 位于 `package/base-files/image-config.in` 的
`if VERSIONOPT` 块内，而 `VERSIONOPT` 依赖 `IMAGEOPT`，两者默认都是 `n`。少开任一个，
`make defconfig` 都会把版本配置丢掉，固件回落到上游默认的 `25.12-SNAPSHOT`。

`validate-config.sh` 在 `defconfig` 后校验 `CONFIG_IMAGEOPT=y`、`CONFIG_VERSIONOPT=y`、
`CONFIG_VERSION_DIST="ZWRT"`、`CONFIG_VERSION_NUMBER` 符合 `v4.0 <YYYYMMDD> <短哈希>`，
并检查 `DIST + 空格 + NUMBER` 的字节数小于 32。

### 在设备上查看版本

```sh
cat /etc/openwrt_version
# r0-235d0a4

. /etc/openwrt_release; echo "$DISTRIB_RELEASE"
# v4.0 20261227 235d0a4

. /etc/openwrt_release; echo "$DISTRIB_DESCRIPTION"
# ZWRT v4.0 20261227 235d0a4 r0-235d0a4

grep '^PRETTY_NAME=' /usr/lib/os-release
# PRETTY_NAME="ZWRT v4.0 20261227 235d0a4"
```

LuCI 的系统固件版本取自 `/etc/openwrt_release` 的 `DISTRIB_DESCRIPTION`；`/etc/openwrt_version`
只保存 `%C`，不含 `v4.0` 前缀。

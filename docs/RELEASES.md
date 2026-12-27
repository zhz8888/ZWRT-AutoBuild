# 发布产物与版本

产物有两条发布渠道：Gitea Release（固件、软件包压缩包与构建工具归档）与
`ci-artifact/<北京时间>` 分支（固件 + 原始 `.apk`）。

每个 target 单独编译、单独打包；镜像与包数量随上游机型与 feeds 变化，构建摘要与
`BUILD-INFO.md` 会记录实际数字。上游 next（v4.0）当前扫描到 32 款机型（两个 target），
其中部分机型只有 initramfs。签名、验签与密钥管理不在本文展开，见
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

固件里显示的版本是 `ZWRT v4.0 <YYYYMMDD> <短哈希>`（上游 next 主线为 ZWRT v4.0），例如：

```text
ZWRT v4.0 20261221 44bd614
```

- 日期同样是**北京时间**，与发布标签同一天，跨日时不会出现「标签 12-21、版本 12-20」
- 短哈希取 `ZWRT_SHA_SHORT` 的前 7 位（git 标准的短哈希长度）
- 取不到短哈希时 `gen-config.py` 直接报错退出，不会产出无标识的固件

写入路径：`gen-config.py` 把版本拆成两段写进 `.config`——

```text
CONFIG_VERSION_DIST="ZWRT"
CONFIG_VERSION_NUMBER="v4.0 20261221 44bd614"
```

`include/version.mk` 的 `VERSION_SED_SCRIPT` 再把 `%D`/`%V` 替换进 base-files 的
`/etc/openwrt_release`、`/etc/openwrt_version`、`/usr/lib/os-release` 与
`/etc/banner`。因此**不需要改 ZWRT 源码或加补丁**。上游 next 的 `include/version.mk`
默认仍回落到 `25.12-SNAPSHOT`，所以必须由本仓库显式配置版本号。

设备端新版 `fwupdate` 同时解析 `v4.0 <日期> <哈希>` 与旧 `Weekly <日期> <哈希>`
格式，镜像名兼容 `zwrt-v4.0-...` 与旧 `zwrt-weekly-...`。**旧 Weekly 固件内置的旧版 fwupdate 只认 Weekly 格式**，无法在线升级到 v4.0 发布；需要先用宿主机验签后一次性
手动刷入带本改动的 v4.0 固件，之后的在线更新才走新格式。

### 为什么必须拆成两段

`sr1010-mkfw.py` 的固件头 `H_VERSION` 只有 32 字节，`put_str()` 在 `len >= 32` 时
直接 `sys.exit`，**不截断**。而 mkfw 收到的 `-v` 参数是
`"$(VERSION_DIST) $(VERSION_NUMBER)"`（见 `target/linux/zte/image/Makefile`），
两段加空格合起来必须短于 32 字节。

上游默认 `VERSION_DIST=ImmortalWrt`（12 字节）。如果 `VERSION_NUMBER` 再带上
`ZWRT` 前缀写成 `ZWRT v4.0 <日期> <哈希>`，合起来远超 32 字节，打包 SR1010 镜像时
直接报 `value too long for 0x20-byte field`。更麻烦的是顶层 make 只打一句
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

### 在设备上查看版本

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

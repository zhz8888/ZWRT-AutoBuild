# 软件包选择与镜像定制

流水线每次构建都**全量编译** feeds 中全部可选用户态软件包与内核模块，并同时编出全部机型镜像、
SDK、ImageBuilder 与独立交叉工具链；但镜像内实际安装哪些包仍按机型精确控制。
两个 target 的 `.config` 不能合并（OpenWrt 的 TARGET 是 Kconfig 单选），全量编译开关、镜像内容、
默认主题与孤立子选项清理均由 [`scripts/gen-config.py`](../scripts/gen-config.py) 和
[`scripts/validate-config.sh`](../scripts/validate-config.sh) 落实到每个 target。

本文是镜像内容与包范围的参考；CI 的全量构建范围见 [CI 流水线](CI-PIPELINE.md)，
本地运行步骤见 [本地构建指南](LOCAL-BUILD.md)，上游补丁见
[上游修正补丁](UPSTREAM-PATCHES.md)。

---

## 一、编译范围

每次构建固定全量编译，同时保持镜像按机型定制：

| 范围 | 行为 |
| :--- | :--- |
| 机型镜像 | 构建全部可构建机型（两个 target 分别构建；`ruijie_t60g` 因空间不足暂时停建），不再提供机型子集开关 |
| 用户态软件包 | 全量：`CONFIG_ALL=y` 与 `CONFIG_ALL_NONSHARED=y`，编出 feeds 中全部可选包，不只镜像所需 |
| 内核模块 | 全量：`CONFIG_ALL_KMODS=y`，编出全部可选内核模块 |
| 构建工具 | `CONFIG_SDK=y`、`CONFIG_IB=y`、`CONFIG_MAKE_TOOLCHAIN=y`，`make world` 同时打包 SDK、ImageBuilder 与独立交叉工具链归档 |

这些开关由 `scripts/gen-config.py` 固定写入 `.config`，不再接受 `build_packages`、`build_all_kmods`
等手动开关，也不会读取旧的 `BUILD_ALL_*` 环境变量。全量编会拉入 feeds 里与光猫无关的大量软件包和
模块，显著拖长构建，并可能因工具链、依赖问题出现部分失败；构建脚本按
[构建结果与输出码规则](CI-PIPELINE.md#四构建结果与输出码)处理，只有全部关键产物齐全才允许继续发布。

即使全量编译，镜像实际安装的包仍限制在各机型所需范围内：通用 LuCI 应用见下节，USB 与 IPTV
套件按机型追加。全量配置下仍显式关闭 `miniupnpd-iptables`、`libwebsockets-openssl` 与
`MOSQUITTO_LWS`：前两者在 `CONFIG_ALL` 下会默认编成 `m`，后者在 `mosquitto-ssl` 被选中时默认 `y`，
会通过 `select` 拉回 `libwebsockets-openssl`。`miniupnpd-iptables`、`libwebsockets-openssl`
分别与镜像使用的 `miniupnpd-nftables`、`ttyd` 依赖的 `libwebsockets-full` 冲突，
`validate-config.sh` 会拦截。

选中的 eBPF 相关包（`bridger`、`qosify`、`unetd` 的 VXLAN 支持等）会 `select NEED_BPF_TOOLCHAIN`。
CI 与本地流程都先用 `scripts/setup-host-llvm.sh` 将宿主 `clang`/`llvm` 登记为预编译 BPF 工具链，
避免在 `tools/compile` 阶段从源码编译 `llvm-bpf`（实测 60–86 分钟）；`validate-config.sh`
会确认配置没有回落到 `USE_LLVM_BUILD`。

---

## 二、固定追加的 LuCI 包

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
会引入 openssl 变体，而它在 `mosquitto-ssl` 被选中时默认 `y`。全量配置由
`gen-config.py` 显式关闭 `MOSQUITTO_LWS` 与 `libwebsockets-openssl`，
`validate-config.sh` 里有对应校验。

---

## 三、仅 USB 机型追加的包

下面四个包只装进带 USB 接口的机型，`scripts/gen-config.py` 的
`USB_LUCI_PACKAGES` 即这份清单：

| 包 | 说明 |
| :--- | :--- |
| `luci-app-cifs-mount` | SMB/CIFS 挂载（依赖 `kmod-fs-cifs`） |
| `luci-i18n-cifs-mount-zh-cn` | 上者的中文语言包 |
| `luci-app-samba4` | Samba 4 文件服务器（依赖 `samba4-server`） |
| `luci-i18n-samba4-zh-cn` | 上者的中文语言包 |

不带 USB 的机型一个都不装。机型清单见同文件的 `USB_DEVICES`（当前 27 台，均为
`zte/zx279133` 机型）。没有 USB 的：`cmdc_dcmg150`、`zte_f7005tv3`
（DTS 注释 `usb=0`）、`zte_f7015tv3`（`no external USB ports`）以及
`zx279131/generic` 的 `ruijie_t60g`（当前暂时停建；恢复后仍不带 USB 专属包）。新增带 USB 的机型时须同步 `USB_DEVICES`，
见 [支持机型](DEVICES.md)。

> **同步提醒**：对照上游 `next` 固定提交 `53d6c1f` 的源码定义，新增的
> `cmdc_hx5-fm1pro` 带双 USB，但当前 `scripts/gen-config.py` 的 `USB_DEVICES`
> 尚未列入该机型，因此暂时不会自动追加上述 cifs/samba 包；同步清单后再复测该机型镜像。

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

上游 next 已在内核 kmod 定义中修复 master 时代 7.3 的 FILES/DEPENDS 缺陷，
不再需要这些规避补丁。

---

## 四、额外软件包

在每台设备自身 `DEVICE_PACKAGES` 之上，镜像会追加：

- `luci-app-prism` —— 策略路由与 NPU TUN 直通控制器
- `luci-app-fwupdate` —— 基于 GitHub Releases 的固件在线升级
- `luci-theme-aurora` —— 外部主题，[eamonxg/luci-theme-aurora](https://github.com/eamonxg/luci-theme-aurora)
- `luci-app-aurora-config` —— 外部主题配置界面，[eamonxg/luci-app-aurora-config](https://github.com/eamonxg/luci-app-aurora-config)
- `luci-app-lucky` —— Lucky 的 LuCI 管理界面，[gdy666/luci-app-lucky](https://github.com/gdy666/luci-app-lucky)
- `lucky` —— Lucky 主程序（端口转发 / DDNS / 反代 / ACME），同一仓库提供

固定追加的通用 LuCI 包见[固定追加的 LuCI 包](#二固定追加的-luci-包)，仅 USB 机型追加的包见
[仅 USB 机型追加的包](#三仅-usb-机型追加的包)；IPTV 套件不再属于全局额外包，见下文。

这些包由 `EXTRA_PACKAGES` 指定。外部仓库由
[`scripts/prepare-tree.sh`](../scripts/prepare-tree.sh) 克隆到 `package/external/`，
包扫描器会递归发现其中的 Makefile，无需手动登记每个包。

`defconfig` 之后会逐个校验这些包没有被依赖裁剪掉，缺失即报错。

### 仅光口机型安装的 IPTV 套件

ZTE 专用 IPTV 管理（二层桥接 / fw4 组播代理 / MSD Hub）由 `luci-app-zte-iptv` 提供。
它**不在全局 `EXTRA_PACKAGES` 中，也不能写成 `=y`**：`=y` 会进入所有机型共用的
`root.orig-<board>`，让三款无光口的纯路由器也携带 IPTV。

[`scripts/gen-config.py`](../scripts/gen-config.py) 把以下四个包固定写成 `CONFIG_PACKAGE_*=m`，
只编出 `.apk` 进本地包仓库：

| 包 | 作用 |
| :--- | :--- |
| `luci-app-zte-iptv` | IPTV 管理界面与控制程序（依赖 `luci-base`、`zte-iptv-msd`、`zte-iptv-omcproxy`） |
| `luci-i18n-zte-iptv-zh-cn` | 上者的中文语言包（依赖 `luci-app-zte-iptv`） |
| `zte-iptv-msd` | 组播 / FCC / RTSP 转 HTTP 单播的 MSD Hub |
| `zte-iptv-omcproxy` | 纯 `firewall4` 的 IGMP / MLD 组播代理 |

真正装入镜像靠 `CONFIG_TARGET_DEVICE_PACKAGES_*` 按机型 `apk add`，名单来自
`IPTV_EXCLUDED_DEVICES` 的反集：当前仅 `zte_zxslc-sr1010`、`zte_zxslc-sr1010-max`、
`zte_zxslc-sr7420` 三款无光口纯路由器排除，其余选中的光口机型追加
`luci-app-zte-iptv` 与 `luci-i18n-zte-iptv-zh-cn`；`zte-iptv-msd`、`zte-iptv-omcproxy`
由 `apk` 作为依赖从本地包仓库自动拉取。`zx279131/generic` 下恢复构建后的光口机型仍按光口机型安装。该 target 的
`ruijie_t60g` 目前因 NAND 可写空间不足暂时停建，不进入包列表；待其恢复构建后
再按光口机型安装。后续新增无光口纯路由器时必须同步 `IPTV_EXCLUDED_DEVICES`。

### 固定 rootfs 槽位机型不装 lucky

`lucky` 与 `luci-app-lucky` 只编成 `=m`（进包仓库但不进共用 rootfs），
再由 `CONFIG_TARGET_DEVICE_PACKAGES_*` 决定装进哪些机型：除
`zte_zxslc-sr1010`、`zte_zxslc-sr7420` 外的已选机型都装。

`ruijie_t60g` 当前不在此名单内：上游已把它改成写入固定 `kernel0` 槽位的
`sysupgrade.bin`，但 NAND 仍只开放原厂那 28 MiB 可写槽位，当前 rootfs 放不下。
本仓库因此整机暂时停建（见 [支持机型](DEVICES.md)），不生成固件也不分配额外包；
待上游放开其他可写分区并恢复构建后，再按届时的槽位大小与实测占用决定是否安装 lucky。

原因：

- SR1010（非 Max）把 rootfs 塞进固定固件槽位：`sr1010-firmware` 走
  `sr1010-mkfw.py`，`SLOT_SIZE = 0x2900000`（41 MiB），扣掉 8 个坏块预留后
  上限 0x27e0000（39.88 MiB）。`lucky` 是静态链接的 aarch64 单文件
  （14.3 MB），`xz -9e` 压缩后体积不变，在 squashfs 里实打实占 13.6 MB——
  实测含它 23.37 MB、不含 9.73 MB。samba4 一族进来后总超限 2.14 MB。
- `zte_zxslc-sr7420` 是 next/v4.0 新增的固定槽位机型：`sr7420-mkfw.py`
  的根文件系统区为 `HEADER_OFS - FS_OFS = 0x33E0000`（51.875 MiB），
  与 SR1010 同类；按同样口径先排除 lucky 留足余量（未在 CI 中实测其占用）。

其余已启用的机型（含 SR1010-Max）的 rootfs 落在 UBI 动态卷或只编 initramfs，
不受这个固定槽位限制，lucky 照常安装。

**为什么不能「全局 `=y` + 按机型 `-lucky`」**：`luci-app-lucky` 的
`LUCI_DEPENDS` 写死了 `+lucky`，打包时 `apk del lucky` 会被依赖检查拒绝；
而 `include/image.mk` 里写的是 `-$(apk_target) del ...`，开头的减号让失败
被静默忽略——构建照常往下跑、lucky 仍在 rootfs 里，最后还是超槽位。
这个坑实际踩过一次：那次 rootfs 只降了 0.22 MB（去掉 design 主题的效果），
lucky 的 13.6 MB 分毫未动，仍超限 0.44 MB。

---

## 五、默认主题

Aurora 被设为默认 LuCI 主题，`luci-theme-bootstrap` 仍照常安装，可在 LuCI
中随时切回。

`luci-theme-design` 不再安装。它被 ZWRT next 写死在三处 `DEVICE_PACKAGES`
（`pon-onus.mk` 的 `ZTE_ONU_COMMON_PACKAGES`、`routers.mk` 的
`ZTE_SR1010_COMMON_PACKAGES`、`zx279131/image/zx279131-onu.mk` 的
`ZX279131_ONU_COMMON_PACKAGES`），只改 `.config` 会被 `defconfig` 重新拉回，
因此由 [`scripts/patches/remove-luci-theme-design.patch`](../scripts/patches/remove-luci-theme-design.patch)
移除，同时删掉把默认主题指向 `/luci-static/design` 的 `99-zx279133-theme`。
实测它在 SR1010 的 squashfs 里占 0.28 MB。

Aurora 的默认主题由 `zz-99-zwrt-aurora` 设置。`/etc/uci-defaults` 按文件名
字母序执行，`zz-` 前缀保证它排在最后，覆盖上游自带的主题设置。

---

## 六、孤立子选项清理

`defconfig` 会把上游 `default y` 的子选项一并展开。例如 passwall 的 `Xray` 在
aarch64 上默认开启、rclone 的 webui 也是，但本体包并未选中——这些 `_INCLUDE_`
项不产出任何包，却会让配置审查误以为装了对应功能。

`scripts/gen-config.py` 的 `--prune` 会在 defconfig 之后关闭这类项，再跑一次
defconfig 确认不被覆盖，仍有残留则输出 warning。清理只针对这类失去本体的
`_INCLUDE_` 项；`knot-resolver_dnstap` 等改变源码编译行为的开关不在此列，
具体区别见 [本地构建指南的故障排查](LOCAL-BUILD.md#config-里出现-luci-app-passwall_include_xrayy-但没装-passwall)。

# 官方源可用范围

**结论：纯用户态的包可以直接从 immortalwrt 官方源装；内核、`kmod-*`、
以及需要对应内核模块的包不行，只能走本仓库发布的软件包仓库。**

本页说明适用边界；具体包版本会随 feeds 提交与快照变化，安装前请以设备上的
`apk search` / `apk info` 为准。

---

## 一、上游 next（v4.0）的变化

下面的历史实测来自 master 基线；next 的 feeds 配置已更新（`feeds.conf.default`
固定了新的 luci、packages、routing、telephony 提交），使用前应重新确认。

### master 时代的 target 源 404（next 已在上游修复）

2026-12-09 对 master 产物（`CI 20261209_170310`，ZWRT 提交 `4cd1235`）实测：
`include/feeds.mk` 的 `FeedSourcesAppendAPK` 把
`<url>/targets/<board>/<subtarget>/packages/packages.adb` 写进
`/etc/apk/repositories.d/distfeeds.list`，官方站没有自建的 `zte` target
（HTTP 404），`apk update` 会整条失败，连带通用 feed 索引也拿不到。
当时由本仓库一个临时补丁（附 `CONFIG_ZWRT_NO_TARGET_FEED`）注释掉该行；两者已随适配 next 删除。

**上游 next 的 `include/feeds.mk` 已不再输出这条 target 包源，也不再为 `zte`
board 写 kmods 源**，所以本仓库删除了该补丁与对应配置项。next 的 v4.0 固件
默认只使用架构通用的官方 feeds（base/luci/packages/routing/telephony）；
如果实际镜像的 `distfeeds.list` 仍出现自建 target 的 404 条目，请按上游
feeds.mk 重新确认，而不是套用已删除的旧补丁。

历史实测中官方通用 feed 可用、ABI 匹配（`aarch64_cortex-a53`）：

| 项目 | master 历史值 |
| :--- | :--- |
| 内核 | `7.3.7`（next 已升到 Linux `7.3.9`） |
| 包管理器 | `apk-openssl 3.0.5-r3` |
| `libc` | `1.2.5-r5` |
| `libgcc1` | `14.3.0-r5` |

ABI 一致时纯用户态包无需重新编译即可安装；但官方索引的版本号会随快照变化，
需要可复现时请保留下载的 `.apk` 或使用自建仓库。

---

## 二、能装的包

### A. 纯用户态，装完即可用

这一类不碰内核、不碰 LuCI 骨架，`apk add` 就能跑（示例，以官方源实际索引为准）：

`jq`、`curl`、`wget-ssl`、`bash`、`zsh`、`nano`、`htop`、`tmux`、`socat`、
`rsync`、`git`、`aria2`、`unzip`、`tar`、`openssh-server`、`openssh-client`、
`ca-bundle`、`zoneinfo-core`、`openssl-util`、`tcpdump`、`nginx-full`、
`smartdns`、`frpc`

### B. 用户态包存在，但要先补 kmod

这些包在 feed 里能搜到、装得上，但功能依赖对应的内核模块，缺了就是空壳：

| 包 | 缺什么 | 后果 |
| :--- | :--- | :--- |
| `wireguard-tools` | `kmod-wireguard` | `wg` 能跑，建不起接口 |
| `openvpn-openssl` | `kmod-tun` | 只能建 TAP 接口，TUN 模式起不来 |
| `dockerd` | `kmod-veth`、`kmod-br-netfilter`、`kmod-ipt-*` | 容器网络不通 |
| `samba4-server` | `kmod-fs-*`（按共享的文件系统） | 挂载点读不到 |
| `transmission-daemon` | 同上 | 同上 |
| `miniupnpd-iptables` | `kmod-nf-*`、`kmod-ipt-*` | 规则加不进去 |
| `dnsmasq-full` | 视编译选项，可能需 `kmod-nf-*` | 高级特性不可用 |

正确顺序是先从自建仓库补 kmod，再装用户态部分。v4.0 的压缩包与分支按目标区分：
`zwrt-kmods-<目标ID>-<内核版本>-...tar.gz`，以及分支里的
`targets/<board>/<subtarget>/kmods/<内核版本>-<发布号>-<vermagic>/`。

### C. LuCI 应用

纯前端 + 脚本的 `luci-app-*`、对应 `luci-i18n-*-zh-cn` 通常可直接安装，例如
`luci-app-ttyd`、`luci-app-uhttpd`、`luci-app-ddns`、`luci-app-ddns-go`、
`luci-app-sqm`、`luci-app-statistics`、`luci-app-upnp`、`luci-app-vnstat2`、
`luci-app-commands`、`luci-app-aria2`、`luci-app-samba4` 等；以官方源实际索引为准。
本仓库默认主题是 Aurora，换主题前想清楚。

---

## 三、不能装的包

### `kmod-*`：官方通用 feed 没有

官方 `base/luci/packages/routing/telephony` 通用 feed 只含架构通用的用户态包；
内核模块按 target 构建，官方站没有 `zte/zx279133` 或 `zx279131/generic` 的
内核模块。即使拿官方其它 target 的 kmod 来装也没用——vermagic 不匹配
（官方其它内核版本与本地不一样），`insmod` 会直接拒绝加载。

本仓库的 kmod 按 target 分开打包与发布：`zwrt-kmods-<目标ID>-*.tar.gz`，
或 `ci-artifact` 分支 `targets/<目标>/<子目标>/kmods/<三段名>/`。不同 target
（以及 ZX279133 与 ZX279132）vermagic 不同，不能混用。

### `kernel`、`base-files`

同样不在通用 feed 里；这两个包换掉等于换系统，不属于「装软件」。v4.0 的
`base-files` 与内核包位于各 target 的 `packages/` 下，随对应固件发布。

### 依赖 kmod 的用户态包

见上面「B」。共同点是包本身能装上，`opkg`/`apk` 不会报错，但功能要内核模块配合。

### 不要从官方源升级 LuCI 核心

`luci-base`、`luci-mod-admin-full`、`luci-lib-nixio` 等是 LuCI 的骨架。
官方 feed 的版本与 next 固定提交 `fxfall/luci` 编译出的版本未必一致；
`apk upgrade` 一把梭可能把 LuCI 核心换成官方快照版，与上游定制/本仓库补丁叠加后
容易白屏或菜单丢失。装 `luci-app-*` 时若提示要连带升级 `luci-base`，先看清再确认。

---

## 四、风险

| 风险 | 表现 | 处理 |
| :--- | :--- | :--- |
| `25.12-SNAPSHOT` 每日重建 | 今天能装的包明天版本号变了 | 需要可复现时把 `.apk` 下载留档 |
| 上游升 `libc` 主版本 | 新包依赖 `libc >= 1.3`，本地版本较低，报 `unsatisfiable constraints` | 等本仓库跟进 ZWRT 升级；不要手工替换 `libc` |
| `libc`/`libgcc1` 不在通用 feed | apk 无法自动升级它们 | 这是保护：ABI 不匹配时会明确报错，而不是装上去崩 |
| 官方 feed 里的版本与固定 feeds 不一致 | 连带升级 LuCI 核心导致界面异常 | 优选用本仓库自建仓库；不要把 `luci-base` 升级到官方快照版 |
| 镜像空间 | overlay 默认可用空间有限 | 大包（`dockerd`、`samba4`）先看 `df -h /overlay` |

---

## 五、操作建议

装之前先确认本机固件目标与 feeds 状态：

```sh
. /etc/openwrt_release; echo "$DISTRIB_TARGET"      # zte/zx279133 或 zx279131/generic
cat /etc/apk/repositories.d/distfeeds.list
```

正常应只包含架构通用的官方 feeds（base/luci/packages/routing/telephony），
不应再有指向自建 `targets/zte/...` 或 `targets/zx279131/...` 的 404 条目；
若出现，先确认上游 `include/feeds.mk` 是否有新变化。

```sh
apk update
apk add jq htop tmux          # 纯用户态，随便装
apk add luci-app-ttyd         # 注意是否连带升级 luci-base
```

内核模块一律从本仓库对应目标（且与运行内核 vermagic 一致）的仓库安装，
不要指望官方源。

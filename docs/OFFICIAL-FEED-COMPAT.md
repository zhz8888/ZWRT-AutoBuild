# 官方源可用范围

**结论：纯用户态的包可以直接从 immortalwrt 官方源装；内核、`kmod-*`、
以及所有依赖 kmod 的包不行，只能走本仓库发布的 `zwrt-kmods`。**

这一页说明为什么、边界在哪、以及装之前该确认什么。

---

## 一、实测依据

以下数据全部在 2026-12-09 对解包出来的镜像与官方站实测得到。

镜像侧（CI 产物 `CI 20261209_170310`，ZWRT 提交 `4cd1235`）：

| 项目 | 值 |
| :--- | :--- |
| 内核 | `7.3.7` |
| 架构 | `aarch64_cortex-a53` |
| 包管理器 | `apk-openssl 3.0.5-r3` |
| `libc` | `1.2.5-r5` |
| `libgcc1` | `14.3.0-r5` |

`/etc/apk/repositories.d/distfeeds.list` 里的条目与实测结果：

| 条目 | HTTP | 说明 |
| :--- | ---: | :--- |
| `targets/zte/zx279133/packages/packages.adb` | **404** | 官方 `targets/` 下共 41 个 target，没有 `zte` |
| `packages/aarch64_cortex-a53/base/packages.adb` | 200 | |
| `packages/aarch64_cortex-a53/luci/packages.adb` | 200 | |
| `packages/aarch64_cortex-a53/packages/packages.adb` | 200 | |
| `packages/aarch64_cortex-a53/routing/packages.adb` | 200 | |
| `packages/aarch64_cortex-a53/telephony/packages.adb` | 200 | |

签名信任链成立：镜像内置的 `immortalwrt-25.12.pem` 与官方 keyring 包内同名文件
SHA-256 相同，按 apk 3.0.5 的 key-id 算法（`SHA-512(EC 公钥 RAW point)[:16]`）
算出的 id 与官方索引签名 id 完全一致，因此不需要额外导入公钥。

ABI 一致：镜像里的 `libc`、`libgcc1`、`apk-openssl` 与官方源同名同版本，
不存在「装上去就缺符号」的问题。

### 为什么 target 源是 404

`include/feeds.mk` 的 `FeedSourcesAppendAPK` 无条件把
`<url>/targets/<board>/<subtarget>/packages/packages.adb` 写进 `distfeeds.list`。
这对官方 target 是对的，但 ZWRT 的 `zte/zx279133` 是自建 target，官方站没有。

`apk update` 遇到一条 404 会整条更新失败，连带通用 feed 的索引也拿不到。
[`fix-distfeeds-target-feed-404.patch`](../scripts/patches/fix-distfeeds-target-feed-404.patch)
默认把这一行注释掉，只留通用 feed；自己搭 target 源的人可以关掉
`CONFIG_ZWRT_NO_TARGET_FEED` 恢复原行为。

---

## 二、能装清单

### A. 纯用户态，装完即可用

这一类不碰内核、不碰 LuCI 骨架，`apk add` 就能跑。

`jq`、`curl`、`wget-ssl`、`bash`、`zsh`、`nano`、`htop`、`tmux`、`socat`、
`rsync`、`git`、`aria2`、`unzip`、`tar`、`openssh-server`、`openssh-client`、
`ca-bundle`、`zoneinfo-core`、`openssl-util`、`tcpdump`、`nginx-full`、
`smartdns`、`frpc`

### B. 用户态包存在，但要先补 kmod

这些包在 feed 里都能搜到，装得上，但功能依赖对应的内核模块，缺了就是空壳：

| 包 | 缺什么 | 后果 |
| :--- | :--- | :--- |
| `wireguard-tools` | `kmod-wireguard` | `wg` 能跑，建不起接口 |
| `openvpn-openssl` | `kmod-tun` | 只能建 TAP 接口，TUN 模式起不来 |
| `dockerd` | `kmod-veth`、`kmod-br-netfilter`、`kmod-ipt-*` | 容器网络不通 |
| `samba4-server` | `kmod-fs-*`（按共享的文件系统） | 挂载点读不到 |
| `transmission-daemon` | 同上 | 同上 |
| `miniupnpd-iptables` | `kmod-nf-*`、`kmod-ipt-*` | 规则加不进去 |
| `dnsmasq-full` | 视编译选项，可能需 `kmod-nf-*` | 高级特性不可用 |

正确顺序是先从自建仓库补 kmod，再装用户态部分：

```sh
apk add --repository /tmp/zwrt-kmods kmod-wireguard kmod-tun
apk add wireguard-tools openvpn-openssl
```

### C. LuCI 应用

`luci` feed 共 3724 个包，其中 165 个 `luci-app-*`、158 个 `luci-i18n-*-zh-cn`、
28 个 `luci-proto-*`、6 个主题（含 `luci-theme-argon`）。

可直接装、且不与本仓库 LuCI 冲突的：

- `luci-app-*` 里纯粹是前端 + 脚本的：`luci-app-ttyd`、`luci-app-uhttpd`、
  `luci-app-ddns`、`luci-app-ddns-go`、`luci-app-sqm`、`luci-app-nlbwmon`、
  `luci-app-statistics`、`luci-app-upnp`、`luci-app-vnstat2`、
  `luci-app-commands`、`luci-app-aria2`、`luci-app-samba4`、
  `luci-app-transmission`
- 语言包：任意 `luci-i18n-<app>-zh-cn`
- 主题：`luci-theme-argon` 等（本仓库默认主题是 Aurora，换主题前想清楚）

### 各 feed 规模

| feed | 包数 |
| :--- | ---: |
| `packages` | 4865 |
| `luci` | 3724 |
| `base` | 761 |
| `telephony` | 873 |
| `routing` | 56 |

---

## 三、不能装清单

### `kmod-*`：一个都没有

实测五个通用 feed 里 **`kmod-*` 前缀的包数量为 0**。官方的内核模块只放在
`targets/<target>/kmods/<内核版本>-<发布号>-<vermagic>/` 下，而
`targets/zte/` 不存在，所以 ZWRT 设备的 kmod 只能从本仓库的
`zwrt-kmods-7.3.7-aarch64_cortex-a53-<日期>.tar.gz` 装。

即使把官方 `mediatek` 等 target 的 kmods 源加进来也没用——vermagic 不匹配
（官方内核 `6.12.x`，本地 `7.3.7`），`insmod` 会直接拒绝加载。

### `kernel`、`base-files`

同样不在通用 feed 里。这两个包换掉等于换系统，不属于「装软件」。

### 依赖 kmod 的用户态包

见上面「B. 用户态包存在，但要先补 kmod」。它们的共同点是包本身能装上，
`opkg`/`apk` 不会报错，但功能要内核模块配合。

### 不要从官方源升级 LuCI 核心

`luci-base`、`luci-mod-admin-full`、`luci-lib-nixio` 等是 LuCI 的骨架。
官方 feed 里它们的版本是 `26.298.29275~c84adb9`，与本仓库编译时的版本未必一致。
`apk upgrade` 一把梭会把 LuCI 核心换成官方版，和本仓库打的
`fix-luci-missing-buildpackage.patch` 等改动叠加后容易出现白屏或菜单丢失。

装 `luci-app-*` 时如果 apk 提示要连带升级 `luci-base`，先看清再确认。

---

## 四、风险

| 风险 | 表现 | 处理 |
| :--- | :--- | :--- |
| `25.12-SNAPSHOT` 每日重建 | 今天能装的包明天版本号变了 | 需要可复现时把 `.apk` 下载留档 |
| 上游升 `libc` 主版本 | 新包依赖 `libc >= 1.3`，本地是 `1.2.5`，报 `unsatisfiable constraints` | 等本仓库跟进 ZWRT 升级；不要手工替换 `libc` |
| `libc`/`libgcc1` 不在通用 feed | apk 无法自动升级它们 | 这是保护：ABI 不匹配时会明确报错，而不是装上去崩 |
| 未打补丁的镜像 | `apk update` 报 target 源 404，通用 feed 索引也拿不到 | 确认 `distfeeds.list` 里 `targets/zte/...` 那行已被注释 |
| 镜像空间 | overlay 默认可用空间有限 | 大包（`dockerd`、`samba4`）先看 `df -h /overlay` |

---

## 五、操作建议

装之前先确认 feed 状态：

```sh
cat /etc/apk/repositories.d/distfeeds.list
```

正常应该长这样——只有 `base` 与各通用 feed，`targets/` 那行是注释掉的：

```
# https://downloads.immortalwrt.org/releases/25.12-SNAPSHOT/targets/zte/zx279133/packages/packages.adb
https://downloads.immortalwrt.org/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/base/packages.adb
https://downloads.immortalwrt.org/releases/25.12-SNAPSHOT/packages/aarch64_cortex-a53/luci/packages.adb
...
```

然后：

```sh
apk update
apk add jq htop tmux          # 纯用户态，随便装
apk add luci-app-ttyd         # 注意是否连带升级 luci-base
```

内核模块一律从本仓库的 `zwrt-kmods-*.tar.gz` 解压后本地安装，不要指望官方源。

### 补丁生效的前置条件

`CONFIG_ZWRT_NO_TARGET_FEED` 定义在 `package/base-files/image-config.in`。
如果某次构建后 `distfeeds.list` 里仍然有未注释的 `targets/` 行，说明 base-files
没有重新配置——需要把该符号补进 `package/base-files/Makefile` 的
`PKG_CONFIG_DEPENDS`，再重编 base-files。

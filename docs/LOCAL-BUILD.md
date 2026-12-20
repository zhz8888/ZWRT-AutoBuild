# 本地构建指南

在自有 Linux 机器上复现整套 CI 流程，用于快速验证改动、定位 CI 失败原因、
或产出不依赖 GitHub 的固件。

本机实测环境：Ubuntu 24（Unraid 上的 LXC 容器），40 核 / 62 GB 内存，
`/` 可用 202 GB，单次完整 `make world` 约 34 分钟。

---

## 一、前置条件

### 磁盘

全量构建（当前 15 个机型 + 全部 kmod）占用约 **15 GB**，其中：

| 目录 | 用途 | 实测占用 |
| :--- | :--- | ---: |
| `dl/` | 下载的源码包，可跨次复用 | 1.2 GB |
| `build_dir/` | 编译中间产物 | 约 10 GB |
| `staging_dir/` | 工具链与已安装的包 | 约 3 GB |
| `bin/` | 最终产物 | 818 MB |

建议预留 30 GB 以上，并保留 `dl/` 以便后续增量构建。

### 宿主编译依赖

```bash
sudo bash scripts/install-deps.sh
```

该脚本安装 `device-tree-compiler`、`libncurses-dev`、`python3-pyelftools`、
`squashfs-tools`、`upx-ucl` 等。缺任何一项都会在工具链阶段才报错，
提前装好能省一轮排查。

### 网络

CI 用 GitHub 托管运行器，直连各上游都正常；国内自建机需要注意三点：

| 目标 | 问题 | 处理 |
| :--- | :--- | :--- |
| `github.com` 克隆 | 慢或超时 | 用代理前缀，或预先配 `git insteadOf` |
| `sources.openwrt.org` | 大文件慢 | 改用 `sources-cdn.immortalwrt.org` |
| `raw.githubusercontent.com` | 稳定瓶颈 | 见下文「源码包下载」 |

OpenWrt 的 `scripts/localmirrors` 可指定源码包镜像的优先顺序。实测国内主流
镜像站（PKU/USTC/TUNA 等）只镜像了 `openwrt/releases`，`openwrt/sources`
一律 404；华为云返回的 200 是 WAF 改写的 HTML 页面，下载下来不是 tarball。
**immortalwrt 的 sources CDN 是实测唯一可用且高速的**，应排在第一位。

---

## 二、完整流程

以下命令都在仓库根目录执行，`zwrt` 是 ZWRT 源码目录。

### 1. 检出源码（固定到具体提交）

```bash
# 先把分支名解析成 40 位哈希，避免编译数小时内上游漂移
SHA=$(git ls-remote https://github.com/fxfall/ZWRT.git refs/heads/master | cut -f1)
git clone --depth 1 https://github.com/fxfall/ZWRT.git zwrt
git -C zwrt fetch --depth 1 origin "$SHA"
git -C zwrt checkout "$SHA"
```

为什么必须固定：编译耗时数小时，期间上游推送新提交会让产物与记录的哈希对不上，
同一条流水线两次运行也可能编出不同代码。

### 2. 准备源码树

```bash
export AURORA_THEME_REPO=https://github.com/eamonxg/luci-theme-aurora.git
export AURORA_CONFIG_REPO=https://github.com/eamonxg/luci-app-aurora-config.git
export LUCKY_REPO=https://github.com/gdy666/luci-app-lucky.git
bash scripts/prepare-tree.sh zwrt
```

这一步做两件事：克隆三个外部仓库到 `package/external/`，然后
`feeds update -a && feeds install -a` 拉取并安装全部五个 feed
（base / luci / packages / routing / telephony）。

耗时约 5–10 分钟，主要花在 `feeds update`。

### 3. 设置默认主题

```bash
bash scripts/aurora-default-theme.sh zwrt
```

生成 `files/etc/uci-defaults/zz-99-zwrt-aurora`，把默认主题设为 Aurora。
uci-defaults 按文件名字母序执行，`zz-` 前缀保证它排在最后，覆盖上游自带的
主题设置。

`luci-theme-design` 已由第 4 步的补丁从 `DEVICE_PACKAGES` 移除，镜像里只有
`luci-theme-bootstrap` 与 `luci-theme-aurora` 两套主题。

### 4. 应用上游修正补丁

```bash
bash scripts/apply-patches.sh zwrt
bash scripts/install-firmware-signing-key.sh zwrt
```

`scripts/patches/` 下的补丁修正内核 7.3 路径与模块声明、luci 缺少
`BuildPackage`、target feed 404 以及默认主题等问题：

- **内核 7.3 目录调整**：ZWRT 的 kmod 定义仍指向 `lib/` 旧路径，
  **跳过这一步会导致整个 `package/kernel/linux` 失败，所有机型镜像都产不出来**
  ——一个 kmod 拖垮整次构建。
- **移除 `luci-theme-design`**：它被写死在 `DEVICE_PACKAGES` 里，只改 `.config`
  会被 `defconfig` 拉回。补丁同时删掉把默认主题指向 design 的
  `99-zx279133-theme`。
- **固件在线升级验签**：`fix-fwupdate-verify-signed-releases.patch` 让 `fwupdate`
  依赖 `usign`，按内置 Ed25519 公钥验证签名清单与 `profiles.json`，并按本机板名
  选择镜像。紧随其后的铺设脚本把仓库公钥写入 `fwupdate` 包；公钥内容单独存放，
  轮换时只需替换 `keys/firmware-signing.pub`，不必重写补丁。

补丁脚本是幂等的：已应用则跳过，上游改动导致冲突则明确报错而非静默跳过。

### 5. 生成配置

```bash
export EXTRA_PACKAGES="luci-app-zte-iptv luci-app-prism luci-app-fwupdate \
luci-theme-aurora luci-app-aurora-config luci-app-lucky lucky"
python3 scripts/gen-config.py zwrt
```

三个开关，**默认值都是关闭**（与 CI 保持一致）：

| 变量 | 默认 | 作用 |
| :--- | :--- | :--- |
| `BUILD_ALL_PACKAGES` | 关 | 开 `CONFIG_ALL`，拉入 feeds 里上千个包 |
| `BUILD_ALL_KMODS` | 关 | 开 `CONFIG_ALL_KMODS`，全量编内核模块 |
| `DEVICES_INPUT` | 空 | 只编指定机型（空格分隔），留空为全部 |

**不要轻易开 `BUILD_ALL_KMODS`**。内核 7.3 把若干模块改成内置或拆成多个
`.ko`，而 ZWRT 的 FILES/DEPENDS 声明没跟上，全量编会逐个撞到，已发现的有：

- `dma-buf`：`dma-shared-buffer.ko` 已并入 `dma-buf.o`（obj-y 内置）
- `libie` / `libeth`：内核拆成 `libie_adminq` / `libie_fwlog` / `libeth_xdp`
- `sound-core`：`snd-compress.ko` 因 `CONFIG_SOUND` 未开而不产出
- `iio-bme680`、`phy-airoha-en8811h`、`ixgbe`：FILES/DEPENDS 不全

这些缺陷都不影响固件本身，只在全量编 kmod 时阻断构建。

### 6. 校验配置并 defconfig

```bash
export ZWRT_DEVICES="<gen-config 打印出的机型列表>"
bash scripts/validate-config.sh zwrt
```

该脚本做以下校验与整理：

1. `make defconfig` 展开完整配置
2. 确认 `EXTRA_PACKAGES` 没被依赖裁剪，且 `luci-theme-design` 确实缺席
3. 确认 `usign` 被选中且 `fwupdate` 的内嵌公钥已经铺设
4. 确认防火墙只有 `firewall4`（`firewall` 与 `firewall4` 都
   `PROVIDES:=uci-firewall`，同时存在会让镜像打包报冲突）
5. 清理 defconfig 展开出的孤立子选项，再跑一次 defconfig 确认不回弹

`ZWRT_DEVICES` 在 CI 里由 `gen-config.py` 写入 `$GITHUB_ENV`；本地不设时
脚本会退化为只报告实际启用的机型数，不会失败。

### 7. 预下载源码

```bash
bash scripts/download-sources.sh zwrt
```

约 1.2 GB、117 个文件。失败不会中断构建，但**必须看失败清单**——缺失的包会
拖到编译阶段才失败，届时日志里只有一行与真正原因相距很远的
`missing dependencies`。

若卡在 `raw.githubusercontent.com`，可设代理前缀让脚本自动重试：

```bash
export RAW_GITHUB_PROXY=https://gh-proxy.com/
bash scripts/download-sources.sh zwrt
```

脚本只对声明了该域名的失败包逐包重试，不重跑整树。手动兜底也可以：
下载同名文件放进 `dl/`，哈希须与 Makefile 的 `PKG_HASH` 一致。

### 8. 编译

```bash
bash scripts/build.sh zwrt build.log
```

`make world` 的执行顺序（见顶层 `Makefile:133`）：

```
tools → toolchain → target/compile → package/compile
      → package/install → target/install
      → package/index → profiles.json → checksum
```

**为什么必须一次编完**：kmod 包依赖 `kernel (=<版本>~<vermagic>)`，而
vermagic 是内核配置的 md5。分两次编译会得到不同 vermagic，kmod 就装不进
镜像。这也是不能用「先编内核、再编软件包」拆分开跑的原因。

`build.sh` 的退出码语义：

| 码 | 含义 | 处理 |
| :---: | :--- | :--- |
| 0 | 完全成功 | — |
| 1 | 关键产物缺失（无镜像或无内核包） | 构建失败 |
| 2 | 部分包失败，但镜像与内核已产出 | 产物可用 |

区分后两者是有意的：feeds 里相当一批包（rust、net-tools、softethervpn 等）
在较新工具链上本就编不过，与 ZTE 光猫无关；但内核或镜像缺失意味着产物
不可用。

### 9. 收集与打包

```bash
bash scripts/collect-images.sh zwrt out/images
bash scripts/pack-packages.sh zwrt dist
```

`pack-packages.sh` 产出两种形态：Release 用的 `tar.gz` 压缩包（内部结构与
OpenWrt 软件源一致），以及 ci-artifact 分支用的原始 `.apk`。

### 10. 签名与验证发布（本地）

仅打包而不发布时不会自动签名。需要模拟发布时，使用独立的固件私钥
（不要把私钥写进仓库或带进构建缓存）：

```bash
export USIGN="$PWD/tools/usign/usign"
bash scripts/build-usign-host.sh "$USIGN"
# FIRMWARE_SIGN_KEY 是 usign 私钥文件全文；示例读取仓库内被忽略的 .keys/（权限 0600）。
FIRMWARE_SIGN_KEY="$(cat .keys/firmware-signing.key)" \
  bash scripts/sign-release.sh out/release-assets
bash scripts/verify-release.sh out/release-assets
```

验签必须使用仓库固定的 [公钥](../keys/firmware-signing.pub)，不能使用与发布包
放在一起的任意公钥。构建验收时还应在产出的 rootfs 中确认 `/usr/bin/usign`、
`/etc/fwupdate/firmware-signing.pub` 与新 `fwupdate` 均存在，且 `/etc/apk/keys`
下的 apk P-256 公钥没有被误当作固件发布公钥。

---

## 三、验收标准

一次成功的构建应满足：

| 项目 | 参考值（历史 14 机型实测，当前为 15 款） |
| :--- | :--- |
| 机型镜像 `*-squashfs-sysupgrade.bin` | 12 个，每个约 30 MB |
| initramfs `*-initramfs.itb` | 14 个（全部机型） |
| target 目录 apk | 162 个 |
| kmod 包 | 145 个 |
| feeds 包 | 177 个（base 138 / luci 29 / packages 10） |
| `bin/` 总占用 | 约 818 MB |

两个机型只有 initramfs 没有 sysupgrade 镜像是**正常的**：

- `zte_g7615` 是 ZX279132（非 133 子目标）
- `zte_g7715v5` 的 profile 里 `IMAGES :=` 显式留空，SPI-NAND 分区待
  SecBoot 验证

固件内容可用 `unsquashfs` 抽查。例：验证 G7615V2 的 WiFi 驱动是否打入：

```bash
tar xf bin/targets/zte/zx279133/immortalwrt-zte-zx279133-zte_g7615v2-squashfs-sysupgrade.bin
unsquashfs -l -d /dev/null sysupgrade-*/root | grep -E "mt_wifi\.ko|mt7916"
```

应能看到 `lib/modules/7.3.7/mt_wifi.ko` 与 `lib/firmware/mt7916_patch_e1_hdr.bin`。

---

## 四、常见故障

### `kmod-fs-nfs-common-rpcsec is missing dependencies: krb5.ko`

内核 7.3 把 krb5 拆成独立模块，上游 FILES 未更新。已由
`fix-kernel-7.3-krb5-module.patch` 修正，确认补丁已应用即可。

### `module ... is missing` 导致 package/kernel/linux 整体失败

同类问题，内核 7.3 把 `lib/` 下代码移进子目录（`math/` `crc/` `crypto/`）。
已由 `fix-kernel-7.3-crc-paths.patch` 与 `fix-kernel-7.3-netfs-module.patch`
修正。

### `PACKAGE_xxx: recursive dependency detected!`

kconfig 的既有告警，涉及 softethervpn5、tinyfecvpn、uanytun、kmod-vhost-net
等与光猫无关的包。**不影响构建**，`defconfig` 仍会正常写出配置。

### `unbound variable: GITHUB_OUTPUT` / `ZWRT_DEVICES`

已修复：CI 专用变量现在都有 `${VAR:-默认值}` 兜底，本地直跑不再中断。

### 镜像打包报 `firewall-...: conflicts: firewall4-...[uci-firewall=...]`

两个包都 `PROVIDES:=uci-firewall` 且版本号不一致。`gen-config.py` 已显式
关闭旧版 `firewall`，`validate-config.sh` 会二次确认。

### `.config` 里出现 `luci-app-passwall_INCLUDE_Xray=y` 但没装 passwall

上游 `default y` 在 aarch64 上默认开启子选项。本体未选中时它们不产出包，
但会误导配置审查。`validate-config.sh` 现在会自动清理这类 `_INCLUDE_`
孤立项。

注意 `knot-resolver_dnstap=y` **不在此列**：它是上游源码的编译开关
（`default y` 且不依赖本体包），关掉会改变源码编译行为。

---

## 五、增量构建

改动机型定义或软件包后，不必重来一遍：

```bash
# 只重新生成配置
python3 scripts/gen-config.py zwrt
bash scripts/validate-config.sh zwrt

# 只重编某个包
cd zwrt && make package/zte/luci-app-zte-pon/compile V=s

# 只重编内核
make target/linux/compile V=s

# 重新出镜像
make target/install V=s
```

但**不要**在增量构建后混用新旧 kmod——vermagic 变了的话，旧 kmod 装不进
新镜像。改过内核配置就重跑完整 `make world`。

---

## 六、与 CI 的差异

| 项目 | CI | 本地 |
| :--- | :--- | :--- |
| 磁盘准备 | `free-disk.sh` 删预装 SDK | 通常不需要 |
| 工具链 | 复用 SDK 缓存 | 首次全编，之后增量 |
| 源码包 | 每次直连下载（约 1.2 GB） | 保留 `dl/` 跨次复用，慢时走镜像 |
| 并行度 | 受运行器核数限制 | 可用 `nproc` 全开 |
| 日志 | 上传为 artifact | 落在本地，便于反复比对 |

CI 不缓存 `dl/`：完整构建后该目录接近 10 GiB，会占满公开仓库的
Actions 缓存配额，把真正省时间的 SDK 工具链缓存挤出去。运行器在境外，
直连下载约 1.2 GB 更划算。本地仍应保留 `dl/`。

其余脚本完全共用，本地跑通即代表 CI 逻辑无误。

# 本地构建指南

在自有 Linux 机器上复现整套 CI 流程，用于快速验证改动、定位 CI 失败原因、
或不经 Gitea Actions 调度，直接在本地手动构建固件。

本机实测环境：Ubuntu 24（Unraid 上的 LXC 容器），40 核 / 62 GB 内存，
`/` 可用 202 GB。早期默认裁剪配置下，单次完整 `make world` 约 34 分钟；现在脚本固定
全量编译全部可选软件包与内核模块，并打包 SDK、ImageBuilder 与独立工具链，耗时与
磁盘占用会明显更高，首次本地构建请预留充足时间与空间。

---

## 一、前置条件

### 磁盘

上游当前 next/v4.0 共两个 target、36 款机型（`zte/zx279133` 32 款、`zx279131/generic` 4 款）；其中 `ruijie_t60g` 暂时停建，本仓库实际构建其余 35 款（32 + 3），
必须分别生成配置和构建。下面是 master 时代单 target 全量构建的历史占用，仅作磁盘规划参考：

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
`squashfs-tools`、`upx-ucl` 等，以及全量模式构建 BPF 工具链所需的宿主
`clang`、`llvm`。缺任何一项都会在工具链阶段才报错，提前装好能省一轮排查。

### 网络

在自建 Linux 机上直接访问部分上游可能不稳定，需要注意三点：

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

## 最短路径

已经准备好宿主机依赖、磁盘与网络的 Linux / WSL 环境，可按下式快速完成一次构建；
首次构建、验收与排错仍请阅读后文完整流程。这里直接从上游 `next` 克隆，需要可追溯的
构建时，请改为按第二节第 1 步先固定提交。以下命令均在**仓库根目录**执行：

```bash
# 1. 准备源码树（上游 next；需要 AURORA_THEME_REPO / AURORA_CONFIG_REPO / LUCKY_REPO）
git clone --depth 1 --branch next https://github.com/fxfall/ZWRT.git zwrt
export AURORA_THEME_REPO=https://github.com/eamonxg/luci-theme-aurora.git
export AURORA_CONFIG_REPO=https://github.com/eamonxg/luci-app-aurora-config.git
export LUCKY_REPO=https://github.com/gdy666/luci-app-lucky.git
bash scripts/prepare-tree.sh zwrt
bash scripts/aurora-default-theme.sh zwrt
bash scripts/apply-patches.sh zwrt
bash scripts/setup-host-llvm.sh zwrt
bash scripts/install-firmware-signing-key.sh zwrt

# 2. 生成配置（一次只能编一个 target；另一个 target 用独立源码树/输出目录）
export ZWRT_TARGET=zte/zx279133        # 或 zx279131/generic
export EXTRA_PACKAGES="luci-app-prism luci-app-fwupdate luci-theme-aurora luci-app-aurora-config luci-app-lucky lucky"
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

---

## 二、完整流程

以下命令都在仓库根目录执行，`zwrt` 是 ZWRT 源码目录。

### 1. 检出源码（固定到具体提交）

```bash
# 先把分支名解析成 40 位哈希，避免编译数小时内上游漂移
SHA=$(git ls-remote https://github.com/fxfall/ZWRT.git refs/heads/next | cut -f1)
git init zwrt
git -C zwrt remote add origin https://github.com/fxfall/ZWRT.git
git -C zwrt fetch --depth 1 origin "$SHA"
git -C zwrt checkout --detach "$SHA"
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
bash scripts/setup-host-llvm.sh zwrt
```

上游 next（v4.0）已修复 master 时代内核 7.3 的 kmod FILES/DEPENDS 缺陷和
distfeeds target 源问题，对应的四个旧补丁已删除。`scripts/patches/` 下当前保留：

- **补齐 `BuildPackage` 调用**（`fix-luci-missing-buildpackage.patch`）：next 有
  13 个 luci 包（含本仓库额外使用的 `luci-app-fwupdate` 与 `luci-app-zte-iptv`）
  只有注释没有真正的 `$(eval $(call BuildPackage,...))`，包系统扫不到它们，
  镜像打包会直接失败。
- **移除 `luci-theme-design`**（`remove-luci-theme-design.patch`）：它被写死在
  `zte` 与 `zx279131` 的 `DEVICE_PACKAGES` 里，只改 `.config` 会被 `defconfig`
  拉回。补丁同时删掉把默认主题指向 design 的 `99-zx279133-theme`。
- **版本显示去重**（`fix-version-display-duplicate-hash.patch`）：去掉 base-files 的
  `DISTRIB_DESCRIPTION`、`/etc/banner` 与 os-release `OPENWRT_RELEASE` 末尾由上游 `%C` 追加的
  `r0-<短哈希>`。`gen-config.py` 同时固定 `CONFIG_VERSION_FILENAMES=y`、关闭
  `CONFIG_VERSION_CODE_FILENAMES`，所以系统主显示与镜像文件名只保留版本号中的一段短哈希。
  `DISTRIB_REVISION`、`/etc/openwrt_version`、`BUILD_ID` 等内部字段及 fwupdate 解析逻辑不变。
- **固件在线升级验签**：`fix-fwupdate-verify-signed-releases.patch` 让 `fwupdate`
  依赖 `usign`，按内置 Ed25519 公钥验证签名清单，**按运行目标的 `DISTRIB_TARGET`
  选择 `profiles.json` 或 `profiles-<目标ID>.json`**，兼容解析 v4.0 与旧 Weekly
  版本串，并按本机板名选择镜像。紧随其后的铺设脚本把仓库公钥写入 `fwupdate` 包；
  公钥内容单独存放，轮换时只需替换 `keys/firmware-signing.pub`，不必重写补丁。

补丁脚本是幂等的：已应用则跳过，上游改动导致冲突则明确报错而非静默跳过。

同一代码块中的 `setup-host-llvm.sh` 会把宿主机上的 `clang`、`llc`、`opt`、`llvm-dis`、
`llvm-strip` 登记为源码树的预编译 BPF 工具链：生成 `llvm-bpf/.llvm-version`，并把
`llvm-bpf/bin` 链接到宿主 LLVM 的 bin 目录，Kconfig 因而选择 `USE_LLVM_PREBUILT`。
**每次全量构建都必须执行这一步**：`CONFIG_ALL` 会选中依赖 eBPF 的包并触发
`NEED_BPF_TOOLCHAIN`，未登记时上游默认从源码编译一整份 `llvm-bpf`（实测 60–86 分钟，
会显著拖长从零构建）。登记不改变任何软件包选择，`validate-config.sh` 会拦截回落到
`CONFIG_USE_LLVM_BUILD` 的配置。

### 5. 生成配置

```bash
export ZWRT_TARGET=zte/zx279133   # 另一个 target 用 zx279131/generic
export EXTRA_PACKAGES="luci-app-prism luci-app-fwupdate \
luci-theme-aurora luci-app-aurora-config luci-app-lucky lucky"
python3 scripts/gen-config.py zwrt
```

`gen-config.py` 一次只生成一个 target 的 `.config`（OpenWrt 的 TARGET 是 Kconfig
单选，写两个只会保留最后一个）；不设 `ZWRT_TARGET` 时默认 `zte/zx279133`。
工作流用 `python3 scripts/gen-config.py --matrix zwrt` 得到需要构建的 target 列表，
再对每个矩阵项设置 `ZWRT_TARGET` 分别调用。

IPTV 套件不通过 `EXTRA_PACKAGES` 传入：`gen-config.py` 固定把 `luci-app-zte-iptv`、
`luci-i18n-zte-iptv-zh-cn` 及依赖 `zte-iptv-msd`、`zte-iptv-omcproxy` 写成 `=m`，
仅由 per-device 列表安装到光口机型；三款无光口纯路由器（SR1010、SR1010 Max、SR7420）
不会安装。即使本地旧命令仍把 `luci-app-zte-iptv` 写进 `EXTRA_PACKAGES`，也只会按 `=m` 处理。

> **每个 target 用独立源码树**：同一棵树先后切换 target 可以各自编过，但 OpenWrt 的
> `bin/packages`、`build_dir` 是跨配置共享的，第二个 target 的产物可能带上前一目标残留的
> 包（实测同一树先 zte 后 zx279131，feeds 包计数从 243 变为 246）。CI 的矩阵 job 使用
> 相互独立的干净环境，本地要得到可复现的每目标归档，也应为两个 target 各准备一份
> 源码树（或至少 `make dirclean` 后重新 prepare）。

配置行为与环境变量：

| 变量 | 默认 | 作用 |
| :--- | :--- | :--- |
| `ZWRT_TARGET` | `zte/zx279133` | 本次构建的 target：`zte/zx279133` 或 `zx279131/generic` |
| `DEVICES_INPUT` | 空 | 仅本地调试可选：只编指定机型（空格分隔），留空为当前 target 全部；不能混入另一 target 的 slug；CI 始终留空，构建全部机型 |
| `EXTRA_PACKAGES` | 空 | 每台设备额外追加并安装的软件包（空格分隔） |

`gen-config.py` 始终生成全量配置：全部机型、全部可选内核模块与用户态软件包，并同时打包
SDK、ImageBuilder 与独立工具链；不再有 `BUILD_ALL_PACKAGES` / `BUILD_ALL_KMODS` 开关。
上游 next 已修复 master 时代内核 7.3 的 kmod 声明缺陷，全量编仍会拉入大量与光猫无关的
模块并拖长构建；本地调试可自行用 `DEVICES_INPUT` 缩小机型范围，但包与工具链范围仍为全量。
版本号环境变量 `ZWRT_SHA_SHORT`、`BUILD_DATE` 仍必须提供（CI 自动写入）。

### 6. 校验配置并 defconfig

```bash
export ZWRT_TARGET=zte/zx279133   # 与生成配置时相同
export ZWRT_DEVICES="<gen-config 打印出的机型列表>"
bash scripts/validate-config.sh zwrt
```

该脚本做以下校验与整理：

1. `make defconfig` 展开完整配置，并确认全量开关（`CONFIG_ALL`、`CONFIG_ALL_NONSHARED`、`CONFIG_ALL_KMODS`、`CONFIG_SDK`、`CONFIG_IB`、`CONFIG_MAKE_TOOLCHAIN`）仍为 `y`
2. 确认没有回落到从源码编译 `llvm-bpf`（`CONFIG_USE_LLVM_BUILD`），且预编译 BPF 工具链可执行
3. 确认 `EXTRA_PACKAGES` 没被依赖裁剪、IPTV 四包均为 `=m` 且只追加到光口机型，确认 `luci-theme-design` 确实缺席；按 `ZWRT_TARGET` 统计实际启用的机型符号
4. 确认 `usign` 被选中且 `fwupdate` 的内嵌公钥已经铺设
5. 确认防火墙只有 `firewall4`（`firewall` 与 `firewall4` 都
   `PROVIDES:=uci-firewall`，同时存在会让镜像打包报冲突）
6. 清理 defconfig 展开出的孤立子选项，再跑一次 defconfig 确认不回弹

`ZWRT_DEVICES` 在 CI 里由 `gen-config.py` 写入 `$GITHUB_ENV`；本地不设时
脚本会退化为只报告实际启用的机型数，不会失败。

### 7. 预下载源码

```bash
bash scripts/download-sources.sh zwrt
```

历史默认配置实测约 1.2 GB、117 个文件；全量配置会下载更多源码包。失败不会中断构建，但**必须看失败清单**——缺失的包会
拖到编译阶段才失败，届时日志里只有一行与真正原因相距很远的
`missing dependencies`。

若卡在 `raw.githubusercontent.com`，可同时设置代理前缀和自定义下载工具让脚本自动重试：

```bash
export RAW_GITHUB_PROXY=https://gh-proxy.com/
export DOWNLOAD_TOOL_CUSTOM="$PWD/scripts/download-tool.sh"
bash scripts/download-sources.sh zwrt
```

`download-sources.sh` 只有看到 `DOWNLOAD_TOOL_CUSTOM` 非空时才会把它作为
`CONFIG_DOWNLOAD_TOOL_CUSTOM` 传给 make；只设 `RAW_GITHUB_PROXY` 时，重试分支仍走原下载路径，
不会把 URL 改写到镜像。`build.sh` 也读取同一个变量，建议在本次构建环境中一并导出。脚本只对
声明了该域名的失败包逐包重试，不重跑整树；所有下载失败最终都退出 0，仍须查看警告与失败清单。
手动兜底也可以：下载同名文件放进 `dl/`，哈希须与 Makefile 的 `PKG_HASH` 一致。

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

因为全量开关固定打开，前面的 tools、toolchain、target/compile、package/compile 会从零产出
宿主机工具、交叉工具链、内核、全部用户态软件包与内核模块；最后的 target/install 还会打包
SDK、ImageBuilder 与独立工具链归档（位于 `bin/targets/<target>/` 下的 `*.tar.zst`）。整个流程
不复用上次的构建产物或缓存。

**为什么必须一次编完**：kmod 包依赖 `kernel (=<版本>~<vermagic>)`，而
vermagic 是内核配置的 md5。分两次编译会得到不同 vermagic，kmod 就装不进
镜像。这也是不能用「先编内核、再编软件包」拆分开跑的原因。

`build.sh` 的结果语义：

| `GITHUB_OUTPUT` 的 `rc` | 含义 | 脚本进程退出码与处理 |
| :---: | :--- | :--- |
| 0 | 完全成功 | 0，成功 |
| 1 | 关键产物缺失（无镜像、内核包、SDK、ImageBuilder 或独立工具链归档之一） | 1，构建失败 |
| 2 | 部分可选包失败，但镜像、内核与全部构建工具归档已产出 | 0，步骤成功并打印 warning，产物可用 |

`rc=2` 是写入 `GITHUB_OUTPUT` 的结果值，不是脚本进程退出码：本地直接运行只会看到退出 0。
只有 `rc=1` 等脚本进程失败才会触发工作流中的内核失败诊断步骤。区分三者是有意的：feeds 里
相当一批包（rust、net-tools、softethervpn 等）在较新工具链上本就编不过，与 ZTE 光猫无关；
但内核、镜像或任一构建工具归档缺失意味着本次全量构建不完整，产物不可用。

### 9. 收集与打包

```bash
export ZWRT_TARGET=zte/zx279133   # 或 zx279131/generic，单独一次构建/收集/打包
bash scripts/collect-images.sh zwrt "out/images/$ZWRT_TARGET"
bash scripts/pack-packages.sh zwrt "dist/$ZWRT_TARGET"
```

`collect-images.sh` 把该 target 的固件镜像、元数据以及 SDK、ImageBuilder、独立工具链归档
（`zwrt-sdk-*.tar.zst`、`zwrt-imagebuilder-*.tar.zst`、`zwrt-toolchain-*.tar.zst`）收进
`out/images/<target>/`。`pack-packages.sh` 为当前 target 产出两种形态：Release 用的
`tar.gz` 压缩包（文件名带 `<目标ID>`，内部结构与 OpenWrt 软件源一致），以及 ci-artifact
分支用的原始 `.apk`（`packages/` 与 `kmods/<内核版本>-<发布号>-<vermagic>/`）。

`compose-release.sh` 负责把多个目标目录展平并把上述 `.tar.zst` 一并列入发布清单与签名覆盖；
`publish-branch.sh` 按 `packages/<board>/<subtarget>/build-meta.env` 读取每个目标的 vermagic
后写入分支，但不会把只随 Release 发布的 SDK/ImageBuilder/工具链归档写进 `ci-artifact` 分支。
完整本地发布模拟可把两个目标产物放到同一根目录：`out/release/{images,packages}/<board>/<subtarget>/`。

### 10. 签名与验证发布（本地）

仅打包而不发布时不会自动签名。需要模拟发布时，使用独立的固件私钥
（不要把私钥写进仓库、构建产物或缓存）：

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

上游 next（v4.0）有两个独立 target，不能用一份 .config 同时完成。一次成功的
本地构建（以及 CI 对应矩阵 job）应满足：

- 针对的 `ZWRT_TARGET` 配置生成/校验通过，`.config` 里只有该 target 的 TARGET/SUBTARGET
  符号且实际启用的机型数与源码树可构建扫描结果一致（`zte/zx279133` 32 款、`zx279131/generic` 3 款；`ruijie_t60g` 暂时停建不计入）。
- `make world` 后对应输出目录 `bin/targets/<board>/<subtarget>/` 产出该 target 的镜像与
  `profiles.json`、`*.manifest`、`*.buildinfo`；无 sysupgrade 的仅内存版机型只有 `initramfs.itb` 属正常。
- `zwrt-packages-<目标ID>-*.tar.gz` 与 `zwrt-kmods-<目标ID>-*.tar.gz` 均存在；原始包目录
  `kmods/<内核版本>-<发布号>-<vermagic>/` 中每个 kmod 的 vermagic 与同目标镜像一致。
- `sha256sums.txt` 覆盖全部固件、压缩包、公钥与按目标的 profiles/buildinfo 元数据。

> 下表是 master 时代 14 机型单 target 全量构建的历史记录，**不是 next/v4.0 的验收数量**。
> v4.0 的 32 款机型分布在两个 target，且上游大量机型默认只出 initramfs，实际数量以
> 本次构建的 job 摘要、Release 清单与 `BUILD-INFO.md` 为准。

| 历史项目（master/14 机型口径） | 当时实测 |
| :--- | ---: |
| 机型镜像 `*-squashfs-sysupgrade.bin` | 12 个，每个约 30 MB |
| initramfs `*-initramfs.itb` | 14 个 |
| target 目录 apk | 162 个 |
| kmod 包 | 145 个 |
| feeds 包 | 177 个（base 138 / luci 29 / packages 10） |
| `bin/` 总占用 | 约 818 MB |

固件内容可用 `unsquashfs` 抽查；`bin/targets/zte/zx279133/` 与
`bin/targets/zx279131/generic/` 是两个独立输出目录，后者的文件名前缀为
`zwrt-v4.0-...-zx279131-generic-...`，前者中 ZX279132 机型的文件名按上游规则
带 `zx279132` 前缀但仍位于 `bin/targets/zte/zx279133/`。

## 四、常见故障

### 内核 kmod 的 `module ... is missing` / `krb5.ko` 依赖错误

master 时代内核 7.3 的 FILES/DEPENDS 问题（crc/math 子目录、netfs 内置、krb5 拆分）
已在上游 next 的 kmod 定义中修复，本仓库不再携带这些补丁。若在旧 master 源码上
复现，应改用 next 分支（`ref: next`）或从归档 tag 取回旧补丁，不要套用到 next。

### `CONFIG_PACKAGE_xxx 被 defconfig 裁剪掉了` / 缺少 luci 包

先确认 `scripts/apply-patches.sh zwrt` 已成功应用 `fix-luci-missing-buildpackage.patch`
（next 有 13 个 luci 包缺 `BuildPackage` 调用），并确认 `prepare-tree.sh` 已克隆外部主题
与 lucky 仓库、`feeds install -a` 成功。再检查该包在 `ZWRT_TARGET` 当前 target 是否受支持。

### `ZWRT_TARGET=... 不是受支持的 target` 或机型不属于当前 target

上游 next 的 `zte/zx279133` 与 `zx279131/generic` 互斥：设置正确的 `ZWRT_TARGET`，
不要在一个 `DEVICES_INPUT` 中混合两个 target 的机型。CI 会用
`gen-config.py --matrix` 自动拆成两个矩阵 job。

### `PACKAGE_xxx: recursive dependency detected!`

kconfig 的既有告警，涉及部分与本仓库固件无关的 feeds 包。**不影响构建**，
`defconfig` 仍会正常写出配置；以 `validate-config.sh` 的 `::error::` 为准。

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

## 五、增量构建

改动机型定义或软件包后，不必重来一遍：

```bash
# 只重新生成配置（确保 ZWRT_TARGET 与当前源码树/产物匹配）
export ZWRT_TARGET=zte/zx279133   # 或 zx279131/generic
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
| 磁盘准备 | 每次先清理上次残留，从空工作目录开始 | 通常不需要；复现 CI 前应清空构建树 |
| 工具链 | 每次从零重新编译，不复用缓存 | 首次全编，之后可增量复用本地产物 |
| SDK 与构建工具归档 | 随每次构建全量产出并进入 Release | 相同脚本产出；是否保留由本地目录决定 |
| 源码包 | 每次重新下载（不复用 `dl/`） | 保留 `dl/` 跨次复用，慢时走镜像 |
| 并行度 | 受可用并行度限制 | 可用 `nproc` 全开 |
| 日志 | 上传为 artifact | 落在本地，便于反复比对 |

CI 不使用任何跨次缓存：每次构建都清空 `zwrt/`、`out/`、`dist/` 等目录，重新下载源码包，
并重新编译工具链与全部软件包。本地调试可以保留构建树以加速增量构建；需要复现 CI 结果时
应从干净目录开始。其余脚本完全共用，本地跑通即代表 CI 逻辑无误。

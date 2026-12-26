# CI 流水线

本项目的固件和软件包构建已迁移至本地搭建的 Gitea Actions，以加快构建速度并减少公共资源占用。

自动化构建由 [`.gitea/workflows/zwrt-autobuild.yml`](../.gitea/workflows/zwrt-autobuild.yml) 编排，
具体构建逻辑放在 [`scripts/`](../scripts) 中，可脱离 Gitea Actions 在本地运行。

本文说明触发方式、提交固化、作业结构及构建退出码。签名与发布产物格式分别见
[签名与验签](SIGNING.md) 和 [发布产物与版本](RELEASES.md)。

---

## 一、触发方式

| 方式 | 说明 |
| :--- | :--- |
| 定时 | 每周一次。UTC 周一 18:00，即**北京时间周二 02:00** |
| 手动 | Gitea Actions 的 `workflow_dispatch`，可指定 ZWRT 引用、机型子集、编译范围、发布标签 |

> 定时任务用 `0 18 * * 1`（按星期）而不是 `0 18 */7 * *`（按每月第几天）。
> 后者会随月份重置，跨月时可能只隔 1 天或 3 天，并不是真正的 7 天周期。
>
> 工作流**不监听 push**：单次全量构建要一个多小时，每次提交都触发会白白消耗构建资源。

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
既拖长构建，也会因工具链版本、缺依赖等原因大批失败。包级细节见
[软件包选择与镜像定制](PACKAGE-SELECTION.md)。

全量模式还会选中 `bridger`、`qosify`、`unetd`（VXLAN）等依赖 eBPF 的包，它们会
`select NEED_BPF_TOOLCHAIN`。上游默认在 `tools/compile` 里从源码编译 `llvm-bpf`，
实测单个 target 就要 60–86 分钟，是 SDK 作业超时的根因。工作流在 SDK 与镜像作业
里都调用 [`scripts/setup-host-llvm.sh`](../scripts/setup-host-llvm.sh)，把
`install-deps.sh` 安装的宿主 LLVM 登记为预编译 BPF 工具链（`llvm-bpf/.llvm-version`
与 `bin` 链接），让 Kconfig 走 `BPF_TOOLCHAIN_PREBUILT`，不改变软件包选择，也无需
打开 `DEVEL`。`validate-config.sh` 会拦截回落到 `CONFIG_USE_LLVM_BUILD` 的配置。

---

## 二、提交固化

编译耗时数小时。若直接用分支名（默认 `next`）检出，期间上游推送新提交会导致：
产物与记录的哈希对不上，同一条工作流两次运行也可能编出不同的代码。

因此构建开始前会先执行 [`scripts/resolve-commit.sh`](../scripts/resolve-commit.sh)，
用 `git ls-remote` 把 `ref` 输入解析成 40 位提交哈希，后续检出与记录一律使用该哈希。

解析支持分支名、附注标签（`^{}` 解引用到提交）、轻量标签与完整哈希；
已是完整哈希时跳过网络查询。解析失败会直接终止工作流，而不是退回分支名。

该哈希会显示在 Release 说明与 `ci-artifact` 分支的 `BUILD-INFO.md` 中。

工作流同时把 Aurora 主题、Aurora 配置界面与 Lucky 三个外部仓库固定到各自 workflow
环境变量中的提交，避免同一 ZWRT 提交在不同时间拉入不同的外部源码；本地构建对应变量
见 [本地构建指南](LOCAL-BUILD.md)。

---

## 三、作业结构

四个 job，`prepare` 只做一次性解析，`build-sdk` 与 `build` 按 target 矩阵并行，`publish` 汇总：

| job | 超时 | 职责 |
| :--- | ---: | :--- |
| prepare 解析提交与构建目标 | 默认 | 解析唯一的 ZWRT 提交 sha；检出源码扫描两个 target 的机型定义，`gen-config.py --matrix` 输出本次需要构建的 target 列表，并计算北京时间日期 |
| build-sdk 构建 SDK 工具链（矩阵） | 180 分钟 | 每个 target 分两步编宿主机工具与交叉工具链，把 `staging_dir` 打包进 Actions 缓存；命中缓存时直接复用。宿主 LLVM 作为预编译 BPF 工具链，不编 `llvm-bpf` |
| build 构建镜像与软件包（矩阵） | 350 分钟 | 每个 target 独立检出、准备、配置、编译、打包、上传 artifact；解压缓存并注入工具链 stamp，跳过工具链重编；BPF 软件包用宿主 LLVM 编译 |
| publish 发布 Release 与产物分支 | 60 分钟 | 下载全部 target 的 artifact、展平并隔离同名元数据、生成校验和、签名、创建 Gitea Release，并推送固件与原始 `.apk` 到 `ci-artifact` 分支 |

`timeout-minutes` 是 Actions 的 job 级上限，拆分步骤本身不会重置计时。
为避免单点超时：一是去掉全量模式下的 `llvm-bpf` 源码编译（约 60–86 分钟）；
二是把 SDK 的宿主机工具与交叉工具链拆成两个步骤，各自耗时与失败点在日志里一目了然；
三是 SDK job 留出 180 分钟余量，并移除矩阵 job 内重复的提交解析与日期计算，统一使用
`prepare` 的输出。镜像与软件包仍必须在同一个 `make world` 里产出（vermagic 约束），
所以 build job 保持单次编译和 350 分钟上限。

为什么按 target 矩阵：上游 next/v4.0 的 `zte/zx279133` 与 `zx279131/generic`
是 OpenWrt Kconfig 里互斥的 TARGET（choice），同一份 `.config` 只能启用其中一个；
并且两个 target 的内核 `.config` 不同，vermagic 与 kmod 包也不同，必须分别构建、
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
`publish-branch.sh` 按目标读取后放到 `targets/<board>/<subtarget>/kmods/<三段名>/`。

发布步骤合并在一个 job 里：两件事都要下载同一批 artifact、读同一批
`build-meta.env`，拆开等于把相同的准备重复一遍，摘要也会各写一半。

源码包（`zwrt/dl`）**不写入 Actions 缓存**：完整构建后它接近 10 GiB，压缩与保存成本高，
还会挤占 SDK 工具链的缓存配额。构建 job 仅用 `actions/cache/restore` 尝试恢复已有或
手工放入的精简缓存，通常是快速 miss，不会保存新缓存。

---

## 四、构建退出码

[`build.sh`](../scripts/build.sh) 用退出码区分三种结果，工作流据此决定是否继续：

| 码 | 含义 | 工作流行为 |
| :---: | :--- | :--- |
| 0 | 完全成功 | 继续发布 |
| 1 | 关键产物缺失（无镜像或无内核包） | 该 target 构建失败 |
| 2 | 部分包失败，但镜像与内核已产出 | 继续发布，标记 warning |

区分 1 与 2 是有意的：feeds 里相当一批包在较新工具链上本就编不过，与 ZTE 光猫无关；
但内核或镜像缺失意味着产物不可用，必须让工作流红掉，而不是靠 warning 静默过去。

---

## 五、脚本与目录分工

```text
.
├── .gitea/workflows/zwrt-autobuild.yml   # Gitea Actions 工作流编排（只负责调用脚本）
├── scripts/                              # 构建逻辑，可脱离 CI 单独运行
│   ├── install-deps.sh                   # 将 apt 切到中科大镜像并安装宿主编译依赖
│   ├── configure-apt-mirror.sh           # 将 Ubuntu apt 源切换到中科大镜像
│   ├── configure-github-proxy.sh         # 将 GitHub Git 访问配置到 gh-proxy.com
│   ├── configure-cargo-mirror.sh         # 配置中科大 crates.io 稀疏索引
│   ├── checkout-zwrt.sh                  # 按固定提交浅克隆上游 ZWRT，失败自动重试
│   ├── setup-host-llvm.sh                # 把宿主 clang/LLVM 登记为预编译 BPF 工具链
│   ├── resolve-commit.sh                 # 把 ZWRT 引用固化为提交哈希
│   ├── prepare-tree.sh                   # 克隆外部软件包仓库、更新安装 feeds
│   ├── aurora-default-theme.sh           # 把 Aurora 设为默认 LuCI 主题
│   ├── apply-patches.sh                  # 应用 scripts/patches/ 下的上游修正补丁
│   ├── patches/                          # luci 与 fwupdate 的上游修正补丁
│   ├── gen-config.py                     # 扫描机型、生成 .config、清理孤立子选项
│   ├── validate-config.sh                # 校验配置并执行 defconfig
│   ├── download-tool.sh                  # 下载工具：GitHub 文件走 gh-proxy.com，其余按原地址
│   ├── download-sources.sh               # 预下载源码包（失败时列出清单，可经镜像重试）
│   ├── build.sh                          # make world
│   ├── diagnose-kernel.sh                # 编译失败时单线程重跑内核以定位真实错误
│   ├── collect-images.sh                 # 收集固件镜像
│   ├── pack-packages.sh                  # 打包软件包与内核模块仓库
│   ├── compose-release.sh                # 展平产物、生成校验和与说明
│   ├── build-usign-host.sh               # 编译锁定提交的 usign，供宿主机签名/验签
│   ├── sign-release.sh                   # 用 Ed25519 私钥签名发布校验清单
│   ├── verify-release.sh                 # 验证发布签名、清单覆盖范围与 SHA-256
│   ├── install-firmware-signing-key.sh   # 把固定公钥铺进 fwupdate 包供镜像内嵌
│   ├── publish-release.sh                # 通过 Gitea API 创建或替换 Release
│   ├── publish-branch.sh                 # 推送产物到 ci-artifact 分支
│   └── prune-branches.sh                 # 通过 Gitea API 清理历史 ci-artifact 分支
├── keys/
│   └── firmware-signing.pub              # 固件发布验签公钥（仅公钥，私钥不入库）
├── tests/                                # 离线回归：发布签名、多目标产物、IPTV 隔离、全量包冲突、工作流摘要、宿主 LLVM 登记、停建机型
├── docs/                                 # 使用、开发与维护文档，导航见 README.md
├── .gitattributes                        # 锁定 LF 换行
├── LICENSE
└── README.md
```

`.gitea/workflows/zwrt-autobuild.yml` 只负责调用这些脚本；本地调试时可单独执行同一份
脚本，步骤与验收标准见 [本地构建指南](LOCAL-BUILD.md)。

# CI 流水线

本项目的固件和软件包构建已迁移至本地搭建的 Gitea Actions，以加快构建速度并减少公共资源占用。

自动化构建由 [`.gitea/workflows/zwrt-autobuild.yml`](../.gitea/workflows/zwrt-autobuild.yml) 编排，
具体构建逻辑放在 [`scripts/`](../scripts) 中，可脱离 Gitea Actions 在本地运行。

每次构建都从零全量进行：不使用任何跨次缓存，也不复用上次的源码树、工具链、SDK 或源码包；
每个 target 由单个 `build` job 跑完整 `make world`。本文说明触发方式、全量构建范围、提交固化、
作业结构及构建结果码。签名与发布产物格式分别见 [签名与验签](SIGNING.md) 和
[发布产物与版本](RELEASES.md)。

---

## 一、触发方式

| 方式 | 说明 |
| :--- | :--- |
| 定时 | 每周一次。UTC 周一 18:00，即**北京时间周二 02:00** |
| 手动 | Gitea Actions 的 `workflow_dispatch`，可指定 ZWRT 引用与发布标签 |

> 定时任务用 `0 18 * * 1`（按星期）而不是 `0 18 */7 * *`（按每月第几天）。
> 后者会随月份重置，跨月时可能只隔 1 天或 3 天，并不是真正的 7 天周期。
>
> 工作流**不监听 push**：单次全量构建耗时很长，每次提交都触发会白白消耗构建资源。

### 手动运行参数

| 参数 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `ref` | `next` | 要构建的 ZWRT 分支 / 标签 / 提交 |
| `release_tag` | 空 | 发布标签，留空则自动使用 `CI_<北京时间>` |

每次触发都会全量构建两个 target 的全部可用镜像（暂时停建的 `ruijie_t60g` 除外）、全部可选
用户态软件包与内核模块，并产出 SDK、ImageBuilder 与独立交叉工具链归档。不再提供机型子集、
全量包或全量内核模块的开关，`gen-config.py` 固定写入以下配置：

| 配置 | 作用 |
| :--- | :--- |
| `CONFIG_ALL=y` / `CONFIG_ALL_NONSHARED=y` | 编出 feeds 中全部可选用户态软件包（含非共享包） |
| `CONFIG_ALL_KMODS=y` | 编出全部可选内核模块 |
| `CONFIG_SDK=y` / `CONFIG_IB=y` / `CONFIG_MAKE_TOOLCHAIN=y` | 让 `make world` 的 `target/install` 阶段同时打包 SDK、ImageBuilder 与独立交叉工具链归档 |

全量编会拉入 feeds 里与光猫无关的包（rust、net-tools、softethervpn 等），其中一部分可能因
工具链版本、缺依赖等原因编译失败。`build.sh` 以 `IGNORE_ERRORS="n m"` 继续构建可选包，
但只有镜像、内核、SDK、ImageBuilder 与独立工具链全部产出时才允许以 warning 继续。
包级细节见 [软件包选择与镜像定制](PACKAGE-SELECTION.md)。

全量配置还会选中 `bridger`、`qosify`、`unetd`（VXLAN）等依赖 eBPF 的包，它们会
`select NEED_BPF_TOOLCHAIN`。上游默认在 `tools/compile` 里从源码编译 `llvm-bpf`，
实测单个 target 就要 60–86 分钟。工作流在 `build` job 里调用
[`scripts/setup-host-llvm.sh`](../scripts/setup-host-llvm.sh)，把 `install-deps.sh`
安装的宿主 LLVM 登记为预编译 BPF 工具链（`llvm-bpf/.llvm-version` 与 `bin` 链接），
让 Kconfig 走 `BPF_TOOLCHAIN_PREBUILT`，不改变软件包选择，也无需打开 `DEVEL`。
`validate-config.sh` 会拦截回落到 `CONFIG_USE_LLVM_BUILD` 的配置，并确认前述全量开关
在 `defconfig` 之后仍然开启。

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

三个 job：`prepare` 只做一次性解析，`build` 按 target 矩阵并行地从零全量构建，`publish` 汇总并发布：

| job | 超时 | 职责 |
| :--- | ---: | :--- |
| prepare 解析提交与构建目标 | 默认 | 解析唯一的 ZWRT 提交 sha；检出源码扫描两个 target 的机型定义，`gen-config.py --matrix` 输出本次需要构建的全部 target 列表，并计算北京时间日期 |
| build 从零全量构建（矩阵） | 720 分钟 | 每个 target 在清理过残留的独立工作目录中检出、准备、配置，然后由一次完整 `make world` 从宿主机工具与交叉工具链开始编译：产出全部机型镜像、全部可选内核模块与用户态软件包，并在 `target/install` 阶段打包 SDK、ImageBuilder 与独立工具链归档；随后收集归档、打包软件包仓库并上传 artifact |
| publish 发布 Release 与产物分支 | 180 分钟 | 下载全部 target 的 artifact、展平并隔离同名元数据、生成校验和、签名、创建 Gitea Release（固件、软件包与 SDK/ImageBuilder/工具链归档），并把固件、元数据与软件源推送到 `ci-artifact` 分支 |

`timeout-minutes` 是 Actions 的 job 级上限。`build` 已不再拆分 SDK 作业或复用编译缓存，
一次全量 `make world` 包含工具链、全部软件包、镜像及构建工具归档，因此给出 720 分钟上限；
`publish` 因需上传、签名较大的全量归档，保留 180 分钟上限。

**为什么必须一次 `make world`**：kmod 包依赖 `kernel (=<版本>~<vermagic>-<发布号>)`，
vermagic 是内核 `.config` 的 md5。分两次编译会得到不同 vermagic，kmod 便装不进镜像，
因此镜像、软件包、内核模块与 SDK/ImageBuilder/工具链归档必须在同一次编译中产出。

为什么按 target 矩阵：上游 next/v4.0 的 `zte/zx279133` 与 `zx279131/generic`
是 OpenWrt Kconfig 里互斥的 TARGET（choice），同一份 `.config` 只能启用其中一个；
并且两个 target 的内核 `.config` 不同，vermagic 与 kmod 包也不同，必须分别构建、
分别打包、在 Release 与 `ci-artifact` 分支里按目标区分。工作流不再接收机型子集输入，
每次矩阵都包含所有仍可构建的 target；暂时停建的机型由 `gen-config.py` 排除。

**每次从零构建**：工作流不使用 `actions/cache`，也不下载任何 SDK 预编译缓存、源码包缓存
或注入工具链 stamp。`build` job 在检出源码前先执行清理步骤，删除工作区中的 `zwrt`、`out`、
`dist`、旧发布暂存目录与 `build.log`；随后 [`checkout-zwrt.sh`](../scripts/checkout-zwrt.sh)
从固定提交重新浅克隆上游，[`prepare-tree.sh`](../scripts/prepare-tree.sh) 重新拉取外部仓库与
feeds，[`download-sources.sh`](../scripts/download-sources.sh) 在空的 `zwrt/dl` 上重新下载
源码包，完整 `make world` 重新编译宿主机工具、交叉工具链、全部软件包与全部镜像。
`publish` job 每次也强制重新编译 usign，不复用 `$RUNNER_TEMP` 中可能遗留的可执行文件。

所有 job 通过 `needs.prepare.outputs.sha` 使用同一个 ZWRT 提交，避免各 job 解析到不同 commit。
矩阵设置 `fail-fast: false`，一个 target 失败不取消另一个，便于同时看到两边结果；`publish`
要求 `build` 矩阵整体成功。

每个 target 的 artifact 名为 `images-<目标ID>`（固件、元数据及 SDK/ImageBuilder/工具链
`.tar.zst` 归档）、`packages-<目标ID>`（软件包与内核模块仓库的压缩包和原始包）、
`log-build-<目标ID>`。不再有 `sdk-<目标ID>` 缓存 artifact。`packages` artifact 内用
`<board>/<subtarget>/build-meta.env` 记录各自的内核版本、发布号与 vermagic，
`publish-branch.sh` 按目标读取后放到 `targets/<board>/<subtarget>/kmods/<三段名>/`。

发布步骤合并在一个 job 里：两件事都要下载同一批 artifact、读同一批 `build-meta.env`，
拆开等于把相同的准备重复一遍，摘要也会各写一半。

`publish` 先执行 `cp -al assets release-assets`，在硬链接副本上展平、生成校验和并签名；
随后从原件 `assets` 生成 `staging` 并推送分支。硬链接只新增目录项，不复制大文件内容，
`compose-release.sh` 的 `mv` 也只调整 `release-assets` 中的目录项，因此原件的硬链接不受影响。
Release 发布失败时仍可用 `assets` 继续发布分支；任务摘要中的 `images` 分支文件数会排除
只随 Release 发布的 `.tar.zst` 归档。

手动输入的 `release_tag` 经环境变量 `RELEASE_TAG_INPUT` 传入发布步骤，并由脚本校验为
字母、数字、点、下划线、斜杠和短横线组成的标签；`ref` 只经 `resolve-commit.sh` 解析，
不会直接拼进 shell 命令。

---

## 四、构建结果与输出码

[`build.sh`](../scripts/build.sh) 把结果写入 Actions 输出文件 `GITHUB_OUTPUT` 的 `rc` 字段；
脚本进程退出码只有 0 和 1。工作流根据 `rc` 与步骤结果决定后续行为：

| `GITHUB_OUTPUT` 的 `rc` | 含义 | 脚本进程退出码 | 工作流行为 |
| :---: | :--- | :---: | :--- |
| 0 | 完全成功 | 0 | 继续发布 |
| 1 | 关键产物缺失（无固件镜像、内核包、SDK、ImageBuilder 或独立工具链归档之一） | 1 | 该 target 构建失败，不进入发布；诊断步骤在构建步骤失败时运行 |
| 2 | 部分可选软件包失败，但镜像、内核与全部构建工具归档已产出 | 0 | 步骤仍成功并标记 warning，继续发布；不触发失败诊断 |

区分 1 与 2 是有意的：feeds 里相当一批包在较新工具链上本就编不过，与 ZTE 光猫无关；
但内核、镜像或任一构建工具归档缺失意味着本次全量构建不完整，必须让工作流红掉，
而不是靠 warning 静默过去。`diagnose-kernel.sh` 的条件是 `failure() && steps.build.outcome == 'failure'`，
只在构建步骤失败（通常为 `rc=1`）时运行，`rc=2` 不会触发。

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
│   ├── patches/                          # luci、fwupdate 与版本显示的上游修正补丁
│   ├── gen-config.py                     # 扫描机型、生成固定的全量 .config、清理孤立子选项
│   ├── validate-config.sh                # 校验配置（含全量开关）并执行 defconfig
│   ├── download-tool.sh                  # 下载工具：GitHub 文件走 gh-proxy.com，其余按原地址
│   ├── download-sources.sh               # 预下载源码包（失败时列出清单，可经镜像重试）
│   ├── build.sh                          # 一次 make world，并校验镜像/内核/SDK/ImageBuilder/工具链齐全
│   ├── diagnose-kernel.sh                # 编译失败时单线程重跑内核以定位真实错误
│   ├── collect-images.sh                 # 收集固件镜像、元数据与 SDK/ImageBuilder/工具链归档
│   ├── pack-packages.sh                  # 打包软件包与内核模块仓库
│   ├── compose-release.sh                # 展平产物、生成校验和与说明（覆盖 *.tar.zst 归档）
│   ├── build-usign-host.sh               # 编译锁定提交的 usign，供宿主机签名/验签
│   ├── sign-release.sh                   # 用 Ed25519 私钥签名发布校验清单
│   ├── verify-release.sh                 # 验证发布签名、清单覆盖范围与 SHA-256
│   ├── install-firmware-signing-key.sh   # 把固定公钥铺进 fwupdate 包供镜像内嵌
│   ├── publish-release.sh                # 通过 Gitea API 创建或替换 Release
│   ├── publish-branch.sh                 # 推送固件与软件源到 ci-artifact 分支
│   └── prune-branches.sh                 # 通过 Gitea API 清理历史 ci-artifact 分支
├── keys/
│   └── firmware-signing.pub              # 固件发布验签公钥（仅公钥，私钥不入库）
├── tests/                                # 离线回归：全量配置、发布签名、多目标产物、IPTV 隔离、工作流摘要、宿主 LLVM 登记、停建机型
├── docs/                                 # 使用、开发与维护文档，导航见 README.md
├── .gitattributes                        # 锁定 LF 换行
├── LICENSE
└── README.md
```

`.gitea/workflows/zwrt-autobuild.yml` 只负责调用这些脚本；本地调试时可单独执行同一份
脚本，步骤与验收标准见 [本地构建指南](LOCAL-BUILD.md)。

---

## 六、工作流环境与镜像配置

工作流级环境变量集中写在 [`.gitea/workflows/zwrt-autobuild.yml`](../.gitea/workflows/zwrt-autobuild.yml)
的 `env` 中，用途如下：

| 配置 | 用途 |
| :--- | :--- |
| `ZWRT_REPOSITORY`、`ZWRT_REF` | 上游仓库与默认引用；`ref` 未指定时使用 `next` |
| `FORCE_UNSAFE_CONFIGURE="1"` | 允许以 root 运行 GNU tar 的 configure |
| `RAW_GITHUB_PROXY`、`DOWNLOAD_MIRROR` | GitHub 文件代理与 OpenWrt `download.pl` 的源码镜像 |
| `GOPROXY`、`GOSUMDB`、`NPM_CONFIG_REGISTRY`、`YARN_REGISTRY`、`PIP_INDEX_URL`、`PIP_TRUSTED_HOST` | Go、Node.js、Python 依赖的国内镜像 |
| `EXTRA_PACKAGES` | 传给配置生成脚本的固定追加包清单，具体包见 [软件包选择与镜像定制](PACKAGE-SELECTION.md) |
| `AURORA_THEME_REPO` / `AURORA_THEME_REF`、`AURORA_CONFIG_REPO` / `AURORA_CONFIG_REF`、`LUCKY_REPO` / `LUCKY_REF` | 三个外部仓库地址及其固定提交；`prepare-tree.sh` 按此拉取，保证同一 ZWRT 提交得到一致外部源码 |

各作业的环境变量与步骤职责：

- `prepare` 解析提交与北京时间日期，并检出上游扫描机型定义；不执行编译。
- `build` 设置 `ZWRT_SHA`、`ZWRT_SHA_SHORT`、`ZWRT_REF_RESOLVED` 与 `DOWNLOAD_TOOL_CUSTOM`；
  依次清理残留、检出仓库与上游、配置 apk 索引私钥、安装宿主依赖与预编译 BPF 工具链、准备
  feeds 与主题、应用补丁、安装固件验签公钥、生成并校验 `.config`、预下载源码、执行
  `make world`、收集归档、打包软件包并上传 artifact。编译失败时额外运行内核诊断步骤，
  该步骤不改变构建结论。各脚本的具体参数见 [构建与发布脚本参考](SCRIPTS.md)。
- `publish` 设置 `ZWRT_SHA`、`ZWRT_SHA_SHORT`，使用 `secrets.GITEA_TOKEN` 访问 Gitea API
  与推送分支、使用 `secrets.APK_SIGN_KEY` 仅用于构建作业的 apk 索引签名、使用
  `secrets.FIRMWARE_SIGN_KEY` 签名发布清单。准备 usign 的步骤每次以 `FORCE=1`
  重新编译 usign。密钥的生成、轮换与验签边界见 [签名与验签](SIGNING.md)。

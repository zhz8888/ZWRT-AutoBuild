# 脚本参考

本文逐一说明 `scripts/` 下全部脚本（25 个 `.sh` 与 `gen-config.py`，不含 `patches/` 补丁内容）的用途、用法、环境变量、关键流程、产物与失败语义。运行时序与作业编排见 [CI 流水线](CI-PIPELINE.md)，手工执行步骤见 [本地构建指南](LOCAL-BUILD.md)，补丁内容见 [上游修正补丁](UPSTREAM-PATCHES.md)。本文按当前实现整理；如注释或其它文档与源码不一致，以源码实际行为为准。

## 一、总览与通用约定

### 1.1 脚本一览

| 阶段 | 脚本 | 职责 | 主要调用者 |
| :--- | :--- | :--- | :--- |
| 宿主机环境 | [`configure-apt-mirror.sh`](../scripts/configure-apt-mirror.sh) | 将 Ubuntu 官方 apt 源改为中科大镜像 | `install-deps.sh` |
| 宿主机环境 | [`install-deps.sh`](../scripts/install-deps.sh) | 安装宿主编译依赖（含宿主 clang/LLVM） | 工作流 `build` job |
| 网络环境 | [`configure-github-proxy.sh`](../scripts/configure-github-proxy.sh) | 配置全局 Git 的 GitHub 加速 URL 重写 | 三个 job 均调用 |
| 网络环境 | [`configure-cargo-mirror.sh`](../scripts/configure-cargo-mirror.sh) | 配置 Cargo 中科大稀疏索引 | 三个 job 均调用 |
| 源码准备 | [`resolve-commit.sh`](../scripts/resolve-commit.sh) | 将分支/标签/引用解析为 40 位提交哈希 | `prepare` job |
| 源码准备 | [`checkout-zwrt.sh`](../scripts/checkout-zwrt.sh) | 按固定提交浅克隆上游，可重试 | `prepare`、`build` job |
| 源码准备 | [`prepare-tree.sh`](../scripts/prepare-tree.sh) | 克隆外部包仓库，执行 `feeds update/install` | `build` job、本地流程 |
| 源码准备 | [`aurora-default-theme.sh`](../scripts/aurora-default-theme.sh) | 写入 Aurora 默认主题的 uci-defaults 脚本 | `build` job、本地流程 |
| 源码准备 | [`apply-patches.sh`](../scripts/apply-patches.sh) | 幂等应用 `scripts/patches/*.patch` | `build` job、本地流程 |
| 源码准备 | [`install-firmware-signing-key.sh`](../scripts/install-firmware-signing-key.sh) | 将仓库公钥铺入 fwupdate 包 | `build` job、本地流程 |
| 配置 | [`gen-config.py`](../scripts/gen-config.py) | 生成单 target 全量 `.config`、矩阵、孤立子选项清理 | 工作流、`validate-config.sh`、本地流程 |
| 配置 | [`validate-config.sh`](../scripts/validate-config.sh) | `make defconfig` 后逐项校验配置、清理孤立子选项 | `build` job、本地流程 |
| 下载与构建 | [`setup-host-llvm.sh`](../scripts/setup-host-llvm.sh) | 将宿主 LLVM 登记为预编译 BPF 工具链 | `build` job、本地流程 |
| 下载与构建 | [`download-tool.sh`](../scripts/download-tool.sh) | `download.pl` 的自定义下载工具，GitHub 文件走前缀镜像 | 经 `DOWNLOAD_TOOL_CUSTOM` 由 make 调用 |
| 下载与构建 | [`download-sources.sh`](../scripts/download-sources.sh) | `make download` 预下载源码，失败时汇总并按需经镜像重试 | `build` job、本地流程 |
| 下载与构建 | [`build.sh`](../scripts/build.sh) | 执行一次 `make world` 并判定关键产物是否齐全 | `build` job、本地流程 |
| 下载与构建 | [`diagnose-kernel.sh`](../scripts/diagnose-kernel.sh) | 构建失败后单线程重跑内核或镜像打包目标以定位真实报错 | `build` job 的失败诊断步骤 |
| 收集与打包 | [`collect-images.sh`](../scripts/collect-images.sh) | 收集固件、元数据及 SDK/ImageBuilder/工具链归档 | `build` job、本地流程 |
| 收集与打包 | [`pack-packages.sh`](../scripts/pack-packages.sh) | 生成软件包/kmod 压缩包、原始包目录、索引和构建元数据 | `build` job、本地流程 |
| 发布准备 | [`compose-release.sh`](../scripts/compose-release.sh) | 展平发布目录、隔离同名元数据、生成校验和与发布说明 | `publish` job、本地发布模拟 |
| 签名验签 | [`build-usign-host.sh`](../scripts/build-usign-host.sh) | 从锁定提交编译宿主机 usign | `publish` job、`verify-release.sh`、测试 |
| 签名验签 | [`sign-release.sh`](../scripts/sign-release.sh) | 用 Ed25519 私钥签署 `sha256sums.txt` | `publish` job、本地签名 |
| 签名验签 | [`verify-release.sh`](../scripts/verify-release.sh) | 验证发布签名、清单覆盖范围与文件 SHA-256 | `publish` job、用户验签 |
| 发布 | [`publish-release.sh`](../scripts/publish-release.sh) | 经 Gitea API 创建或替换 Release | `publish` job |
| 发布 | [`publish-branch.sh`](../scripts/publish-branch.sh) | 推送固件、Target 包与 kmod 到 `ci-artifact` 分支 | `publish` job |
| 发布 | [`prune-branches.sh`](../scripts/prune-branches.sh) | 删除过旧的 `ci-artifact/*` 分支 | `publish` job |

### 1.2 通用约定

- **运行环境**：面向带 GNU 工具的 Linux（CI 为 Ubuntu 24.04）或 WSL。多数脚本依赖 `bash` 4+、`python3`、`git`、`curl`、GNU `find`/`sort`/`xargs` 等；`gen-config.py` 需 Python 3.10+（使用 `str | None`、`list[str]` 类型标注）。
- **Shell 选项**：除特别说明外，`.sh` 均使用 `set -euo pipefail`。`build.sh`、`download-sources.sh`、`diagnose-kernel.sh` 为自行捕获并解释 `make`/诊断结果，使用 `set -uo pipefail`（没有 `-e`），其失败语义见各自小节。
- **路径**：`<ZWRT 源码目录>` 参数通过 `cd … && pwd` 转成绝对路径，之后脚本可能 `cd` 进源码树；输出目录/日志参数若为相对路径，按**调用者执行脚本时的当前目录**解析。需要源码树存在的脚本在目录无效时会因 `cd` 失败退出（`build.sh` 的前置路径检查较弱，见其小节）。
- **Actions 输出**：写 `GITHUB_OUTPUT`/`GITHUB_ENV` 的脚本在本地直跑且未设置这些变量时，通常回退到 `/dev/null`，不会因 `set -u` 报未绑定变量；`gen-config.py` 仅在对应环境变量存在时写文件。`::error::`、`::warning::` 是 Gitea/GitHub Actions 工作流命令前缀，本地运行时只是普通输出。
- **破坏性目录操作**：`collect-images.sh`、`pack-packages.sh` 会 `rm -rf` 给定输出目录；`compose-release.sh` 会搬移文件并删除产物目录下全部子目录；`checkout-zwrt.sh` 会删除已存在的目标目录。这些脚本只拒绝有限的危险路径（根目录、当前目录、源码树/仓库根等），**必须传入专用目录或临时副本**，不要指向任何需要保留内容的现有目录。
- **CI 注入的公共环境**：工作流全局设置了 `ZWRT_REPOSITORY`、`ZWRT_REF`、`FORCE_UNSAFE_CONFIGURE`、`RAW_GITHUB_PROXY`、`DOWNLOAD_MIRROR`、`GOPROXY`/`GOSUMDB`、`NPM_CONFIG_REGISTRY`/`YARN_REGISTRY`、`PIP_INDEX_URL`/`PIP_TRUSTED_HOST`、`EXTRA_PACKAGES` 与 `AURORA_*`/`LUCKY_*` 仓库变量；`build` job 另设 `ZWRT_TARGET`、`ZWRT_SHA`、`ZWRT_SHA_SHORT`、`ZWRT_REF_RESOLVED`、`DOWNLOAD_TOOL_CUSTOM`、`BUILD_DATE`；`publish` job 另设 `ZWRT_SHA`、`ZWRT_SHA_SHORT`。这些变量中只有脚本实际读取的才在各小节列出；其余由 make、git、语言包管理器或下载脚本间接消费，编排见 [CI 流水线](CI-PIPELINE.md)。

## 二、宿主机环境与下载通道

### configure-apt-mirror.sh

源码：[scripts/configure-apt-mirror.sh](../scripts/configure-apt-mirror.sh)

- **用途**：把 Ubuntu 官方 `archive.ubuntu.com` / `security.ubuntu.com`（含 `us.` 等子域）的 `/ubuntu` 源地址改为 `https://mirrors.ustc.edu.cn/ubuntu/`，兼容 deb822 的 `ubuntu.sources` 与传统 `sources.list`。
- **用法**：`bash scripts/configure-apt-mirror.sh`，无位置参数。
- **环境变量**：`ZWRT_APT_ROOT` 可选（测试用），非空时把这些文件定位为 `$ZWRT_APT_ROOT/etc/apt/...` 且不用 `sudo`；为空时用 `sudo sed -i` 修改真实 `/etc/apt`。脚本未对此变量做默认值提示以外的处理。
- **流程**：
  1. 对 `sources.list.d/ubuntu.sources` 与 `sources.list`（存在才处理）分别记录改写前后 SHA-256，用 `sed -E -i` 只替换 URL 主机部分 `//([^/ ]+\.)?archive\.ubuntu\.com/ubuntu` 与 `//([^/ ]+\.)?security\.ubuntu\.com/ubuntu`，保留协议、路径和行内选项。
  2. 再扫描两个文件，若仍有以 `deb` 或 `URIs:` 开头且包含官方主机的行，则输出 `::error::` 并令脚本失败。
  3. 统计实际改写的文件数并打印结果。
- **输出/退出**：无产物文件（原地修改系统或测试根目录下的 apt 源文件）。全部已是中科大或无需改写时退出 0 并提示；改写成功退出 0；存在残留官方源退出 1；`sed`/`sha256sum` 等失败由 `set -e` 传播。
- **关系与注意**：由 `install-deps.sh` 首先调用；重复执行幂等。只处理上述两个文件，不改其它源文件或注释中的地址；残留检查只看未注释且以 `deb`/`URIs:` 开头的行。替换依赖 `archive.ubuntu.com/ubuntu`、`security.ubuntu.com/ubuntu` 的 URL 形态，其它官方路径不会被改写。

### install-deps.sh

源码：[scripts/install-deps.sh](../scripts/install-deps.sh)

- **用途**：在 Debian/Ubuntu 上安装 ZWRT 编译、镜像打包及全量 BPF 相关包所需的宿主机依赖。
- **用法**：文档推荐 `sudo bash scripts/install-deps.sh`，无参数。脚本内部对 `apt-get` 和清理命令显式使用 `sudo`，因此不加 `sudo` 也可运行（只要当前用户可免密/交互使用 sudo）。
- **环境变量**：无脚本自有变量；会调用 `configure-apt-mirror.sh`，因此该脚本的 `ZWRT_APT_ROOT` 若从环境带入仍会生效。
- **流程**：
  1. 调用同目录 `configure-apt-mirror.sh`。
  2. `sudo apt-get update -qq`，随后 `sudo apt-get install -y --no-install-recommends` 安装列表：`autoconf automake autopoint bc binutils bison bzip2 build-essential clang cmake cpio curl device-tree-compiler diffstat file flex gawk gettext gperf git help2man intltool libelf-dev libglib2.0-dev libgmp3-dev libltdl-dev libmpc-dev libmpfr-dev libncurses-dev libpython3-dev libreadline-dev libssl-dev libtool libyaml-dev libz-dev llvm lz4 ninja-build patch pkgconf python3 python3-docutils python3-ply python3-pyelftools rsync scons squashfs-tools subversion swig texinfo unzip upx-ucl wget xmlto xz-utils zlib1g-dev zstd`。
  3. `sudo apt-get clean` 并 `sudo rm -rf /var/lib/apt/lists/*`。
- **输出/退出**：仅 apt 输出与源切换日志；无仓库内产物。`set -euo pipefail` 下任一步失败即非零退出；清空 apt 索引列表是脚本末尾的预期行为。
- **关系与注意**：工作流在 `build` job 中调用一次；提供 `clang`/`llvm` 工具供 `setup-host-llvm.sh` 登记为预编译 BPF 工具链，从而避免全量配置触发耗时长的 `llvm-bpf` 源码编译。不安装 `usign`（由 `build-usign-host.sh` 编译），面向 Debian/Ubuntu 的 apt。

### configure-github-proxy.sh

源码：[scripts/configure-github-proxy.sh](../scripts/configure-github-proxy.sh)

- **用途**：给当前用户的全局 Git 配置增加 URL 重写规则，将 `https://github.com/` 的克隆/拉取经 `https://gh-proxy.com/` 加速。
- **用法**：`bash scripts/configure-github-proxy.sh`，无位置参数。
- **环境变量**：`RAW_GITHUB_PROXY`，默认 `https://gh-proxy.com/`；末尾仅允许一个斜杠差异（脚本会补成带 `/` 的形式）。规范化后必须严格等于 `https://gh-proxy.com/`，否则输出 `::error::`、退出 1 且不写配置。
- **流程**：执行 `git config --global --replace-all "url.${PROXY}https://github.com/.insteadOf" "https://github.com/"`，然后读回该值并打印确认。
- **输出/退出**：只修改当前用户 `~/.gitconfig`（`--global`），无其它产物；非法代理退出 1，git 配置失败由 `set -e` 传播。
- **关系与注意**：`prepare`/`build`/`publish` 三个 job 都先调用它。影响当前 `HOME` 下所有直接访问 `https://github.com/` 的 Git 操作（包括 `resolve-commit.sh` 的 `ls-remote`、`checkout-zwrt.sh` 的 fetch、`build-usign-host.sh` 的 fetch）。不设置 HTTP(S) 代理，也不处理非 Git 的 HTTP 下载；后者由 `download-tool.sh` 的独立环境变量控制。本地执行会在用户级 Git 配置留下全局重写规则。

### configure-cargo-mirror.sh

源码：[scripts/configure-cargo-mirror.sh](../scripts/configure-cargo-mirror.sh)

- **用途**：将 Cargo 的 `crates.io` 源替换为中科大稀疏索引。
- **用法**：`bash scripts/configure-cargo-mirror.sh`，无位置参数。
- **环境变量**：`CARGO_HOME`（默认 `${HOME}/.cargo`；`CARGO_HOME` 未设且 `HOME` 也未设时 shell 以参数展开错误退出）。`HOME` 用于定位默认目录。
- **流程**：
  1. 创建 `$CARGO_HOME`。
  2. 若 `config.toml` 已存在且**不含**标记行 `# ZWRT-CI cargo mirror: USTC crates.io sparse index`，先备份为同目录 `config.toml.zwrt-ci.bak`（覆盖旧备份）。
  3. 若该路径是目录，输出 `::error::` 退出 1。
  4. 整文件覆写 `config.toml`，内容为标记行、`[source.crates-io] replace-with = "ustc"`、`[source.ustc] registry = "sparse+https://mirrors.ustc.edu.cn/crates.io-index/"`。
- **输出/退出**：仅修改 Cargo 用户配置文件并打印路径，无仓库产物；错误由 `set -e` 或显式检查传播。
- **关系与注意**：三个 job 均调用。会覆盖已有 Cargo 配置（首次覆盖前保留一份 `.zwrt-ci.bak`）；已含标记时重跑也整文件重写，不合并后来加入的其它配置。只影响 Rust/Cargo 构建，不是通用网络代理。

### setup-host-llvm.sh

源码：[scripts/setup-host-llvm.sh](../scripts/setup-host-llvm.sh)

- **用途**：把宿主 LLVM 登记为 ZWRT 的预编译 BPF 工具链，让 Kconfig 走 `USE_LLVM_PREBUILT`，避免全量构建在 `tools/compile` 从源码编译整份 `llvm-bpf`。
- **用法**：`bash scripts/setup-host-llvm.sh <ZWRT 源码目录>`。
- **环境变量**：`HOST_LLVM_BIN` 可选（测试或显式指定），指向包含所需工具的 bin 目录；设置后只检查它。未设置时依次尝试：`command -v clang` 解析出的目录（`readlink -f` 后取 dirname），再按 shell 顺序尝试存在的 `/usr/lib/llvm-*/bin`。
- **流程**：
  1. 对候选目录检查 `clang`、`llc`、`opt`、`llvm-dis`、`llvm-strip` 五个可执行文件，选第一个全部满足的目录；找不到输出 `::error::` 并提示先运行 `install-deps.sh`，退出 1。
  2. 运行 `$LLVM_BIN/clang --version`，用 `sed` 提取形如 `version X.Y...` 的版本号（取首个），要求主版本为纯数字且 `>= 12`；否则输出 `::error::` 并退出 1。
  3. `rm -rf "$ROOT/llvm-bpf"`，重建 `llvm-bpf/`，建立绝对符号链接 `llvm-bpf/bin -> $LLVM_BIN`，把识别到的完整版本串写入 `llvm-bpf/.llvm-version`（带换行）。
- **输出/退出**：在 ZWRT 源码树内生成/替换 `llvm-bpf/bin`（符号链接）和 `llvm-bpf/.llvm-version`；成功退出 0，失败退出 1。参数缺失由 shell 报错非零退出；无效源码目录由 `cd` 报错退出。
- **关系与注意**：`build` job 在 `install-deps.sh` 之后、`make world` 之前调用；`validate-config.sh` 在 `CONFIG_USE_LLVM_BUILD=y` 时报错，在 `CONFIG_USE_LLVM_PREBUILT=y` 时检查上述五个工具可执行。它只登记工具链、不改变软件包选择；重跑会清掉已有 `llvm-bpf`（幂等）。仅验证 clang 版本，未逐一校验其余工具版本一致；`HOST_LLVM_BIN` 如为相对路径会生成相对符号链接，最好传绝对路径。

### download-tool.sh

源码：[scripts/download-tool.sh](../scripts/download-tool.sh)

- **用途**：作为 OpenWrt `download.pl` 的自定义下载工具（通过 `DOWNLOAD_TOOL_CUSTOM` 接入）：将 GitHub 文件 URL 加镜像前缀，其余 URL 原样转发给 curl，内容写标准输出，由 `download.pl` 重定向并校验哈希。
- **用法**：`bash scripts/download-tool.sh <URL>`（通常由 make/download.pl 调用，不需要人工直接跑）。
- **环境变量**：
  - `GITHUB_DOWNLOAD_PROXY` 优先；为空时取 `RAW_GITHUB_PROXY`；两者都空则所有 URL 直连。
  - 前缀末尾的一个 `/` 会被去掉，再以 `${PROXY}/${URL}` 拼接。
- **改写范围**：仅 `https://github.com/*`、`https://raw.githubusercontent.com/*`、`https://objects.githubusercontent.com/*`、`https://release-assets.githubusercontent.com/*`。其它主机（如源码镜像）不改写。
- **流程/退出**：`exec curl --fail --location --silent --show-error --connect-timeout 15 --retry 3 --retry-delay 2 "$URL"`；退出码即 curl 的退出码（HTTP 非 2xx、连接失败等均非零），不自行校验哈希、不写临时文件。无参数时 `${1:?}` 触发 shell 错误退出。
- **关系与注意**：CI 在 `build` job 的环境变量中把 `DOWNLOAD_TOOL_CUSTOM` 指向 `scripts/download-tool.sh`，`build.sh` 与 `download-sources.sh` 会在 `DOWNLOAD_TOOL_CUSTOM` 非空时把它作为 make 命令行变量 `CONFIG_DOWNLOAD_TOOL_CUSTOM=...` 传给 make，覆盖 `.config` 里的空值。**仅设 `RAW_GITHUB_PROXY` 而不让 make 使用本脚本，不会改变下载路径**：本脚本只读 `GITHUB_DOWNLOAD_PROXY`/`RAW_GITHUB_PROXY`。本脚本自身不限制代理必须是 gh-proxy.com（与 `configure-github-proxy.sh` 不同），可传任意前缀。

## 三、上游源码与补丁准备

### resolve-commit.sh

源码：[scripts/resolve-commit.sh](../scripts/resolve-commit.sh)

- **用途**：在流水线开始时把分支、标签或提交引用固定成 40 位提交哈希，供后续 checkout、构建与记录共用。
- **用法**：`bash scripts/resolve-commit.sh <仓库全名> <引用>`，例：`bash scripts/resolve-commit.sh fxfall/ZWRT next`。
- **环境变量**：`GITHUB_OUTPUT`（缺省 `/dev/null`）、`GITHUB_ENV`（缺省 `/dev/null`）。仓库地址固定拼为 `https://github.com/${1}.git`，不支持覆盖。
- **流程**：
  1. 若引用本身匹配 `^[0-9a-f]{40}$`（仅小写十六进制），直接使用，不访问网络。
  2. 否则依次对 `refs/heads/<引用>`、`refs/tags/<引用>^{}`（附注标签解引用到提交）、`refs/tags/<引用>`、原样 `<引用>` 执行 `git ls-remote`，取第一条非空结果的第一列；`stderr` 被丢弃，失败继续下一模式。
  3. 最终不是 40 位小写十六进制哈希时输出 `::error::` 并退出 1，不回退为分支名。
  4. `short` 取哈希前 12 位。
- **输出**：标准输出打印引用、40 位提交和短哈希；若设置 `GITHUB_OUTPUT`，追加 `sha=<40位>`、`short=<12位>`；若设置 `GITHUB_ENV`，追加 `ZWRT_SHA=<40位>`、`ZWRT_SHA_SHORT=<12位>`、`ZWRT_REF_RESOLVED=<原始引用字符串>`。注意 `ZWRT_REF_RESOLVED` 写的是传入的引用文本（如 `next`），不是解析后的哈希。
- **退出**：成功 0；解析失败/最终格式不合法 1；缺参数由 `${:?}` 报错非零；写输出文件失败由 `set -e` 传播。
- **关系与注意**：`prepare` job 调用本脚本；`build` job 的 `ZWRT_SHA`/`ZWRT_SHA_SHORT` 来自 `needs.prepare.outputs`，而 `ZWRT_REF_RESOLVED` 在工作流中另行由输入 `ref` 提供。脚本无重试，GitHub 不可达会尝试完四个模式后失败；认证/私有仓库不支持（URL 固定，无凭据处理）。

### checkout-zwrt.sh

源码：[scripts/checkout-zwrt.sh](../scripts/checkout-zwrt.sh)

- **用途**：新初始化一个目标目录，通过 `git fetch --depth 1` 检出指定上游提交/引用；用于 CI 中无法用 `actions/checkout` 跨实例检出的 GitHub 上游。
- **用法**：`bash scripts/checkout-zwrt.sh <目标目录> <提交或引用>`。
- **环境变量**：
  - `ZWRT_REPOSITORY`：上游仓库全名，默认 `fxfall/ZWRT`，用于拼 `https://github.com/<仓库>.git`。
  - `ZWRT_REPO_URL`：可选，直接覆盖上游 Git URL（本地测试/镜像用）；设置后忽略 `ZWRT_REPOSITORY`。
  - `ZWRT_GIT_RETRIES`：fetch 总尝试次数，默认 `4`；必须为正整数（拒绝空、非数字、0）。
  - `ZWRT_GIT_RETRY_DELAY`：首次重试等待秒数，默认 `15`；必须为非负整数，第 n 次失败后等待 `RETRY_DELAY * n` 秒。
- **流程**：
  1. 要求目标目录 basename 不是 `.`、`..`；对父目录 `mkdir -p` 并转绝对路径，拼出 `DEST`；拒绝 `DEST` 为 `/`、`$HOME` 或等于父目录的情况。
  2. 若目标已存在，先 `rm -rf "$DEST"`，再 `git init -q`、设置 `origin`。
  3. 循环执行 `GIT_TERMINAL_PROMPT=0 git -C "$DEST" fetch -q --depth 1 origin "$REF"`；失败时若已达到总尝试次数则输出 `::error::` 退出 1，否则输出 `::warning::`、sleep 后重试。
  4. 成功后 `git checkout -q --detach FETCH_HEAD`，读取 `git rev-parse HEAD` 并打印实际提交。
- **输出/退出**：在目标目录生成上游源码检出；无 `GITHUB_*` 输出。成功 0；危险目标目录、重试参数非法、fetch 重试耗尽等退出 1；本地 git 操作失败由 `set -e` 传播。
- **关系与注意**：`prepare` job 用 `zwrt-scan` 扫描机型，`build` job 用 `zwrt` 进行构建。**每次调用都会删掉并重建已存在的目标目录**，只能指向可丢弃的检出目录。退避只覆盖 `fetch`；浅克隆拿不到的历史不可用（OpenWrt 的 `getver.sh` 在浅克隆下通常得到 `r0-<短哈希>`，见 [发布产物与版本](RELEASES.md)）。失败可能留下已初始化但不完整的目录。

### prepare-tree.sh

源码：[scripts/prepare-tree.sh](../scripts/prepare-tree.sh)

- **用途**：准备构建树：克隆 Aurora 主题、Aurora 配置界面、Lucky 三个外部软件包仓库到 `package/external/`，随后更新并安装全部 feeds。
- **用法**：`bash scripts/prepare-tree.sh <ZWRT 源码目录>`。
- **必需环境变量**（未设置时在对应 `clone_pkg` 处因 `set -u` 报错退出）：`AURORA_THEME_REPO`、`AURORA_CONFIG_REPO`、`LUCKY_REPO`。
- **可选环境变量**：`AURORA_THEME_REF`、`AURORA_CONFIG_REF`、`LUCKY_REF`（分支/标签/完整提交；设置后克隆完再 `fetch --depth 1 origin <ref>` 并 `checkout --detach FETCH_HEAD`；为空使用默认分支最新提交）。重试：`ZWRT_GIT_RETRIES` 默认 `4`（正整数）、`ZWRT_GIT_RETRY_DELAY` 默认 `20`（非负整数），第 n 次失败后等待 `DELAY * n` 秒。
- **流程**：
  1. 校验重试变量。
  2. 对 `luci-theme-aurora`（`package/external/luci-theme-aurora`）、`luci-app-aurora-config`（`package/external/luci-app-aurora-config`）、`luci-app-lucky`（`package/external/luci-app-lucky`，仓库同时提供 `lucky` 二进制包）逐个重试执行：`rm -rf dst` → `git clone --depth 1 <url> dst` → 可选 ref fetch/checkout；任一步失败都在重试耗尽后报错退出 1。成功后 `rm -rf "$dst/.git"`，只留下源码。
  3. 循环执行 `./scripts/feeds update -a`，失败按同样规则重试；用尽后 `::error::` 退出 1。成功后执行一次 `./scripts/feeds install -a`（**不重试**，失败由 `set -e` 退出）。
- **输出/退出**：修改源码树：新增三个 `package/external/*` 目录（不含 `.git`）、填充/安装 feeds；无 `GITHUB_*` 输出。成功 0；重试参数非法、clone/fetch/checkout/feeds 失败非零退出。
- **关系与注意**：`build` job 在配置生成前调用；CI 通过 workflow 的 `AURORA_*_REF`/`LUCKY_REF` 固定外部源码提交。`clone_pkg` 重试前会删除目标目录；已存在的同名目录会被覆盖。feeds 子命令由上游源码树提供，本仓库不包含其实现。

### aurora-default-theme.sh

源码：[scripts/aurora-default-theme.sh](../scripts/aurora-default-theme.sh)

- **用途**：在源码树中写入一个 `/etc/uci-defaults` 脚本，使设备首次启动时把 LuCI 默认主题设为 Aurora（Bootstrap 仍安装可切换）。
- **用法**：`bash scripts/aurora-default-theme.sh <ZWRT 源码目录>`；无环境变量。
- **流程/产物**：创建 `$ROOT/files/etc/uci-defaults/zz-99-zwrt-aurora`（`mkdir -p` 后重写，`chmod 0755`），内容为：
  - `#!/bin/sh`；
  - 若 `$PKG_UPGRADE = 1` 则直接 `exit 0`（系统升级保留用户设置）；
  - 否则 `uci -q set luci.themes.Aurora='/luci-static/aurora'`、`uci -q set luci.main.mediaurlbase='/luci-static/aurora'`、`uci -q commit luci`，最后 `exit 0`。
  - 脚本末尾把生成文件 `cat` 到标准输出。
- **退出**：成功 0；`mkdir`/写文件失败由 `set -e` 传播。
- **关系与注意**：需在 `prepare-tree.sh` 之后（`files/` 会进固件 rootfs）；`zz-` 前缀使该 uci-defaults 按文件名排在最后，以覆盖上游默认主题脚本。它是**首次启动执行一次的 uci-defaults**，不是常驻开机服务；`luci-theme-design` 的实际移除依赖 `apply-patches.sh` 的补丁，Aurora 主题包本身由 `EXTRA_PACKAGES` 选中。输出文件可直接 `cat` 查看。

### apply-patches.sh

源码：[scripts/apply-patches.sh](../scripts/apply-patches.sh)

- **用途**：按文件名顺序幂等应用 `scripts/patches/` 下的 `*.patch`，修正上游源码。补丁具体内容见 [上游修正补丁](UPSTREAM-PATCHES.md)。
- **用法**：`bash scripts/apply-patches.sh <ZWRT 源码目录>`；无专用环境变量。需要 `git`，无 git 仓库时回退需要 `patch`。
- **流程**：
  1. 定位脚本旁的 `patches/`；目录不存在则打印“没有 patches 目录，跳过”并退出 0。
  2. `cd` 进源码目录；若 `git rev-parse --git-dir` 成功（源码树是或位于某个 Git 仓库内）用 `git apply`/`git apply --check`/`git apply --reverse --check`；否则用 `patch -p1 -s` 及对应 `--dry-run`/`-R --dry-run`。
  3. 用 `shopt -s nullglob` 遍历 `*.patch`（按当前 locale 的 glob 排序）：先正向 `--check`，通过则应用并计数 `applied`；不能正向应用但能反向检查（说明已在树上）则跳过并计数 `skipped`；两者都不成立则打印 `::error::补丁无法应用: <name>`（提示上游可能改动）并计数 `failed`，继续检查后续补丁。
  4. 打印“应用/已存在/失败”汇总；只要 `failed > 0` 就退出 1，否则 0。
- **输出/退出**：原地修改源码树；无 `GITHUB_*` 输出。成功（含全部跳过）0；存在冲突补丁时 1，且此前已成功应用的补丁不会回滚。
- **关系与注意**：`build` job 中位于 `prepare-tree.sh`/`aurora-default-theme.sh` 之后、`gen-config.py` 之前。对已应用补丁幂等；若上游改动后补丁既不能正向也不能反向干净检查，会被明确报错而非静默跳过。检查与应用之间存在文件被外部修改的窗口时仍可能失败并留下部分修改（脚本不做整批回滚）。

### install-firmware-signing-key.sh

源码：[scripts/install-firmware-signing-key.sh](../scripts/install-firmware-signing-key.sh)

- **用途**：把仓库固定的固件发布验签公钥 `keys/firmware-signing.pub` 复制到 ZWRT 源码树的 `package/utils/fwupdate/files/firmware-signing.pub`，供构建时嵌入镜像。仅公钥进入源码树/固件。
- **用法**：`bash scripts/install-firmware-signing-key.sh <ZWRT 源码目录>`；无环境变量。
- **流程/校验**：
  1. 从脚本路径推导仓库根并定位公钥；公钥文件不存在或为空则 `::error::` 退出 1。
  2. 要求 `$ROOT/package/utils/fwupdate/files` 目录存在，否则报“不是预期的 ZWRT 源码树”并退出 1。
  3. `mapfile -t` 读取公钥：必须恰为两行、首行以 `untrusted comment: ` 开头、第二行非空；对第二行做 `base64 -d` 并检查解码字节数等于 42（Ed25519 公钥载荷）；否则输出 `::error::` 退出 1。
  4. 用 `install -m 0644` 覆盖目标文件并打印路径。
- **输出/退出**：写入/覆盖源码树内 `.../fwupdate/files/firmware-signing.pub`；成功 0，校验失败 1。
- **关系与注意**：`build` job 在应用补丁后调用；`validate-config.sh` 会确认该目标文件非空。校验只检查两行格式、注释前缀与解码长度，不校验证书/指纹或做密码学校验；由于长度检查管道中 `base64 -d` 的非零状态会被 `grep` 退出码掩盖，非法 Base64 不一定会被拒绝（仍会按原文字节安装），轮换公钥时应确保使用真实 usign 公钥并运行回归测试。
## 四、配置生成与校验

### gen-config.py

源码：[scripts/gen-config.py](../scripts/gen-config.py)

**用途**：每次构建为**一个** target 从零生成固定全量 `.config`，并完成三件辅助工作：为 CI 输出 target 矩阵（`--matrix`）、在 `defconfig` 后清理孤立 `_INCLUDE_` 子选项（`--prune`）、统计剩余孤立项（`--count-orphans`）。镜像、软件包与构建工具必须在同一次 `make world` 产出（kmod 依赖内核 vermagic），因此这里始终写全量配置，不读取旧的 `BUILD_ALL_*` 等裁剪开关。

**用法**：

```bash
python3 scripts/gen-config.py <ZWRT 源码目录>                # 生成 .config
python3 scripts/gen-config.py --matrix <ZWRT 源码目录>       # 输出 target 矩阵 JSON
python3 scripts/gen-config.py --prune <ZWRT 源码目录>        # 清理 .config 中的孤立子选项
python3 scripts/gen-config.py --count-orphans <ZWRT 源码目录> # 打印孤立子选项个数
```

模式仅在参数个数恰好为 3 且第二项匹配时识别；参数个数/模式不合法时把四种用法打到 `stderr` 并退出 2。

**环境变量**：

| 变量 | 默认 | 生效模式 | 说明 |
| :--- | :--- | :--- | :--- |
| `ZWRT_TARGET` | `zte/zx279133` | 仅主生成 | 允许 `zte/zx279133`、`zx279131/generic`；非法值打印错误并退出 1。`--matrix`/`--prune`/`--count-orphans` 不读取它。 |
| `EXTRA_PACKAGES` | 空 | 仅主生成 | 空格分隔的额外软件包。普通包写 `CONFIG_PACKAGE_<包>=y`；`luci-app-lucky`/`lucky` 及 IPTV 四包若出现在其中写 `=m`；其它不校验包名是否存在，由后续 `validate-config.sh`/defconfig 发现。 |
| `DEVICES_INPUT` | 空 | 主生成、`--matrix` | 空格分隔的机型子集，只能收窄不能扩大；空表示当前 target（主生成）或全部 target（矩阵）的可构建机型。可混合两个 target 的机型，但单个 target 的主生成配置只能包含属于它的 slug。 |
| `ZWRT_SHA_SHORT` | 无（必填） | 仅主生成 | 必须匹配 `^[0-9a-f]{7,40}$`（小写十六进制 7–40 位），版本取前 7 位；缺省/格式不对退出 1。通常由 `resolve-commit.sh` 写入 `GITHUB_ENV`。 |
| `BUILD_DATE` | 当前北京时间日期（`YYYYMMDD`） | 仅主生成 | 必须匹配 `^\d{8}$`；只校验 8 位数字，不校验是否为真实日历日期。CI 传入 `prepare` 计算的北京时间日期。 |
| `GITHUB_ENV` | 不设置 | 仅主生成 | 非空时追加三行：`ZWRT_DEVICES=<本次选中的机型>`、`ZWRT_DEVICES_ALL=<当前 target 全部可构建机型>`、`ZWRT_TARGET=<target>`。 |
| `GITHUB_OUTPUT` | 不设置 | 仅 `--matrix` | 非空时追加 `matrix=<JSON>`（单行）。 |

**主要常量与名单（当前源码）**：

- `TARGETS = ("zte/zx279133", "zx279131/generic")`，`DEFAULT_TARGET = "zte/zx279133"`，`RELEASE_VERSION = "v4.0"`。
- `DISABLED_DEVICES`：`ruijie_t60g` 暂时停建（原因：NAND 可写固件槽位仅 28 MiB `kernel0`，另有 4 MiB `persist` 存配置，rootfs 超出可用空间；待上游放开其它分区恢复）。停建机型不进入发现结果、矩阵、`.config` 的启用项和按机型包列表。
- `GLOBAL_LUCI_APPS`（全机型 `=y`）：`luci-app-diskman`、`luci-app-ramfree`、`luci-app-upnp`、`luci-app-ttyd`、`ttyd`、`miniupnpd-nftables`。
- `GLOBAL_LUCI_I18N`（全机型 `=y`）：`luci-i18n-diskman-zh-cn`、`luci-i18n-ramfree-zh-cn`、`luci-i18n-upnp-zh-cn`、`luci-i18n-ttyd-zh-cn`（前两项分别是 diskman、ramfree 的中文语言包）。
- `USB_LUCI_PACKAGES`（编译为 `=m`，并按机型追加）：`luci-app-cifs-mount`、`luci-i18n-cifs-mount-zh-cn`、`luci-app-samba4`、`luci-i18n-samba4-zh-cn`。另有 `CONFIG_PACKAGE_kmod-fs-cifs=m` 与 `CONFIG_PACKAGE_samba4-server=m`，其 kmod 依赖由 kconfig 展开。
- `USB_DEVICES`（27 个，按当前列表）：`cmcc_fxm6000`、`cmdc_hx5-9salite`、`skyworth_sk-d840n`、`skyworth_sk-d841n`、`skyworth_sk-d847n`、`skyworth_sk-d849n-cu`、`star_sg651h`、`star_sg659hz`、`zte_f7015mv3`、`zte_f7015uv3b`、`zte_f7615mv3`、`zte_f7615mv30`、`zte_f7615uv3b`、`zte_g100s-17n3`、`zte_g7606v6`、`zte_g7611v2`、`zte_g7615a`、`zte_g7615av5`、`zte_g7615v2`、`zte_g7715v5`、`zte_hx5_fm1pro`、`zte_zxslc-sr7420`、`star_sg350h`、`zte_f7005mv3`、`zte_g7615`、`zte_zxslc-sr1010`、`zte_zxslc-sr1010-max`。注意 `cmdc_hx5-fm1pro` **不在**表中（[软件包选择与镜像定制](PACKAGE-SELECTION.md) 已记录它是上游新增、带双 USB 但尚未同步的机型），新增 USB 机型时需同步本名单。
- `IPTV_LUCI_PACKAGES`：`luci-app-zte-iptv`、`luci-i18n-zte-iptv-zh-cn`；`IPTV_RUNTIME_PACKAGES`：`zte-iptv-msd`、`zte-iptv-omcproxy`；`IPTV_BUILD_PACKAGES` 为四者合并。四包始终显式 `=m`。
- `IPTV_EXCLUDED_DEVICES`：`zte_zxslc-sr1010`、`zte_zxslc-sr1010-max`、`zte_zxslc-sr7420`（无光口纯路由器，不追加 IPTV 界面包）。
- `LUCKY_EXCLUDED_DEVICES`：`zte_zxslc-sr1010`、`zte_zxslc-sr7420`（固定 rootfs 槽位，不追加 `lucky`/`luci-app-lucky`）；`zte_zxslc-sr1010-max` 不在排除名单。

**机型发现与矩阵**：

- `_devices_in_image_dir(root, target)`：扫描 `root/target/linux/<board>/image/**/*.mk`（文件名字典序，跳过名为 `Makefile` 的文件），用正则 `^\s*TARGET_DEVICES\s*\+=\s*(.+)$` 提取每行空白分隔的 slug，去重并保持出现顺序；目录不存在返回空列表。只识别 `TARGET_DEVICES +=` 这一种写法。
- `discover_devices(root, target=None)`：汇总 `TARGETS`（或指定单个 target）的发现结果，过滤 `DISABLED_DEVICES` 后去重。`target=None` 返回所有 target 的并集。
- `--matrix`：对 `TARGETS` 顺序逐 target 取可构建机型；跳过没有任何可构建机型的 target；若 `DEVICES_INPUT` 非空，仅保留与期望机型有交集的 target。输出紧凑 JSON `{"include":[{"target":"zte/zx279133","id":"zte-zx279133","board":"zte","subtarget":"zx279133"},…]}`（`id` 为 target 的 `/` 换 `-`），同时打印到标准输出；设置了 `GITHUB_OUTPUT` 时写 `matrix=<同一 JSON>`。`DEVICES_INPUT` 含未知或停建 slug 时输出 `::error::` 并退出 1（消息区分“已暂时停建、不进入构建”及原因与“未知的机型 slug”）；没有任何条目（例如全部 target 无可构建机型或子集无交集）同样报错退出 1。注意即使 `DEVICES_INPUT` 含停建机型，仍会因不在可构建集合中而被拒绝。
- 主生成时先校验 target 与版本；若当前 target 的可构建机型为空，列出该 target 下被停建的机型后退出 1。`DEVICES_INPUT` 非空时逐项校验：不在 `all_found`（全部 target 可构建机型并集）中的按停建/未知报错；属于另一个 target 的报“不属于 ZWRT_TARGET=…”错误；全部合法则 `devices = wanted`（不额外去重，按输入顺序）。

**主生成流程与 `.config` 内容**（写 `<root>/.config`，末尾一个换行）：

1. 基础：`CONFIG_TARGET_<board>=y`、`CONFIG_TARGET_<board>_<subtarget>=y`、`CONFIG_TARGET_MULTI_PROFILE=y`。仅当 `DEVICES_INPUT` 为空**且**当前 target 没有停建机型时追加 `CONFIG_TARGET_ALL_PROFILES=y`；存在停建机型（如 `zx279131/generic`）或用户指定子集时刻意省略，改由下面逐机型符号显式启用，避免 `default y if ALL_PROFILES` 把停建/未选机型拉回。
2. Rootfs 与镜像：`CONFIG_TARGET_PER_DEVICE_ROOTFS=y`、`CONFIG_TARGET_ROOTFS_SQUASHFS=y`、`CONFIG_TARGET_ROOTFS_INITRAMFS=y`、`CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y`。
3. 版本：`CONFIG_IMAGEOPT=y`、`CONFIG_VERSIONOPT=y`、`CONFIG_VERSION_DIST="ZWRT"`、`CONFIG_VERSION_NUMBER="v4.0 <BUILD_DATE> <ZWRT_SHA_SHORT 前 7 位>"`、`CONFIG_VERSION_FILENAMES=y`、`# CONFIG_VERSION_CODE_FILENAMES is not set`。前两项保证版本字段不被 `defconfig` 丢弃；`CONFIG_VERSION_FILENAMES=y` 让版本号进入固件、SDK、ImageBuilder 与工具链文件名；关闭 `CONFIG_VERSION_CODE_FILENAMES` 阻止上游 `REVISION` 以 `r0-<同一短哈希>` 追加为第二段文件名。系统显示模板的去重由 `scripts/patches/fix-version-display-duplicate-hash.patch` 完成。`build_version()` 还会检查 `len("ZWRT " + number) < 32` 字节（SR1010 固件头限制），超长报错退出 1；`dist="ZWRT"`、日期 8 位与哈希规则见上表。
4. 全量编译与构建工具：`CONFIG_ALL=y`、`CONFIG_ALL_NONSHARED=y`、`CONFIG_ALL_KMODS=y`、`CONFIG_SDK=y`、`CONFIG_IB=y`、`CONFIG_MAKE_TOOLCHAIN=y`；显式互斥禁用 `# CONFIG_PACKAGE_miniupnpd-iptables is not set`、`# CONFIG_PACKAGE_libwebsockets-openssl is not set`、`# CONFIG_MOSQUITTO_LWS is not set`。
5. 其它固定项：`CONFIG_CRC_ITU_T=m`；防火墙 `# CONFIG_PACKAGE_firewall is not set`、`CONFIG_PACKAGE_firewall4=y`；主题 `CONFIG_PACKAGE_luci-theme-bootstrap=y`、`# CONFIG_PACKAGE_luci-theme-design is not set`（`design` 的实际移除靠 `remove-luci-theme-design.patch`，仅写 `not set` 会被 `defconfig` 按 `DEVICE_PACKAGES` 依赖重新拉回）。
6. 额外包：先按 `EXTRA_PACKAGES` 原顺序为每个包写一行；其中 `lucky_pkgs = {luci-app-lucky, lucky}` 与 `IPTV_BUILD_PACKAGES` 合并为 `module_pkgs`，属于 `module_pkgs` 的写 `=m`，其余写 `=y`。随后把未出现在 `EXTRA_PACKAGES` 中的 IPTV 四包追加为 `=m`（按 IPTV 四包顺序，避免重复符号）。注意：`lucky` 两包的显式 `=m` 只在它们出现在 `EXTRA_PACKAGES` 时写出；按机型列表却无条件给非排除机型加这两包（CI 的 `EXTRA_PACKAGES` 始终包含它们）。
7. 全机型 LuCI：`GLOBAL_LUCI_APPS` 六个包逐个 `=y`，随后 `GLOBAL_LUCI_I18N` 四个语言包逐个 `=y`。
8. USB 专属：`USB_LUCI_PACKAGES` 四个包逐个 `=m`；`CONFIG_PACKAGE_kmod-fs-cifs=m`、`CONFIG_PACKAGE_samba4-server=m`。
9. 设备开关：对 `disabled_here`（该 target 的 `TARGET_DEVICES` 中发现但停建的机型）各写 `# CONFIG_TARGET_DEVICE_<target_conf>_DEVICE_<slug> is not set`；然后对选中的 `devices` 各写 `CONFIG_TARGET_DEVICE_<target_conf>_DEVICE_<slug>=y`。`target_conf` 为 target 的 `/` 换 `_`（`zte_zx279133`、`zx279131_generic`）。
10. 按机型附加包：对每个选中机型按顺序累积：在 `USB_DEVICES` → 追加 `USB_LUCI_PACKAGES`；不在 `IPTV_EXCLUDED_DEVICES` → 追加 `IPTV_LUCI_PACKAGES` 两个界面/语言包（`msd`/`omcproxy` 由 apk 依赖解析）；不在 `LUCKY_EXCLUDED_DEVICES` → 追加 `luci-app-lucky`、`lucky`。非空则写 `CONFIG_TARGET_DEVICE_PACKAGES_<target_conf>_DEVICE_<slug>="<空格分隔包名>"`。
11. 控制台打印：`disabled_here` 的停建原因；未选中却出现在 `USB_DEVICES` 的 slug（“未选中、跳过 USB 专属包”）；`LUCKY_EXCLUDED_DEVICES`/`IPTV_EXCLUDED_DEVICES` 的固定名单；若设置 `GITHUB_ENV` 追加上述三行；最后打印选中数/可构建总数/机型列表、固件版本串及“固件头 N 字节”、全量内核模块、全量用户态包、SDK/ImageBuilder/独立工具链提示，返回 0。

**`--prune` / `--count-orphans`**：

- `_package_values(cfg)` 只解析形如 `CONFIG_PACKAGE_<名称>=y|m` 和 `# CONFIG_PACKAGE_<名称> is not set`（映射 `n`）的行；不支持 `=n` 或其它格式。`.config` 不存在时返回空字典。
- `find_orphan_suboptions(cfg)`：返回同时满足“值为 `y`”“名称含 `_INCLUDE_`”“按第一个 `_INCLUDE_` 截出的前缀本体值**明确为 `n`**”的包名集合。只处理 `_INCLUDE_` 子选项；本体为 `m`/`y` 或未出现不算；像 `knot-resolver_dnstap` 这类上游源码开关不会被视作孤立项。
- `--prune`：若找到孤立项，把 `.config` 中对应的 `CONFIG_PACKAGE_<名称>=y` 行改为 `# CONFIG_PACKAGE_<名称> is not set`（其余行原样保留，按原顺序重写并补末尾换行），打印关闭数量与排序后的名称；没有孤立项则不写文件、不打印。函数返回数量；CLI 模式始终退出 0（文件不可写等 OS 错误除外）。
- `--count-orphans`：只打印孤立项个数（无则 `0`），不修改文件，退出 0。
- 必须在对 `defconfig` 展开 `default y` 之后调用（`validate-config.sh` 在 `rc==0` 时执行 `--prune` → 再 `make defconfig` → `--count-orphans`，剩余项仅告警不判失败）。

**失败与退出**：成功 0；`--matrix` 无条目/非法机型及主生成的 target 非法、版本环境变量缺失或格式错误、无可用机型、未知/跨 target/停建机型均返回 1；参数个数或模式不对返回 2；未处理的 I/O 或缺少 Python 依赖异常会以 Python traceback 非零退出。**注意**：`DEVICES_INPUT` 内重复 slug 不会被去重，可能写出重复符号并影响 `ZWRT_DEVICES` 计数；`EXTRA_PACKAGES` 的值直接拼入配置，不应来自不可信输入；`lucky` 的 `=m` 依赖调用方把两包放进 `EXTRA_PACKAGES`（CI 已保证），按机型列表却始终包含它们；`USB_DEVICES`、`IPTV_EXCLUDED_DEVICES`、`LUCKY_EXCLUDED_DEVICES` 均需随新机型手工同步，且 `validate-config.sh` 内还有一份独立硬编码名单。

### validate-config.sh

源码：[scripts/validate-config.sh](../scripts/validate-config.sh)

- **用途**：对 `gen-config.py` 生成的 `.config` 执行 `make defconfig`，逐项确认全量开关、镜像/包/版本/安全约束，清理孤立子选项并再次 `defconfig`。
- **用法**：`bash scripts/validate-config.sh <ZWRT 源码目录>`。
- **环境变量**：`ZWRT_TARGET`（默认 `zte/zx279133`，仅允许两个 target，否则 `::error::` 退出 1）；`EXTRA_PACKAGES`（可选，逐个确认非特殊包仍为 `=y`；空时只校验 `luci-theme-bootstrap`）；`ZWRT_DEVICES`（可选，空格分隔；由 CI 中 gen-config 的 `GITHUB_ENV` 提供，用于分母比较，未设时跳过分母比较）。脚本还会调用 `python3` 执行同目录 `gen-config.py --prune`/`--count-orphans`。
- **流程**（`cd` 前先解析 `SCRIPT_DIR`，随后 `cd $ROOT`、`make defconfig`；此后对所有问题累积 `rc=1` 而不立即退出）：
  1. **全量开关**：`CONFIG_ALL`、`CONFIG_ALL_NONSHARED`、`CONFIG_ALL_KMODS`、`CONFIG_SDK`、`CONFIG_IB`、`CONFIG_MAKE_TOOLCHAIN` 必须各为 `=y`，缺任一项报 `::error::`。
  2. **BPF 工具链**：若 `CONFIG_USE_LLVM_BUILD=y` 报错；若 `CONFIG_USE_LLVM_PREBUILT=y`，检查 `$ROOT/llvm-bpf/bin/{clang,llc,opt,llvm-dis,llvm-strip}` 均可执行，否则报错。两者都未命中时该段不报错。
  3. **额外包**：遍历 `${EXTRA_PACKAGES:-}` 加 `luci-theme-bootstrap`，跳过 `luci-app-lucky`、`lucky` 与 IPTV 四包（它们由后续 `=m` 检查单独覆盖），其余每个要求 `CONFIG_PACKAGE_<包>=y`，缺失报“被 defconfig 裁剪掉了”。
  4. **主题**：出现 `CONFIG_PACKAGE_luci-theme-design=[ym]` 即报错（要求缺席）。
  5. **固件更新验签**：要求 `CONFIG_PACKAGE_usign=y` 且 `$ROOT/package/utils/fwupdate/files/firmware-signing.pub` 非空。
  6. **防火墙**：出现 `CONFIG_PACKAGE_firewall=y` 报错；要求存在以 `CONFIG_PACKAGE_firewall4=` 开头的行（当前实现只检查存在该前缀，`=m` 也会通过，未严格断言 `=y`）。
  7. **机型计数**：按当前 target 的正则 `^CONFIG_TARGET_DEVICE_<board>_<subtarget>_DEVICE_.*=y$` 用 `grep -c` 统计启用数。若 `ZWRT_DEVICES` 非空，与其词数比较：为 0 报错；启用数小于总数仅输出 `::warning::`（**不是失败**）；启用数大于总数不告警。若未设置 `ZWRT_DEVICES`，只打印启用数并跳过分母比较；为 0 仍报错。
  8. **孤立子选项**（仅在当前 `rc == 0` 时执行）：`python3 "$SCRIPT_DIR/gen-config.py" --prune "$ROOT"` → `make defconfig >/dev/null` → `python3 … --count-orphans "$ROOT"`；若剩余 `rebound > 0`，只打印 `::warning::`（不改变 `rc`）。如果前面已有错误，则跳过清理、二次 `defconfig` 和本段计数。
  9. **版本**：`CONFIG_IMAGEOPT=y`、`CONFIG_VERSIONOPT=y` 必须开启；`CONFIG_VERSION_NUMBER` 必须匹配 `v4.0 [0-9]{8} [0-9a-f]{7,40}`；`CONFIG_VERSION_DIST` 必须为 `"ZWRT"`；必须存在 `CONFIG_VERSION_FILENAMES=y`，并存在 `# CONFIG_VERSION_CODE_FILENAMES is not set` 且没有 `CONFIG_VERSION_CODE_FILENAMES=` 启用赋值（保证文件名只保留版本号内的一段短哈希）；若版本两行都存在，按 shell 字节数检查 `"<DIST> <NUMBER>"` 长度 `< 32`，否则报 SR1010 固件头超长错误，通过则打印版本与字节数。
  10. **全机型 LuCI**：逐个要求 `=y`：`luci-i18n-diskman-zh-cn`、`luci-i18n-ramfree-zh-cn`、`luci-i18n-upnp-zh-cn`、`luci-app-diskman`、`luci-app-ramfree`、`luci-app-upnp`、`miniupnpd-nftables`、`luci-i18n-ttyd-zh-cn`、`luci-app-ttyd`、`ttyd`。
  11. **互斥包**：`libwebsockets-openssl` 与 `miniupnpd-iptables` 均不得为 `y` 或 `m`（正则 `=[ym]`）；否则报错。
  12. **USB 专属 LuCI**：`luci-app-cifs-mount`、`luci-i18n-cifs-mount-zh-cn`、`luci-app-samba4`、`luci-i18n-samba4-zh-cn` 必须均为 `=m`（未检查 `kmod-fs-cifs` 与 `samba4-server` 是否也为 `m`）。
  13. **IPTV**：`IPTV_BUILD_PACKAGES` 四包必须均为 `=m`。随后遍历 `.config` 中所有已启用的 `CONFIG_TARGET_DEVICE_*_DEVICE_<slug>=y`：对三款排除机型，其按机型包行不得出现 `luci-app-zte-iptv|luci-i18n-zte-iptv|zte-iptv-(msd|omcproxy)` 任一；对其余每个启用机型（无论 target，均按“光口机型”处理），其 `CONFIG_TARGET_DEVICE_PACKAGES_*_DEVICE_<slug>="..."` 行必须同时含 `luci-app-zte-iptv` 与 `luci-i18n-zte-iptv-zh-cn` 两个整词（不要求该行显式列 runtime 两包），否则报错。最后打印核对的光口机型数量。
  14. **Lucky**：`luci-app-lucky`、`lucky` 必须均为 `=m`。
  15. **按机型包行存在性**：`grep -c '^CONFIG_TARGET_DEVICE_PACKAGES_.*_DEVICE_.*=".*"'` 必须大于 0，否则报“没有任何机型被追加专属包”；变量名虽为 `usb_extra`，统计的是**所有**非空按机型包行，不是仅 USB 包。
  16. **槽位机型特检**：仅当相应机型在 `.config` 中启用时：`zte_zxslc-sr1010` 必须有按机型包行、不得含子串 `lucky`、必须含 `luci-app-cifs-mount`；`zte_zxslc-sr1010-max` 必须有按机型包行且含 `lucky`；`zte_zxslc-sr7420` 若存在按机型包行则不得含 `lucky`（不要求行必须存在）。
- **输出/退出**：修改 `.config`（`make defconfig`、`--prune`、二次 `make defconfig`）；标准输出打印逐项结果与 `::error::`/`::warning::`。最终 `exit ${rc}`：所有硬校验通过为 0（仅有 warning 时仍为 0），任一硬校验失败为 1。`make defconfig` 首次失败、`--prune`/二次 `defconfig`/统计命令失败等由 `set -e` 直接以对应非零状态退出。
- **关系与注意**：在 `gen-config.py` 之后、`download-sources.sh` 之前执行。脚本内硬编码了 `IPTV_BUILD_PACKAGES`、`IPTV_LUCI_PACKAGES`、`IPTV_EXCLUDED_DEVICES`、全局 LuCI 包清单、槽位机型逻辑，与 `gen-config.py` 的常量是两份，修改名单必须两边同步。当前实现的校验缺口：启用机型数少于 `ZWRT_DEVICES` 仅警告而非失败、多于总数不告警、不显式检查停建机型未被重新启用，本地未设 `ZWRT_DEVICES` 时不做数量对比；`firewall4` 只查符号前缀；USB 的 `kmod-fs-cifs`/`samba4-server` 与 `firewall4=y` 未严格校验；不验证 USB 包是否只出现在 USB 机型上。

## 五、源码下载与编译

### download-sources.sh

源码：[scripts/download-sources.sh](../scripts/download-sources.sh)

- **用途**：在真正编译前执行 `make download` 预下载源码包；失败时汇总失败的 package 路径，并尝试只对声明了 `raw.githubusercontent.com` 源的失败包逐包重试，然后整体复查一次。
- **用法**：`bash scripts/download-sources.sh <ZWRT 源码目录>`。
- **环境变量**：
  - `DOWNLOAD_TOOL_CUSTOM`：可选；非空时作为 make 命令行变量 `CONFIG_DOWNLOAD_TOOL_CUSTOM=<值>` 传入（覆盖 `.config` 中的空值），使 download.pl 使用例如 `scripts/download-tool.sh` 的自定义下载器。未设置时不传（本地仅设 `RAW_GITHUB_PROXY` 时见下方注意）。
  - `RAW_GITHUB_PROXY`：可选前缀。为空时失败后只打印排查建议；非空时进入按包镜像重试分支，并在重试时以同名环境变量传给 make（`download-tool.sh` 会读取它，但只有 make 使用该下载器时才真正经镜像改写 URL）。
  - `ZWRT_TARGET` 等不被本脚本读取；`make download` 及上游下载脚本会读取 `.config` 和继承的环境。
- **流程**：
  1. 将源码目录转绝对路径并 `cd`；`LOG="$(mktemp)"`，EXIT trap 删除。
  2. `MAKE_DL_ARGS=(-j$(nproc))`，若 `DOWNLOAD_TOOL_CUSTOM` 非空追加 `CONFIG_DOWNLOAD_TOOL_CUSTOM=$DOWNLOAD_TOOL_CUSTOM`；定义 `run_download` 为 `make "${MAKE_DL_ARGS[@]}" download 2>&1 | tee "$LOG"`，返回 `PIPESTATUS[0]`。
  3. 首次成功则打印“全部源码包下载完成”，退出 0。
  4. 失败后打印 `::warning::make download 有失败项，缺失的源码会在编译过程中按需下载`；从临时日志用正则 `package/[A-Za-z0-9_.+/-]+ failed to build` 提取包路径，去掉后缀、`sort -u`。若没有可识别的失败行，直接退出 0。
  5. 打印失败清单。若 `RAW_GITHUB_PROXY` 为空，打印排查建议（设置代理或手动下载到 `dl/` 并匹配 `PKG_HASH`），退出 0。
  6. 非空时遍历失败包：仅处理 `<pkg>/Makefile` 存在且内容包含 `raw.githubusercontent.com` 的包；打印 `--- 重试 <pkg>`，执行 `RAW_GITHUB_PROXY=… make "${MAKE_DL_ARGS[@]}" "$pkg/download" 2>&1 | tail -5`（该次 make 的退出码**不被检查**），累计 `retried`。
  7. 若没有任何包满足条件，打印提示并退出 0；否则最后再执行一次完整 `run_download`：成功打印全部完成，失败打印 `::warning::仍有源码包下载失败，见上方清单`。最后退出 0。
- **输出/退出**：只产生日志输出与 `dl/` 下载副作用，不写 `GITHUB_*` 输出；**所有 `make download` 失败路径最终退出 0**，工作流不会因此中断；失败要查看警告/清单。仅参数缺失（`${1:?}`）等 shell 级错误会非零（脚本为 `set -uo pipefail`，没有 `-e`，不存在/不可读源码目录等前置错误不会保证立即中止，应在运行前确认目录正确）。
- **关系与注意**：`build` job 中位于 `validate-config.sh` 之后、`build.sh` 之前；CI 的 `build` job 设置了 `DOWNLOAD_TOOL_CUSTOM` 指向 `scripts/download-tool.sh`，工作流全局设置了 `RAW_GITHUB_PROXY`。**本地复现时若只 `export RAW_GITHUB_PROXY=…` 而不 `export DOWNLOAD_TOOL_CUSTOM="$PWD/scripts/download-tool.sh"`（或 `.config` 中未配置该工具），重试分支只会重复原下载路径，不会把 URL 改写到镜像**；应在本地同时导出两者。重试范围仅限 Makefile 中显式出现 `raw.githubusercontent.com` 的包，不覆盖 GitHub Release 或其它源；下载完整性依赖后续构建时校验哈希。

### build.sh

源码：[scripts/build.sh](../scripts/build.sh)

- **用途**：在源码树根目录执行一次 `make world`（全量内核、用户态包、工具链、镜像、SDK/ImageBuilder/独立工具链归档），并把完整输出写入日志；再检查关键产物与 make 返回码，向工作流输出分级结果。
- **用法**：`bash scripts/build.sh <ZWRT 源码目录> <日志文件>`。
- **环境变量**：`ZWRT_TARGET` 默认 `zte/zx279133`，只允许 `zte/zx279133`、`zx279131/generic`，非法值打印 `::error::` 并退出 1；`DOWNLOAD_TOOL_CUSTOM` 可选，非空时作为 make 命令行变量 `CONFIG_DOWNLOAD_TOOL_CUSTOM=<值>` 传入，否则不传；`GITHUB_OUTPUT` 可选（缺省 `/dev/null`）。
- **流程**：
  1. 解析源码目录绝对路径；校验 target；日志参数若以 `/` 开头直接用，否则按**调用者当前目录**拼成 `$(pwd)/$2`；`mkdir -p "$(dirname "$LOG")"`，用 `: > "$LOG"` 截断旧日志。
  2. `cd "$ROOT"`；`set +e`；`MAKE_ARGS=(-j"$(( $(nproc) + 1 ))" IGNORE_ERRORS="n m")`，可选追加下载工具变量；执行 `make "${MAKE_ARGS[@]}" world 2>&1 | tee -a "$LOG"`，`rc=${PIPESTATUS[0]}`；`set -e`。
  3. 打印 `make world 结束，退出码 $rc`。在 `$ROOT/bin/targets/$ZWRT_TARGET` 顶层检查五类**硬指标**：① `packages/kernel-*.apk` 至少存在一个（`ls` 能匹配即可）；② 顶层普通文件存在至少一个 `*.bin`、`*.itb` 或 `*.tar`（只按文件名存在，**不检查大小**）；③ 顶层至少一个非空的 `zwrt-sdk-*.tar.zst`；④ 顶层至少一个非空的 `zwrt-imagebuilder-*.tar.zst`；⑤ 顶层至少一个非空的 `zwrt-toolchain-*.tar.zst`。逐项打印有/无，并打印目标。
  4. 据此决定结果（见下表）。
- **结果与退出（重点）**：

| 条件 | 写入 `GITHUB_OUTPUT` | 脚本进程退出码 | 工作流步骤结果 |
| :--- | :---: | :---: | :--- |
| 五类关键产物齐全，且 `make world` 返回 0 | `rc=0` | 0 | 成功；摘要显示 0 |
| 五类关键产物齐全，但 `make world` 返回非 0 | `rc=2` | **0** | 步骤仍成功，只打印 `::warning::`（部分可选软件包失败，产物可用） |
| 任一关键产物缺失（无论 make 返回码为何） | `rc=1` | 1 | 打印 `::error::`，步骤失败 |

  `rc=2` 只写入 `GITHUB_OUTPUT`，**不是脚本的退出码**；本地直接运行只会看到进程退出 0。工作流下一行的 `diagnose-kernel.sh` 条件为 `failure() && steps.build.outcome == 'failure'`，只在 `rc=1`/脚本失败（或其它步骤失败）时触发，不会为 `rc=2` 触发；摘要通过 `steps.build.outputs.rc` 展示 make 阶段实际返回码。
- **日志**：make 的 stdout/stderr 追加写入绝对日志路径；脚本自身后续的结论行只打印到控制台，不追加进该日志。不轮转、不清理旧产物，也不设置超时。
- **关系与注意**：
  - `build` job 在 `download-sources.sh` 之后调用；成功后依次 `collect-images.sh`、`pack-packages.sh`。`IGNORE_ERRORS="n m"` 让 make 继续可选包；脚本不分析具体失败包，只以关键产物是否存在和 make 返回码分类。任何 make 非零只要五类产物齐全就归为 `rc=2`（即使失败并非“可选软件包”）。
  - **前置错误语义较弱**：脚本初始为 `set -uo pipefail`（无 `-e`），`ROOT="$(cd … && pwd)"` 失败不会立即退出，随后 `cd "$ROOT"` 也未检查，可能继续在调用者当前目录执行 `make world`；日志目录创建或截断失败同样可能继续。调用前务必确认源码目录与日志路径可写。
  - **产物检查是存在性检查**：不校验数量、机型覆盖、大小（镜像类连 0 字节也接受）、哈希或是否为本次新生成；本地增量/复用旧 `bin/` 时可能用旧产物通过检查。CI 每个 target 在清理过的独立工作目录中从零构建。
  - `zwrt-*` 归档名必须符合上述前缀；若上游输出命名变化，会被判为关键产物缺失（`rc=1`）。

### diagnose-kernel.sh

源码：[scripts/diagnose-kernel.sh](../scripts/diagnose-kernel.sh)

- **用途**：构建失败后以 `-j1 V=s` 重跑真正的错误目标，将并行日志中被冲散的真实错误找出来；只诊断、不改构建结论。
- **用法**：`bash scripts/diagnose-kernel.sh <ZWRT 源码目录> <日志文件>`。
- **环境变量**：`GITHUB_STEP_SUMMARY` 可选；设置时在诊断结束追加一节 Markdown 摘要。无其它专用变量。`STEP_TIMEOUT=1800`（秒，脚本常量）为每个诊断目标的 `timeout` 上限。
- **流程**：
  1. 解析 `ROOT`（绝对路径）与 `LOG`（相对路径按调用者当前目录补成绝对；不创建父目录）；`cd "$ROOT"`；`log()` 把行同时打印并用 `tee -a` 追加到日志。
  2. **先判断再写日志**：若 `LOG` 存在，`kernel_related=1` 仅在日志匹配 `package/kernel/(linux|ubootenv)[^ ]* failed|ERROR: .*kernel` 时成立，否则置 0；`LOG` 不存在时保持 1。`image_related=1` 当且仅当日志存在且匹配 `make\[[0-9]+\] -C target/linux install`。
  3. 追加 `===== 内核失败诊断（-j1 V=s）=====` 与 UTC 开始时间。
  4. **镜像打包优先**：若 `image_related=1`，运行 `timeout 1800 make target/linux/install V=s -j1 2>&1 | tee -a "$LOG" | tail -n 200`，取 `rc=${PIPESTATUS[0]}`。`rc=0` 记录“重跑通过，可能是并行竞争或偶发问题，建议整体重跑”；`rc=124` 记录 `::warning::` 超时；其它非零记录 `::error::`“重跑失败，退出码 N，真实错误见上方输出”。若设置摘要文件，追加 `## 镜像打包失败诊断`（含重跑命令、退出码和完整输出去向）。随后直接退出 0（不再做内核 compile 重跑）。
  5. 若不是镜像相关且 `kernel_related=0`（或日志缺失以外的无内核特征）：记录“日志中未发现内核相关失败，跳过内核重编”及手动复查建议；写 `## 内核编译失败诊断` 摘要（已跳过）；退出 0。
  6. 否则依次重跑 `target/linux/compile`、`package/kernel/linux/compile`（均为 `timeout 1800 make <target> V=s -j1 2>&1 | tee -a "$LOG" | tail -n 300`）。超时 `124` 记录 warning 并继续下一目标；非零记录 `failed_target`、`::error::` 并 `break`；成功记录“重跑通过”。
  7. 结论：有 `failed_target` 时记录“可稳定复现失败，问题不在并行竞争或偶发因素”；否则“单线程重跑未复现，可能是并行竞争或偶发问题，建议整体重跑一次”。设置摘要文件时追加 `## 内核编译失败诊断`（复现目标/未复现+结论+日志位置）。
- **输出/退出**：向指定日志文件追加段落（`tee -a` 将完整输出写入日志，同时经 `tail -n 200` 或 `tail -n 300` 只把末尾显示到控制台），可选追加 `GITHUB_STEP_SUMMARY`；不写 `GITHUB_OUTPUT`/`GITHUB_ENV`。脚本设计为**无论诊断成功、复现失败还是超时都退出 0**（不改变构建结论）；仅缺参数等 shell 错误非零。脚本为 `set -uo pipefail`（无 `-e`），路径无效时诊断结果不可靠。
- **关系与注意**：在 `build` job 中紧跟 `build.sh`，条件 `if: failure() && steps.build.outcome == 'failure'` 且 `continue-on-error: true`；`build.sh` 退出 1（关键产物缺失）才会触发。若 `build.log` 不存在，`kernel_related` 保持 1，会尝试重编内核；若日志同时含内核失败与 `target/linux/install` 调用痕迹，只重跑 install。判断依赖日志文本匹配，可能遗漏其它形式的失败或误触发；超时只说明 1800 秒内未完成，不能据此认定是并行竞争。诊断追加内容会进入随后上传的构建日志 artifact。

## 六、产物收集与打包

### collect-images.sh

源码：[scripts/collect-images.sh](../scripts/collect-images.sh)

- **用途**：把一个 target 构建目录顶层的固件镜像、元数据及 SDK/ImageBuilder/独立工具链归档收集到专用输出目录，供 artifact 上传与后续 Release/分支发布。
- **用法**：`bash scripts/collect-images.sh <ZWRT 源码目录> <输出目录>`。
- **环境变量**：`ZWRT_TARGET` 默认 `zte/zx279133`，只允许两个 target，否则 `::error::` 退出 1；无其它专用变量。`OUT_ARG` 为相对路径时基于调用者当前目录转绝对。
- **流程**：
  1. 解析 `ROOT`、`OUT`；`mkdir -p "$OUT_DIR"` 后 `cd` 取得真实绝对路径。
  2. **安全校验**：`OUT` 为 `/`、调用者当前目录、源码树根，或是调用者当前目录/源码树根的祖先时，打印 `::error::拒绝使用危险输出目录` 并退出 1。
  3. `rm -rf "$OUT" && mkdir -p "$OUT"`（清空专用输出目录）。
  4. 若 `$ROOT/bin/targets/$ZWRT_TARGET` 存在，`find` 其**顶层（maxdepth 1）普通文件**，名字匹配 `*.bin`、`*.itb`、`*.tar`、`*.manifest`、`*.tar.zst`、`profiles.json`、`sha256sums`（注意是精确的 `sha256sums`，不是 `sha256sums.txt`）、`*.buildinfo` 的，用 `cp -v` 复制到输出目录；不递归子目录，其它文件忽略。
  5. 统计并 `ls -lh`：输出目录总文件数、`*.bin`/`*.itb` 的固件镜像数，以及匹配 `zwrt-sdk-*.tar.zst`、`zwrt-imagebuilder-*.tar.zst`、`zwrt-toolchain-*.tar.zst` 的归档数。
  6. **只有固件镜像数为 0 时才报 `::error::` 并退出 1**；成功退出 0。缺失任一构建工具归档不会让本脚本失败（是否齐全由 `build.sh` 判定）。
- **输出/退出**：清空并填充指定输出目录（扁平结构）；标准输出含每个文件 `cp -v`、计数与目录列表；无 `GITHUB_*` 输出。成功 0；非法 target、危险输出目录、无任何 `.bin`/`.itb` 镜像、复制失败等非零。
- **关系与注意**：`build` job 在 `build.sh`（以及失败诊断）之后调用，输出 `out/images/<target>`；`publish` job 把 `images-*` artifact 解压到 `assets/images/<board>/<subtarget>/`，`compose-release.sh` 会将其展平，`publish-branch.sh` 只把非 `.tar.zst` 的文件写入分支。**破坏性**：输出目录会被 `rm -rf` 后再创建；安全校验仅排除根目录、调用者目录、源码树及其祖先，若传入其它已有数据目录（例如 `/tmp` 或任意绝对路径）仍会被清空，必须只传专用空/新建目录。

### pack-packages.sh

源码：[scripts/pack-packages.sh](../scripts/pack-packages.sh)

- **用途**：把一个 target 的编译产物整理为两种软件源形态（Release 用压缩包 + `ci-artifact` 分支用原始 `.apk` 目录），生成 apk 索引、可选签名、公钥与构建元数据，并做最基本的产物完整性检查。
- **用法**：`bash scripts/pack-packages.sh <ZWRT 源码目录> <输出目录>`。
- **环境变量**：
  - `ZWRT_TARGET`：默认 `zte/zx279133`，只允许两个 target，非法则 `::error::` 退出 1。由它推导 `TARGET_ID`（`/`→`-`）与目标构建目录。
  - `BUILD_DATE`：可选，默认 `TZ=Asia/Shanghai date +%Y%m%d`（北京时间当天）；必须匹配 `^[0-9]{8}$`，否则 `::error::` 退出 1；用于两个 `.tar.gz` 文件名。
  - `APK_SIGN_KEY`：可选；指定 apk 索引签名私钥文件，默认 `$ROOT/private-key.pem`。文件非空（`-s`）则传给 `apk mkndx --sign-key`；否则打印 `::warning::`，索引不签名继续。
  - `RUNNER_TEMP`：可选，默认 `/tmp`；暂存目录 `STAGE="${RUNNER_TEMP:-/tmp}/zwrt-stage-$TARGET_ID"`。
  - `GITHUB_ENV`：可选（缺省 `/dev/null`）；追加 `ZWRT_TARGET`、`ZWRT_KVER`、`ZWRT_KREL`、`ZWRT_VERMAGIC`、`ZWRT_STAMP`。
  - `ZWRT_SHA`、`ZWRT_SHA_SHORT`、`ZWRT_REF_RESOLVED`：可选，写入 `build-meta.env` 时缺省为 `unknown`（通常由工作流 env 传入）。
  - 常量 `ARCH="aarch64_cortex-a53"`、内核基准 `7.3`（读取 `target/linux/generic/kernel-7.3` 的 `LINUX_VERSION-7.3 = .N`）为脚本内硬编码。
- **流程**：
  1. 解析 `ROOT`、`DIST`（`OUT_ARG` 为相对路径按调用者目录转绝对，`mkdir -p` 后 `cd` 取真实路径）。
  2. **安全校验**：`DIST` 为 `/`、调用者当前目录、源码树根，或是它们祖先时输出 `::error::拒绝使用危险输出目录` 并退出 1。
  3. 校验 target；`TARGET_ID="${ZWRT_TARGET//\//-}"`；`TDIR="$ROOT/bin/targets/$ZWRT_TARGET"`；`cd "$ROOT"`；`rm -rf "$STAGE" "$DIST"`，`mkdir -p "$DIST"`。
  4. **内核版本**：用内联 `python3` 读取 `target/linux/generic/kernel-7.3`，匹配 `LINUX_VERSION-7\.3\s*=\s*(\.\d+)`，输出 `7.3` 加补丁号（匹配不到则输出 `7.3`；文件缺失时 Python 报错退出）。**stamp**：取 `BUILD_DATE` 或北京时间当天并校验 8 位数字。**发布号**：从 `include/kernel-version.mk` 取 `LINUX_RELEASE` 行（`sed` 去前缀，首个匹配），缺省 `1`。**vermagic**：按 `build_dir/target-*/linux-<target_conf>/linux-*/.vermagic` 精确取当前 target，用 `cat … | head -1`；若为空退化为 `find "$ROOT/build_dir" -path "*/linux-<target_conf>/linux-*/.vermagic" … -print -quit | xargs -r cat | head -1`；仍为空则 `unknown`。组合 `KMOD_DIR="<kver>-<krel>-<vermagic>"`。打印四项并写入 `GITHUB_ENV` 五行。
  5. **暂存 packages**：创建 `$STAGE/packages`；若 `$ROOT/bin/packages` 存在，遍历其下所有 `<架构>/<feed>/` 目录（不限于 `ARCH`），`cp -a` 到 `$STAGE/packages/<架构>/<feed>/`（这些来自上游构建的全局 feeds 包及原索引）。创建 `$STAGE/kmods/$kver` 与 `$STAGE/packages/$ARCH/target`；若 `$TDIR/packages` 存在，把其**顶层普通文件**中 `kmod-*` 复制到 `$STAGE/kmods/$kver/`，其余文件（排除 `kmod-*` 与 `packages.adb`）复制到 `$STAGE/packages/$ARCH/target/`。
  6. **索引生成 `mkindex <目录>`**：`APK_BIN` 优先 `$ROOT/staging_dir/host/bin/apk`，不可执行则用 PATH 里的 `apk`。对 `$STAGE/packages/$ARCH/target` 与 `$STAGE/kmods/$kver` 各调用一次：目录不存在或无 `*.apk` 则静默返回；`apk` 不可用则 warning 并跳过索引；否则在目录内执行 `apk mkndx --allow-untrusted [--sign-key "$APK_SIGN_KEY"] --output packages.adb ./*.apk`（有非空签名密钥时加签），失败打印 `::error::生成 packages.adb 失败: <目录>` 并返回 1（顶层调用导致脚本退出 1）。成功打印已生成（已签名/未签名）。随后若 `$ROOT/scripts/make-index-json.py` 存在且 `python3` 可用，则执行 `apk adbdump --format json packages.adb | python3 make-index-json.py -f apk -a "$ARCH" - > index.json.tmp`，成功则 `mv` 为 `index.json`，否则删临时文件并只告警；此两项缺失仅告警、不使脚本失败。全局 feeds 子目录的索引不在这里重新生成（保留复制来的原文件）。
  7. **数量检查**：`npkg = find "$STAGE/packages" -type f -name '*.apk' | wc -l`（含所有已复制的架构/feed 及 target 包），`nkmod = find "$STAGE/kmods" -type f -name '*.apk' | wc -l`。两者同时为 0 报 `::error::没有产出任何软件包` 退出 1；若 `$STAGE/packages/$ARCH/target/kernel-*.apk` 一个都不存在，报 `::error::缺少内核包 kernel-*.apk，内核构建失败，软件包仓库不可用` 退出 1；否则打印软件包数与内核包数。
  8. **Release 压缩包**：`tar -C "$STAGE/packages" -cf - . | gzip -9n > "$DIST/zwrt-packages-$TARGET_ID-$ARCH-$stamp.tar.gz"`；`tar -C "$STAGE/kmods" -cf - . | gzip -9n > "$DIST/zwrt-kmods-$TARGET_ID-$kver-$ARCH-$stamp.tar.gz"`。前者顶层含所有架构目录与 `<ARCH>/target/`，后者顶层为 `<kver>/`。
  9. **原始包目录**：`mkdir -p "$DIST/packages" "$DIST/kmods/$KMOD_DIR"`，把 `$STAGE/kmods/$kver/.` 复制到 `$DIST/kmods/$KMOD_DIR/`，把 `$STAGE/packages/$ARCH/target/.` 复制到 `$DIST/packages/`（原始目录只放 target 专属包与 kmod，不放全局 feeds 子目录）。
  10. 若 `$ROOT/public-key.pem` 非空，复制到 `$DIST/public-key.pem` 并打印（缺失时无告警、不复制）。写 `$DIST/build-meta.env` 共 8 行：`ZWRT_TARGET`、`ZWRT_KVER`、`ZWRT_KREL`、`ZWRT_VERMAGIC`、`ZWRT_STAMP`、`ZWRT_SHA`、`ZWRT_SHA_SHORT`、`ZWRT_REF_RESOLVED`（后三项缺省 `unknown`）。生成 `$DIST/sha256sums.txt`：`sha256sum -- *.tar.gz`，若 `public-key.pem` 非空再追加该文件的哈希；打印校验和与目录列表。
- **输出/退出**：清空并重写输出目录，产出：
  - `zwrt-packages-<目标ID>-<架构>-<YYYYMMDD>.tar.gz`；
  - `zwrt-kmods-<目标ID>-<内核版本>-<架构>-<YYYYMMDD>.tar.gz`；
  - `packages/`（target 专属 `.apk`、`kernel-*.apk`、`packages.adb`、可选 `index.json`）；
  - `kmods/<内核版本>-<发布号>-<vermagic>/`（`kmod-*.apk`、`packages.adb`、可选 `index.json`）；
  - 可选 `public-key.pem`、`build-meta.env`、`sha256sums.txt`。
  同时标准输出打印统计；可选写 `GITHUB_ENV`。成功 0；非法 target、`BUILD_DATE` 非法、危险输出目录、apk 索引 `mkndx` 失败、无任何 `.apk`、缺少 `kernel-*.apk`、tar/cp/IO 失败等非零。
- **关系与注意**：`build` job 在 `collect-images.sh` 后调用，输出 `dist/<target>` 并作为 `packages-*` artifact 上传；`publish` job 的 `compose-release.sh` 从 `packages/<board>/<subtarget>/` 顶层取 `.tar.gz`/`public-key.pem` 等，并读 `build-meta.env` 到 `GITHUB_ENV`；`publish-branch.sh` 按其中的 `ZWRT_KVER`/`ZWRT_KREL`/`ZWRT_VERMAGIC` 复制原始包。**注意**：`DIST` 会被 `rm -rf` 清空（只保护根、当前目录、源码树及其祖先）；`STAGE="${RUNNER_TEMP:-/tmp}/zwrt-stage-$TARGET_ID"` 是固定路径，开始时清空、结束时**不删除**，同一 `RUNNER_TEMP` 下并发打包同一 target 会互相覆盖。源码/上游结构变化时硬编码的 `ARCH`、`kernel-7.3` 文件名与版本提取会失效或得到错误版本；`index.json` 失败仅告警；`APK_SIGN_KEY` 缺失时仍产出未签名索引（CI 工作流在构建前强制写入签名密钥，本地要自行提供）。签名的是 `packages.adb`，`build-meta.env` 不参与压缩包校验和。

### compose-release.sh

源码：[scripts/compose-release.sh](../scripts/compose-release.sh)

- **用途**：把按 target 分层收集的发布目录整理成 Gitea Release 可用的扁平目录：移动归类文件、隔离多 target 的同名元数据、生成 `sha256sums.txt` 与 `README.md`，并输出标签/名称到 `GITHUB_OUTPUT`。
- **用法**：`bash scripts/compose-release.sh <产物根目录> <发布标签> <发布名称>`。
- **环境变量**：`GITHUB_OUTPUT` 可选（缺省 `/dev/null`）；`ZWRT_PRIMARY_TARGET` 可选，默认 `zte/zx279133`（主目标保留原元数据文件名，其余 target 加目标前缀）；`ZWRT_SHA`、`ZWRT_SHA_SHORT`、`ZWRT_REF_RESOLVED`、`ZWRT_KVER`、`ZWRT_REPOSITORY` 可选（用于生成 `README.md`；`REF_RESOLVED` 未设时回退 `ZWRT_REF`，仍无则 `unknown`；`ZWRT_SHA_SHORT` 读取但当前说明文本未使用）。`ZWRT_KVER` 是单个值：CI 中发布 job 把各 target 的 `build-meta.env` 依次写入 `GITHUB_ENV`，后读到的值会覆盖先前值，因此多 target 的 Release 说明只显示最后一份的内核版本。
- **目录安全校验**：`ASSET_ARG` 绝对路径或调用者当前目录相对；`mkdir -p` 后 `cd` 取真实路径 `ASSETS`。拒绝 `ASSETS` 为 `/`、调用者当前目录、当前目录的祖先（`case "$(pwd)/" in "$ASSETS"/*`），以及 `git -C "$ASSETS" rev-parse --show-toplevel` 成功且等于 `ASSETS`（Git 仓库根）的情形；打印 `::error::拒绝使用危险产物目录`/`Git 仓库根目录` 并退出 1。**注意**：这是在原目录上就地整理，且随后会删除所有子目录；CI 先 `cp -al assets release-assets` 后在副本上运行，保留 `assets` 供分支发布。本地应传专用副本。
- **流程**：
  1. 读取标签、名称（缺失由 `${2:?}`/`${3:?}` 报错非零）；立即向 `GITHUB_OUTPUT` 追加 `tag=<标签>`、`name=<名称>`（即使后续失败也已写入）。
  2. 用 `find "$ASSETS" -mindepth 4 -maxdepth 4 -type f` 只选取四层路径的普通文件，名称匹配 `*.bin`、`*.itb`、`*.tar.gz`、`*.tar.zst`、`profiles.json`、`*.manifest`、`*.buildinfo`、`public-key.pem`。对 `images/<board>/<subtarget>/<file>` 或 `packages/<board>/<subtarget>/<file>` 计算 `target=<board>/<subtarget>`、`base=<file>`、`target_id=<board>-<subtarget>`，目标路径为 `$ASSETS/$base`，但：`profiles.json` 属于非主目标时改名为 `profiles-<target_id>.json`；`config.buildinfo`、`feeds.buildinfo`、`version.buildinfo` 属于非主目标时改名为 `<target_id>-<base>`。其它文件的 basename 不变；若目标已存在：内容经 `cmp -s` 相同则跳过源文件（稍后连同子目录被清理，根目录保留一份，用于多 target 同内容 `public-key.pem`），内容不同则报 `::error::展平产物时文件名冲突且内容不同: <源相对路径> -> <目标>` 并退出 1（此前已移动的文件不回滚）。
  3. 无论是否还有未匹配的深层文件，执行 `find "$ASSETS" -mindepth 1 -type d -exec rm -rf {} + 2>/dev/null || true` 删除全部子目录（例如原始包目录、未匹配到四层的文件一并消失）；**不删除任何顶层已有文件**。已扁平化的输入（测试/旧调用）保持原样。
  4. 统计顶层普通文件中除 `README.md`、`sha256sums.txt` 外的数量 `n`；若 `n==0`，报 `::error::没有任何可发布的产物` 并退出 1。
  5. 生成 `$ASSETS/sha256sums.txt`：在 `ASSETS` 内 `find . -maxdepth 1 -type f`，匹配 `*.bin`、`*.itb`、`*.tar.gz`、`*.tar.zst`、`public-key.pem`、`profiles.json`、`profiles-*.json`、`*.manifest`、`*.buildinfo` 的文件按字节序 `sort -z` 后 `sha256sum`，路径形如 `./文件名`。说明文件、清单自身和旧签名不在覆盖范围；脚本**不会删除旧的 `sha256sums.txt.sig`**（后续 `sign-release.sh` 会先删除再重签；只执行 compose 不签名时旧签名可能残留）。
  6. `README.md` 覆写生成（UTF-8）：首行“由 `<ZWRT_REPOSITORY 或 unknown>` 构建。”；表格列出 `ZWRT 引用`（`REF_RESOLVED`）、`提交哈希`（`ZWRT_SHA`）、`内核版本`（`ZWRT_KVER`）；逐项说明固件镜像、软件包/kmod 压缩包、SDK/ImageBuilder/工具链 `.tar.zst`、各目标 `profiles*.json`、`public-key.pem`、`sha256sums.txt` 与 `.sig`；提示用 `bash scripts/verify-release.sh <下载目录>` 验签及设备端 fwupdate 验签；说明默认 Aurora 主题；最后嵌入 `ls -l "$ASSETS" | tail -n +2` 的清单代码块。所有缺失的环境元数据都降级为 `unknown`，不会因此中断生成。
- **输出/退出**：就地修改 `ASSETS`（移动文件、删除子目录、生成 `sha256sums.txt` 与 `README.md`），标准输出打印清单；可选写 `GITHUB_OUTPUT` 的 `tag`/`name`。成功 0；危险目录、文件冲突、无可发布产物、参数缺失、IO 失败等非零。`cmp` 判定为相同的文件不会移动到根（源文件被后续目录清理删除，根目录已有同内容副本）。
- **关系与注意**：`publish` job 在 `verify-release`/签名前调用 `compose-release.sh release-assets <tag> <name>`；`sign-release.sh` 签它生成的 `sha256sums.txt`，`verify-release.sh` 依赖清单覆盖；`publish-release.sh` 上传 `README.md` 以外的顶层文件（通常扁平）。多 target 的 `profiles.json`/三类 `.buildinfo` 按主目标保留原名、其它目标加 `<目标ID>-` 前缀；其它同名文件（如 `*.manifest`、各 `.tar.gz`/`.tar.zst`）必须内容一致或名字唯一，否则冲突失败。`ZWRT_KVER` 的单值限制意味着多 target 且内核版本不同时 Release 说明只反映最后读取的一份。

## 七、签名与验签工具

### build-usign-host.sh

源码：[scripts/build-usign-host.sh](../scripts/build-usign-host.sh)

- **用途**：在宿主机上从 OpenWrt `usign` 的锁定提交编译独立可执行文件，供发布签名、验签与发布前自检使用；不依赖系统包管理器或 OpenWrt `libubox`。
- **用法**：`bash scripts/build-usign-host.sh <输出路径>`。
- **环境变量**：`FORCE`（仅当精确等于 `1` 时强制重编；默认 `0`）；`USIGN_REPO`（默认 `https://github.com/openwrt/usign.git`）；`CC`（C 编译器命令，默认 `cc`，按单个命令名通过 `command -v` 查找并以 `"$CC_BIN"` 执行，不能带参数字符串）。
- **流程**：
  1. 若 `$OUT` 已可执行（`-x`）且 `FORCE != 1`，直接打印“复用已编译的 usign: <路径>”并退出 0——只检查可执行位，**不校验其版本、来源或哈希**。
  2. 校验 `CC` 与 `git` 命令存在，否则对应 `::error::` 退出 1。
  3. `WORK=$(mktemp -d)`，EXIT trap `rm -rf "$WORK"`；在 `$WORK/src` 中 `git init`、设置 `origin`、`git fetch --depth 1 origin c4c72b1b07945ee192361dc751291a7c98d6adcd`、`git checkout --detach FETCH_HEAD`，读取 HEAD 与锁定提交比较；不一致输出 `::error::` 退出 1。
  4. `mkdir -p "$(dirname "$OUT")"`；用 `$CC -O2 -std=gnu99 -Wall -Werror -I"$WORK/src"` 编译源码中的 `ed25519.c`、`edsign.c`、`f25519.c`、`fprime.c`、`sha512.c`、`main.c`、`base64.c`（不定义 `USE_LIBUBOX`，使用源码自带 `base64.c`），输出到 `$OUT.tmp`；`chmod 0755 "$OUT.tmp"` 后 `mv -f "$OUT.tmp" "$OUT"`；打印已从锁定提交前 12 位编译的提示。
- **输出/退出**：成功时在指定路径生成可执行 `usign`（先写临时文件再原子改名）；复用已有文件时无新产物；成功 0，缺编译器/git、fetch 或校验失败、编译失败等非零（`set -euo pipefail`）。编译失败不会删除可能残留的 `$OUT.tmp`，但不会破坏此前的 `$OUT`。
- **关系与注意**：`publish` job 设置 `FORCE=1` 编译到 `$RUNNER_TEMP/zwrt-usign/usign`，每次新鲜构建；`verify-release.sh` 在找不到可用 `usign` 时于私有临时目录自动调用本脚本；`sign-release.sh` 不会自动编译。构建 usign 的 `git fetch` 无自动重试，但受 `configure-github-proxy.sh` 的 Git 重写/`RAW_GITHUB_PROXY` 影响；离线环境需预先提供 `USIGN` 或已有输出文件。

### sign-release.sh

源码：[scripts/sign-release.sh](../scripts/sign-release.sh)

- **用途**：用 Ed25519 固件私钥对发布校验清单 `<发布目录>/sha256sums.txt` 生成 usign 兼容的分离式签名 `<发布目录>/sha256sums.txt.sig`，并在失败时阻止后续发布。
- **用法**：`bash scripts/sign-release.sh <发布目录> [公钥文件]`。公钥文件缺省用仓库 `keys/firmware-signing.pub`。
- **环境变量**：`FIRMWARE_SIGN_KEY` **必填**，usign 私钥文件全文（CI 中来自仓库 Secret）；为空则 `::error::` 退出 1。`USIGN` 可选：显式指定 usign 可执行文件；未设置时依次尝试 `$REPO_DIR/tools/usign/usign` 与 PATH 中的 `usign`，找不到或不可执行则报错并提示先运行 `build-usign-host.sh`（不会自动编译）。`TMPDIR` 可用于临时文件位置。
- **流程**：
  1. `ASSETS="$(cd "$1" && pwd)"`；`PUBKEY` 为第二参数或仓库公钥；要求 `FIRMWARE_SIGN_KEY` 非空、`$ASSETS/sha256sums.txt` 非空、公钥文件非空、`USIGN` 可执行，否则对应 `::error::` 退出 1。
  2. 创建临时私钥文件 `KEY_FILE=$(mktemp "${TMPDIR:-/tmp}/zwrt-firmware-key.XXXXXX")`，trap 退出时删除；以 `umask 077` 和 `printf '%s'` 写入私钥全文（不额外加换行）。用 `usign -F -s "$KEY_FILE"` 与 `usign -F -p "$PUBKEY"` 计算指纹，任一为空或不相等则输出 `::error::FIRMWARE_SIGN_KEY 与 <公钥> 不配对（或不是有效 usign 私钥）`，退出 1（此检查在删除旧签名之前）。
  3. `rm -f "$SIGNATURE"` 删除旧签名；执行 `usign -S -m "$MANIFEST" -s "$KEY_FILE" -x "$SIGNATURE" -c "ZWRT firmware release manifest" 2>/dev/null`，将签名文件 `chmod 0644`。
  4. 立即用 `usign -q -V -m "$MANIFEST" -p "$PUBKEY" -x "$SIGNATURE"` 自检；失败则 `rm -f "$SIGNATURE"` 并输出 `::error::固件清单签名生成后自检失败`，退出 1。
  5. 成功打印“已签名发布清单：sha256sums.txt -> sha256sums.txt.sig”及公钥指纹。
- **输出/退出**：只生成/覆盖 `$ASSETS/sha256sums.txt.sig`（不改动清单或附件，不写 `GITHUB_*`）；成功 0，缺私钥/清单/公钥/工具、密钥不配对、签名或自检失败等非零。密钥仅经环境变量进入并写入权限受限的临时文件，不出现在命令行或日志；日志仅打印公钥指纹。
- **关系与注意**：`publish` job 依次执行 `compose-release.sh` → `sign-release.sh` → `verify-release.sh`，然后才 `publish-release.sh` 与分支发布；签名使用的公钥必须是仓库固定公钥（或显式传入并自行确保可信）。签名的内容只是 `sha256sums.txt`，不直接签每个附件；文件完整性与覆盖范围由 `verify-release.sh` 验证。旧签名会在配对检查通过后被删除再重签；`USIGN` 解析逻辑不检查已有 `tools/usign/usign` 的版本，只要求可执行。

### verify-release.sh

源码：[scripts/verify-release.sh](../scripts/verify-release.sh)

- **用途**：在宿主机验证一份下载的发布目录：先验证 `sha256sums.txt` 的 Ed25519 签名，再核对清单恰好覆盖发布目录的顶层附件，最后逐文件校验 SHA-256。
- **用法**：`bash scripts/verify-release.sh <发布目录> [公钥文件]`。缺省公钥为仓库 `keys/firmware-signing.pub`。
- **环境变量**：`USIGN` 可选。若指定但不可执行则报错退出 1；未设置时依次尝试 `$REPO_DIR/tools/usign/usign`、PATH 中的 `usign`，都没有时创建 0700 私有临时目录并用 `build-usign-host.sh` 按锁定提交编译 usign（其日志重定向到 stderr；需要 git 与 C 编译器，GitHub 可达/代理），退出时清理临时目录与临时文件。`TMPDIR` 可用于临时文件位置。
- **流程**：
  1. `ASSETS` 与 `PUBKEY` 解析；`MANIFEST="$ASSETS/sha256sums.txt"`，`SIGNATURE="$MANIFEST.sig"`。清单/签名任一缺失或为空、公钥缺失或为空 → “验证失败：…”并退出 1。
  2. 解析/自动构建 `USIGN` 并确认可执行（不可执行则清理临时目录后退出 1）。
  3. **先验签**：`usign -q -V -m "$MANIFEST" -p "$PUBKEY" -x "$SIGNATURE"`；失败输出“验证失败：sha256sums.txt 的 Ed25519 签名无效或清单已被篡改”并退出 1。成功打印“签名有效：<公钥 basename> 指纹 <usign -F -p>`”。
  4. **覆盖范围检查**：从清单每行取第二列路径，去掉前导 `./`，按 `LC_ALL=C sort` 得到 `LISTED`；再对 `$ASSETS` 顶层普通文件（`find . -maxdepth 1 -type f`）排除 `README.md`、`sha256sums.txt`、`sha256sums.txt.sig` 后按同样规则排序得到 `ACTUAL`。两者用 `diff -u` 比较，不同则输出“验证失败：发布目录存在未签名或缺失的清单条目：”并附 diff，退出 1。**只核对顶层普通文件**：不检查子目录内的额外文件或符号链接，`README.md` 内容也不受签名保护（可被替换）。
  5. **逐文件哈希**：`( cd "$ASSETS" && sha256sum -c sha256sums.txt )`；任一行不匹配或文件缺失使 `sha256sum` 非零，脚本以 `set -e` 退出非零；全部通过后打印“验证通过：签名、清单覆盖范围及全部文件 SHA-256 均正确。”
- **输出/退出**：只读发布目录，不修改文件；需要时仅在自己的临时目录生成 usign；成功 0，签名/清单/公钥/覆盖/哈希/工具错误非零（退出码 1 或 `sha256sum` 的非零）。`verify-release.sh` 使用绝对路径定位公钥时建议默认用仓库内置公钥，不用发布目录里附带的任意公钥。
- **关系与注意**：`publish` job 在签名后、创建 Release 前调用；用户下载附件后按 [签名与验签](SIGNING.md) 调用。清单按 `sha256sum` 文本格式解析（第二列文件名；生成的文件名不含空格）；只验证清单覆盖的顶层文件集合，**不能发现子目录夹带**，下载与解压时应保持目录结构受控。自动编译 usign 失败也会使验签失败，不会跳过验证。

## 八、发布与分支清理

### publish-release.sh

源码：[scripts/publish-release.sh](../scripts/publish-release.sh)

- **用途**：通过 Gitea API 创建或替换同名 Release：先创建草稿、逐个上传 `<产物根目录>` 下除 `README.md` 外的全部文件为附件，全部成功后才撤销草稿；任何失败自动尝试删除本次草稿。
- **用法**：`bash scripts/publish-release.sh <产物根目录> <发布标签> <发布名称> <仓库全名>`。
- **环境变量**：`GITEA_TOKEN` 必填（空则拒绝发布，退出 1）；`GITEA_API_URL` 可选，未设置回退 `GITHUB_API_URL`（Gitea Actions 提供），都为空或为空串则退出 1。`TMPDIR` 可选用于临时目录。
- **依赖**：`curl`、`python3`（用于 URL 编码、JSON 构造/解析、URL 查询参数编码）、`find`/`sort`/`du`。输入目录须存在并含非空的 `README.md`，否则退出 1。
- **流程**：
  1. 解析参数 `ASSETS`（`cd` 后的绝对路径）、`TAG`、`NAME`、`REPO`；规范化 API 地址并校验 token、README、python3。
  2. `WORK=$(mktemp -d "${TMPDIR:-/tmp}/zwrt-release.XXXXXX")`；在 `$WORK/curl.cfg`（`umask 077`）写入 `header = "Authorization: token <GITEA_TOKEN>"`；`api()` 为 `curl --silent --show-error --connect-timeout 15 -K "$CURL_CFG" "$@"`。定义 EXIT trap：若尚未成功发布（`PUBLISHED=0`）且已得到新 `RELEASE_ID`，尽力 `DELETE $API/repos/$REPO/releases/$RELEASE_ID`（输出抑制、失败忽略）；最后删 `$WORK`。
  3. 对 `GET $API/repos/$REPO/releases/tags/<URL编码 TAG>` 取 HTTP 状态：连接失败报错退出 1；`200` 解析旧 `id`，缺失报错退出 1，执行 `DELETE …/releases/<旧ID>`（仅接受 200/204，否则打印错误状态与响应前 600 字节并退出 1）；再 `DELETE …/tags/<URL编码 TAG>`，200/204/404 继续，其它状态仅 `::warning::` 并继续尝试创建；`404` 表示不存在旧发布继续；其它状态打印失败并退出 1。**替换语义是先删旧 Release 与标签再新建**：若后续创建/上传失败，旧 Release 已被删除，无法回滚。
  4. 生成创建请求 JSON：`{"tag_name":TAG,"name":NAME,"body":<README.md UTF-8 内容>,"draft":true,"prerelease":false}`（用 Python `json.dumps(ensure_ascii=False)` 写文件避免引号/换行破坏请求）。`POST $API/repos/$REPO/releases` 以 `--data-binary @create.json`；接受 200/201，否则打印错误状态和响应前 600 字节并退出 1；解析新 `id`，为空报错退出 1，记入 `RELEASE_ID`。
  5. 枚举附件：`find "$ASSETS" -type f ! -name README.md -print0 | sort -z`（递归；只排除任意层名为 `README.md` 的文件；通常目录已扁平）。无附件报错退出 1。逐个打印 `[i/total] 上传 <basename>（<du -h 大小>）`，`URL编码 basename`，调用 `POST …/releases/$RELEASE_ID/assets?name=<encoded>`，`-F "attachment=@<文件>"`；curl 非零或 HTTP 非 200/201 → 输出错误（响应前 600 字节）并退出 1。若多个子目录有同名文件会以 basename 上传，可能发生覆盖/冲突。
  6. 全部上传完毕后 `PATCH …/releases/$RELEASE_ID`，JSON `{"draft":false}`；仅接受 200，否则报错退出 1。成功后置 `PUBLISHED=1`（trap 不再删除），从响应取 `html_url`，有则打印“已发布 <url>”，否则打印“已发布 Release TAG（REPO）”。
- **输出/退出**：外部副作用是创建/替换 Release 并上传附件；标准输出/错误为进度与诊断；不写 `GITHUB_OUTPUT`（工作流中该步骤无下游输出依赖）。成功 0；参数/环境缺失、旧发布查询/删除失败、创建草稿失败、无附件、任一上传失败、发布 PATCH 失败等非零（多为 1）；失败时尽力清理本次草稿，但清理请求失败被忽略，可能残留草稿（不会对外作为正式发布）。token 只写入私有临时 curl 配置（目录默认 0700），不出现在命令行参数、URL 或正常输出；错误输出最多回显响应前 600 字节。无上传重试/整体超时（仅连接超时 15 秒），大附件上传依赖 curl 持续连接。
- **关系与注意**：`publish` job 在 `verify-release.sh` 通过后调用 `publish-release.sh release-assets "$tag" "$name" "${GITHUB_REPOSITORY}"`，`id: release` 仅为步骤标识。替换同名标签前会删除旧 Release 与旧标签；若创建新发布失败，仓库短时无该 Release/标签。

### publish-branch.sh

源码：[scripts/publish-branch.sh](../scripts/publish-branch.sh)

- **用途**：把多个 target 的固件、元数据、Target 软件包与内核模块整理成 `targets/<board>/<subtarget>/…` 布局，生成校验和与 `BUILD-INFO.md`，提交到一个新分支并强制推送（通常为 `ci-artifact/<北京时间>`）。
- **用法**：`bash scripts/publish-branch.sh <产物根目录> <分支名> <仓库全名>`。
- **环境变量**：
  - `GITHUB_OUTPUT`：可选（缺省 `/dev/null`），成功推送后追加 `branch=<分支名>`。
  - `ZWRT_PUSH_URL`：可选；非空时直接作为推送 URL（本地测试/裸仓库），此时不需要 `GITEA_SERVER_URL`/`GITHUB_SERVER_URL`/`GITEA_TOKEN`，也不启用 askpass。注意此模式仍使用当前环境的 Git 凭据/提示设置。
  - `GITEA_SERVER_URL` 或 `GITHUB_SERVER_URL`：未设 `ZWRT_PUSH_URL` 时必需，用于拼 `${SERVER}/${REPO}.git`（去掉末尾 `/`），都为空则退出 1。
  - `GITEA_TOKEN`：未设 `ZWRT_PUSH_URL` 时必需（为空退出 1），经 `GIT_ASKPASS` 提供给 Git；用户名取自 `REPO` 第一个 `/` 前的部分（脚本导出覆盖 `ZWRT_GIT_USER`）；`GIT_TERMINAL_PROMPT=0`。
  - `ZWRT_REF`、`ZWRT_SHA`、`GITHUB_SHA`/`GITEA_SHA`：可选，仅用于 `BUILD-INFO.md` 展示（缺省 `unknown`；`ZWRT_SHA` 在循环中会被各 `build-meta.env` 的值覆盖）。
  - `ZWRT_KVER`、`ZWRT_KREL`、`ZWRT_VERMAGIC`：从每个 `<packages>/<board>/<subtarget>/build-meta.env` 读取（`set -a; . file; set +a`），三个都必须非空（`${VAR:?}`），否则退出非零。该文件由 `pack-packages.sh` 生成，是受信构建产物（被当 shell 片段 source）。
- **输入目录约定**：`SRC`（`cd "$1" && pwd`）；必须存在至少一个 `packages/<board>/<subtarget>/build-meta.env`（`find "$SRC/packages" -mindepth 3 -maxdepth 3 -type f -name build-meta.env | sort`），否则 `::error::产物目录没有 target 元数据…` 退出 1；对每个 `rel=<board>/<subtarget>`，`images/$rel` 必须存在且至少有一个文件，否则 `::error::` 退出 1。
- **流程**：
  1. `WORK=$(mktemp -d)`，EXIT trap 删除；`cd "$WORK"`；`git init -q -b "$BRANCH"`；配置提交者 `ZWRT CI <zwrt-ci@noreply.localhost>`。
  2. 逐个 target：`source` 其 `build-meta.env`；拼 `KMOD_DIR="<ZWRT_KVER>-<ZWRT_KREL>-<ZWRT_VERMAGIC>"`；建 `targets/<board>/<subtarget>/packages` 与 `…/kmods/<KMOD_DIR>`。把 `images/<board>/<subtarget>/` 的**顶层文件中所有非 `*.tar.zst` 文件** `cp -a` 到 `targets/<board>/<subtarget>/`（含固件、`profiles.json`、`.manifest`、`.buildinfo`、`public-key.pem` 等；SDK/ImageBuilder/工具链归档只随 Release，不进分支）；`cp -a` 该 target 的 `packages/.` 到 `…/packages/`；`cp -a` 该 target 的 `kmods/$KMOD_DIR/.` 到 `…/kmods/$KMOD_DIR/`；若存在非空 `public-key.pem` 复制到目标顶层。`packages.adb` 或 `index.json` 缺失只打印 `::warning::` 不阻断；打印每个 target 的顶层固件/元数据文件数、包目录文件数、kmod 文件数。
  3. 在 `$WORK` 内计算 `sha256sums.txt`：`find . -path ./.git -prune -o -type f ! -name sha256sums.txt -print0 | sort -z | xargs -0 sha256sum`，覆盖当时 `targets/` 下已经生成的全部产物；`BUILD-INFO.md` 在本步之后才写，因此不在 `sha256sums.txt` 覆盖范围内。
  4. 写入 `BUILD-INFO.md`（UTF-8）：`# CI 产物 <branch>`；项目符号列出 `ZWRT 引用`（`${ZWRT_REF:-unknown}`，来自环境，通常为 workflow 的输入 ref 如 `next`）、`目标架构`（`aarch64_cortex-a53`）、`生成时间`（`TZ=Asia/Shanghai date +%Y-%m-%dT%H:%M:%S%z`）、`ZWRT 提交`（`ZWRT_SHA` 或 `unknown`）、`触发的提交`（`GITHUB_SHA` 或 `GITEA_SHA` 或 `unknown`）；说明目录布局对齐 immortalwrt 官方软件仓库；按 target 输出顶层/`packages`/`kmods` 文件数 Markdown 表格；注明校验和见 `sha256sums.txt`。
  5. `git add -A && git commit -q -m "ci: <branch>"`（独立历史，新根提交或当前初始化工作区）；非 `ZWRT_PUSH_URL` 模式创建 `$WORK/git-askpass.sh`（0700，按 `*Username*` 返回 `${ZWRT_GIT_USER:-git}`、按 `*Password*` 返回 `${GITEA_TOKEN:-}`，其它 exit 1），导出 `ZWRT_GIT_USER="${REPO%%/*}"`、`GIT_ASKPASS`、`GIT_TERMINAL_PROMPT=0`；`git push --force "$PUSH_URL" "$BRANCH"`（`PUSH_URL` 为 `ZWRT_PUSH_URL` 或 `${SERVER}/${REPO}.git`）。
  6. 成功打印“已推送分支 <branch> 到 <REPO>”，写 `GITHUB_OUTPUT` 的 `branch=<branch>`。
- **输出/退出**：在本地临时仓库中提交并强制推送目标分支；标准输出统计/提示；可选写 `GITHUB_OUTPUT`；不写 `GITHUB_ENV`。成功 0；缺 target 元数据、某 target 镜像目录缺失/为空、缺必需变量、Git 操作/推送失败、缺 server/token 等非零（`set -euo pipefail`）。`mktemp` 临时目录退出时删除。
- **关系与注意**：`publish` job 在整理 `staging` 后调用 `publish-branch.sh staging "$branch" "${GITHUB_REPOSITORY}"`（`if: always()`，所以 Release 创建失败时仍尝试分支发布），随后 `prune-branches.sh` 清理旧分支。每 target 的 `build-meta.env` 决定各自 kmods 目录名；`sha256sums.txt` 不含 `BUILD-INFO.md`；`images` 复制排除所有 `*.tar.zst`（不仅 `zwrt-*`）；若 `images/$rel` 仅含 `.tar.zst` 也会通过“目录非空”检查但分支中没有固件。令牌不写入 URL/命令行/日志，存放在受限临时 askpass 脚本中；`git push --force` 会覆盖同名远端分支。`build-meta.env` 直接 `source`，不可信目录不应作为输入。

### prune-branches.sh

源码：[scripts/prune-branches.sh](../scripts/prune-branches.sh)

- **用途**：通过 Gitea API 分页列出仓库分支，只保留字典序最新的 N 个 `ci-artifact/*` 分支，删除更旧的产物分支。
- **用法**：`bash scripts/prune-branches.sh <仓库全名> <保留个数>`。
- **环境变量**：`GITEA_TOKEN` 必填（为空退出 1）；`GITEA_API_URL` 可选，未设置回退 `GITHUB_API_URL`，都为空则退出 1；`TMPDIR` 可选用于临时文件。需要 `curl`、`python3`。
- **参数校验**：`KEEP` 必须是非空纯数字串（允许前导零），按十进制 `$((10#$KEEP))` 解析；否则 `::error::` 退出 1。`KEEP` 可以为 0。仓库全名通过 `${1:?}` 必填。
- **流程**：
  1. 创建 `WORK=$(mktemp -d "${TMPDIR:-/tmp}/zwrt-prune.XXXXXX")`，trap 退出删除；以 `umask 077` 写 `$WORK/curl.cfg` 的 `Authorization: token` 头；`api()` = `curl --silent --show-error --connect-timeout 15 -K "$CURL_CFG" "$@"`。
  2. 分页读取 `GET $API/repos/$REPO/branches?page=$PAGE&limit=50`（`PAGE_SIZE=50`，从 1 开始）：curl 失败或 HTTP 非 200 → `::error::` 并退出 1（非 200 时打印响应前 600 字节到 stderr）。用 Python 解析 JSON 数组（不是数组则失败退出）；把每项 `name` 中 `startswith("ci-artifact/")` 且不含换行符的名称追加到 `$WORK/branches.txt`；打印该页**原始返回条数**。返回条数 `< 50` 则结束分页，否则 `PAGE++`；若 `PAGE > 200`（最多请求 200 页、每页 50，即超过约 10000 条分支时）输出 `::error::Gitea 分支列表分页超过安全上限` 并退出 1（此时尚未执行删除）。
  3. 将收集到的分支名按 `LC_ALL=C sort -r` 倒序排序（依赖分支名 `ci-artifact/YYYYMMDD-HHmmss` 的字典序即时间序），得到数组 `branches`；打印现有数量与保留数。若数量 `<= KEEP`，打印“无需清理”并退出 0。
  4. 对索引从 `KEEP` 起的每个分支（即较旧的）：打印“删除旧分支: <name>”，用 Python `urllib.parse.quote(name, safe="")` 编码，`DELETE $API/repos/$REPO/branches/<enc>`，取 HTTP 状态（curl 失败记 `000`）：200/204 视为成功；404 打印 `::warning::分支 <name> 已不存在，跳过`；其它打印 `::warning::删除 <name> 失败（HTTP <code>），跳过`并最多回显响应前 300 字节到 stderr。**单条删除失败不使脚本失败**，继续下一条。
  5. 结束打印“清理完成，剩余 <min(分支总数, KEEP)> 个”（按预期计算，不重新查询实际剩余），退出 0。
- **输出/退出**：只读列表 + 删除 API 副作用；标准输出进度与告警；不写 `GITHUB_*` 文件。成功（含无需清理及部分删除仅告警）0；缺 token/API 地址、非法 KEEP、分页/HTTP 查询失败、响应非 JSON 数组、分页超安全上限等非零（1 或 Python 退出状态）。`::warning::` 的删除失败不会反映到退出码。
- **关系与注意**：`publish` job 在分支推送后执行 `bash repo/scripts/prune-branches.sh "${GITHUB_REPOSITORY}" 4`，带 `continue-on-error: true`。只清理 `ci-artifact/` 前缀分支，按名称倒序保留前 `KEEP` 个；若命名不符合时间字典序，排序结果是字典序而非真实时间。列表响应每页必须按请求返回最多 50 条，依赖 Gitea 的分页语义；若服务端提前返回不足 50 条，可能漏列较旧分支。删除操作不可撤销。

## 九、工作流与调用链

### 9.1 Gitea Actions 中的调用顺序

| 作业 | 顺序（仅列脚本步骤） | 关键产物/衔接 |
| :--- | :--- | :--- |
| `prepare` | `configure-github-proxy.sh` → `configure-cargo-mirror.sh` → `resolve-commit.sh` → （内联计算北京时间日期）→ `checkout-zwrt.sh zwrt-scan <sha>` → `gen-config.py --matrix zwrt-scan` | `sha`/`short`/`date`/`matrix` 为 job outputs；矩阵由 `GITHUB_OUTPUT` 写出 |
| `build`（矩阵） | 清残留 → 检出本仓库 → `configure-github-proxy.sh`、`configure-cargo-mirror.sh` → `checkout-zwrt.sh zwrt <sha>` → （内联写入 APK 密钥）→ `install-deps.sh` → `setup-host-llvm.sh zwrt` → `prepare-tree.sh zwrt` → `aurora-default-theme.sh zwrt` → `apply-patches.sh zwrt` → `install-firmware-signing-key.sh zwrt` → `gen-config.py zwrt` → `validate-config.sh zwrt` → `download-sources.sh zwrt` → `build.sh zwrt build.log` →（仅失败时）`diagnose-kernel.sh zwrt build.log` → `collect-images.sh zwrt out/images/<target>` → `pack-packages.sh zwrt dist/<target>` | `gen-config` 写 `ZWRT_DEVICES` 等供 `validate-config`；`build.sh` 的 `rc` 写 `GITHUB_OUTPUT`；`collect-images` 输出 `out/images`、`pack-packages` 输出 `dist` 并上传 artifact；`pack-packages` 的 `build-meta.env` 随 artifact 上传 |
| `publish` | `configure-github-proxy.sh`、`configure-cargo-mirror.sh` → `FORCE=1 build-usign-host.sh $RUNNER_TEMP/zwrt-usign/usign` → 下载 artifacts → 读取 `build-meta.env` 到 `GITHUB_ENV` → （内联生成标签/名称/分支名）→ `compose-release.sh release-assets <tag> <name>` → `sign-release.sh release-assets keys/firmware-signing.pub` → `verify-release.sh release-assets keys/firmware-signing.pub` → `publish-release.sh release-assets <tag> <name> "$GITHUB_REPOSITORY"` → 整理 `staging` → `publish-branch.sh staging <branch> "$GITHUB_REPOSITORY"` → `prune-branches.sh "$GITHUB_REPOSITORY" 4` | `compose-release` 的 `tag`/`name` 经 `GITHUB_OUTPUT` 供后续步骤；`publish-branch` 读每 target `build-meta.env` 的 KVER/KREL/VERMAGIC；`sign/verify` 使用独立固件密钥；`GITEA_TOKEN` 仅经 env/secrets |

完整触发方式、超时、清理与上传步骤见 [CI 流水线](CI-PIPELINE.md)。

### 9.2 本地最短路径与数据流

[本地构建指南](LOCAL-BUILD.md) 中的主流程脚本顺序：

```text
prepare-tree.sh
  → aurora-default-theme.sh
  → apply-patches.sh
  → setup-host-llvm.sh
  → install-firmware-signing-key.sh
  → gen-config.py
  → validate-config.sh
  → download-sources.sh
  → build.sh
  → collect-images.sh
  → pack-packages.sh
（发布模拟）compose-release.sh → sign-release.sh → verify-release.sh → publish-release.sh → publish-branch.sh → prune-branches.sh
```

- `install-deps.sh` 在本地通常先于上述步骤手工执行；`configure-github-proxy.sh`/`configure-cargo-mirror.sh` 由 CI 每个 job 调用，本地按需。
- `download-tool.sh` 不是独立阶段，而是经 `DOWNLOAD_TOOL_CUSTOM` 被 make/download.pl 调用；`download-sources.sh` 与 `build.sh` 负责把该变量覆盖成 make 命令行变量。
- `build-usign-host.sh` 独立于构建流程；CI 的 `publish` 每次强制编译，本地 `verify-release.sh` 可按需自动编译，`sign-release.sh` 只查找现成可执行文件。

## 十、维护注意事项汇总

以下是按当前源码核对出的边界与风险，修改实现或文档时应一并考虑：

1. **`build.sh` 的“退出码 2”是 `GITHUB_OUTPUT` 里的 `rc=2`，不是进程退出码**：关键产物齐全但 make 非零时脚本进程仍 `exit 0`（步骤成功，仅 warning）；只有进程失败（通常 `exit 1`）才会触发工作流失败诊断步骤。本地脚本调用方若要区分“部分可选包失败”，需读取传给 `GITHUB_OUTPUT` 的 `rc`，并确保该变量指向可读文件。
2. **`build.sh` 前置错误与产物检查较弱**：初始无 `-e` 时源码目录/日志路径问题不保证立即失败；五类检查只验证“存在至少一个”（镜像/内核包不看大小，只有三类工具归档要求非空），且不清理旧 `bin/`，本地复用旧树可能误判。`download-sources.sh`、`diagnose-kernel.sh` 同样初始无 `-e`，路径无效时可能继续执行 make 或得到不可靠诊断。
3. **破坏性目录参数**：`collect-images.sh`、`pack-packages.sh` 会 `rm -rf` 输出目录，`compose-release.sh` 会删除产物目录的全部子目录；只拒绝有限的危险路径（根、当前目录、源码树/仓库根及其祖先）。务必传专用临时/新建目录，或像 CI 一样在 `release-assets` 副本上运行。
4. **本地镜像下载重试**：`download-sources.sh` 的 `RAW_GITHUB_PROXY` 重试只有在 make 真正使用 `scripts/download-tool.sh` 时才会改写 URL，即同时设置 `DOWNLOAD_TOOL_CUSTOM`（CI 已设）；否则仅重复原路径。`download-tool.sh` 自身接受任意前缀，`configure-github-proxy.sh` 则只接受 `https://gh-proxy.com/`。
5. **`validate-config.sh` 的校验是有限集合**：启用机型数小于 `ZWRT_DEVICES` 只 warning、不失败；大于总数、停建机型是否被重新启用、USB 的 `kmod-fs-cifs`/`samba4-server=m`、`firewall4=y`（仅查 `CONFIG_PACKAGE_firewall4=` 前缀）以及 USB 包是否只装入 USB 机型，均未被严格检查；不设 `ZWRT_DEVICES` 时不做数量比较。脚本内清单与 `gen-config.py` 重复硬编码，改名单需同步两处及本文档。
6. **机型名单漂移风险**：`gen-config.py` 的 `USB_DEVICES` 当前不含上游新增、带双 USB 的 `cmdc_hx5-fm1pro`（见 [软件包选择与镜像定制](PACKAGE-SELECTION.md) 的同步提醒）；`IPTV_EXCLUDED_DEVICES`、`LUCKY_EXCLUDED_DEVICES` 为硬编码，新机型须手工评估并同步。`lucky` 两包的显式 `=m` 仅在它们出现在 `EXTRA_PACKAGES` 时写出，但按机型包列表始终包含它们（CI 的 `EXTRA_PACKAGES` 已包含）；本地删除它们会导致配置意图与按机型列表不一致。
7. **`pack-packages.sh` 的硬编码**：目标架构固定 `aarch64_cortex-a53`，内核版本按 `kernel-7.3` 文件名与 `LINUX_VERSION-7.3` 正则提取，发布号默认回退 `1`；上游更换内核主/次版本或目标架构后需同步修改，否则会得到错误命名或 `unknown` vermagic，甚至 Python 读文件失败。暂存目录 `${RUNNER_TEMP:-/tmp}/zwrt-stage-$TARGET_ID` 固定路径、并发同 target 会冲突，结束后不清理。`APK_SIGN_KEY` 缺失只警告并产出未签名索引；`index.json` 失败仅告警。
8. **多 target 的单值元数据**：CI `publish` job 把各 `build-meta.env` 依次写入 `GITHUB_ENV`，同名的 `ZWRT_KVER` 等标量后者覆盖前者；`compose-release.sh` 生成的 Release 说明中“内核版本”只显示最后一份的值。`pack-packages.sh` 的 `build-meta.env` 才是按 target 的权威值，`publish-branch.sh` 按 target source 它。
9. **`compose-release.sh` 的清理与覆盖**：只搬移四层路径中匹配名称的文件，随后删除所有子目录（未匹配的深层内容丢失）；内容相同重复文件去重（根目录保留已存在的一份），不同内容同名文件报错但此前的移动不回滚；不删除旧 `sha256sums.txt.sig`；`GITHUB_OUTPUT` 的 `tag`/`name` 在校验产物数之前就已写入。生成 `README.md` 对缺失元数据降级为 `unknown`。
10. **覆盖发布不可回滚**：`publish-release.sh` 对同名标签先删除旧 Release 与旧标签再创建草稿；草稿上传失败时会删除本次草稿，但旧 Release 已无法恢复；删除旧标签失败仅 warning。`publish-branch.sh` 以 `--force` 推送同名分支；`sha256sums.txt` 在 `BUILD-INFO.md` 之前生成，**不覆盖 `BUILD-INFO.md`**；`build-meta.env` 被 `source`，仅可接受受信产物。
11. **验签范围与工具复用**：`verify-release.sh` 的覆盖检查只限定顶层普通文件，`README.md` 不参与签名，子目录/符号链接不被检查；`sha256sum -c` 依赖清单文本格式（生成的文件名不含空格/换行）。`build-usign-host.sh` 在输出路径可执行且未设 `FORCE=1` 时直接复用，不验证其版本/内容，安全敏感场景应强制重编；未设 `USIGN` 时 `verify-release.sh` 会联网从 GitHub 拉取并编译，离线环境需预装或指定 `USIGN`。
12. **签名密钥校验边界**：`sign-release.sh` 只验证私钥与传入公钥配对并自签自验；`install-firmware-signing-key.sh` 对公钥只做两行/前缀/Base64 解码 42 字节检查，且 Base64 解码失败可能被管道中的 `grep` 状态掩盖，不构成密码学验证；正式轮换需使用真实 usign 公钥并运行 `tests/test-release-signing.sh` 等回归。
13. **文档与注释口径**：`build.sh` 的结果码 0/1/2 中只有 0/1 是进程退出码，2 是 `GITHUB_OUTPUT` 的 `rc`，其它文档若称为“退出码”应理解为后者；本地代理重试需同时配置 `DOWNLOAD_TOOL_CUSTOM`（见第 4 点）；`gen-config.py` 向 `GITHUB_ENV` 写 `ZWRT_DEVICES`、`ZWRT_DEVICES_ALL` 与 `ZWRT_TARGET` 三项；`validate-config.sh` 的机型数一致性目前只是告警而非硬失败。

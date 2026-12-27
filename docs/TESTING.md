# 测试说明

`tests/` 下是本仓库的离线回归测试，用于在不执行固件编译的前提下快速校验配置生成、
宿主工具登记、工作流约定、CI 辅助脚本以及发布/清理流程。测试只读取仓库源码与夹具，
运行时写入 `mktemp` 临时目录并在结束时清理，不需要准备真实 OpenWrt 源码树、密钥或构建产物。

真实构建、发布与设备验收不在本文范围内，分别参见 [本地构建指南](LOCAL-BUILD.md)、
[CI 流水线](CI-PIPELINE.md) 和 [签名与验签](SIGNING.md)。

---

## 一、运行方式

在 Linux 或 WSL 的仓库根目录逐个执行测试脚本：

```bash
bash tests/test-gen-config-all-packages.sh
bash tests/test-version-display.sh
bash tests/test-gen-config-iptv.sh
bash tests/test-t60g-disabled.sh
bash tests/test-host-llvm.sh
bash tests/test-gitea-ci.sh
bash tests/test-workflow-summary.sh
bash tests/test-multi-target-artifacts.sh
bash tests/test-release-signing.sh
```

每个脚本独立运行、各自创建临时目录；成功时退出码为 0，失败时打印 `FAIL:`、断言信息或错误并以非零码退出。
建议提交前运行全部脚本，也可按改动范围先运行相关脚本。需要依次运行全部脚本时可用：

```bash
for t in tests/test-*.sh; do bash "$t" || break; done
```

除 `tests/test-release-signing.sh` 外，其余脚本支持 `KEEP_WORK=1`：运行后保留临时目录，
并把路径打印到标准错误，便于检查生成的配置、日志或审计记录。发布签名测试始终在退出时清理其临时目录。

### 依赖与网络

测试面向 Linux/WSL 环境，需要：

- `bash`、`python3`（仅标准库）、GNU coreutils、`find`、`grep`、`sed`、`awk`、`diff`、`git`、`gzip`。
- `tests/test-gitea-ci.sh` 还需要 `curl`，只用于访问 `127.0.0.1` 上的本地 Gitea 桩。
- `tests/test-release-signing.sh` 需要可执行的 `usign`：若 `USIGN` 指向可执行文件则使用它，
  否则尝试 `tools/usign/usign`；两者都不可执行时会调用 `scripts/build-usign-host.sh` 编译临时 `usign`，
  这需要 `git`、C 编译器（`cc` 或 `CC` 指定）并从 GitHub 拉取锁定提交的 usign 源码。
  完全离线运行时可复用已有 `usign`（设置 `USIGN` 或放置未被 Git 跟踪的 `tools/usign/usign`）。

当前测试源码不调用 `openssl`、`zip`、`unzip`，也不需要真实 LLVM 工具链或真实 `make`：
CI 测试中的 `make` 为本地假命令，`curl` 仅在下载工具测试中被假命令替代，访问回环桩时使用
真实 `curl`。除上述 `usign` 临时构建的外网拉取外，测试不访问外部网络；Gitea 测试只访问
本机回环地址，多目标测试只推送到本地临时裸仓。
当前工作流没有内置测试 job，这些脚本由维护者在本地运行。

---

## 二、测试一览

| 测试脚本 | 覆盖重点 |
| :--- | :--- |
| [test-gen-config-all-packages.sh](../tests/test-gen-config-all-packages.sh) | 全量用户态包、内核模块与 SDK/ImageBuilder/工具链配置始终开启，旧开关无效 |
| [test-version-display.sh](../tests/test-version-display.sh) | 镜像文件名与系统主显示只保留一段短哈希，内部修订字段与 fwupdate 解析字段保持兼容 |
| [test-gen-config-iptv.sh](../tests/test-gen-config-iptv.sh) | IPTV 包仅编译为 `=m`，纯路由器不携带，旧 `EXTRA_PACKAGES` 调用不回退 |
| [test-t60g-disabled.sh](../tests/test-t60g-disabled.sh) | 暂时停建机型 `ruijie_t60g` 从矩阵、配置、包列表排除，手动点名时报错 |
| [test-host-llvm.sh](../tests/test-host-llvm.sh) | `setup-host-llvm.sh` 登记/幂等/错误分支，工作流不再独立构建 SDK 或使用缓存 |
| [test-gitea-ci.sh](../tests/test-gitea-ci.sh) | 工作流静态约定、检出/重试、下载/构建/镜像配置脚本、Release 发布与回滚、分支清理 |
| [test-workflow-summary.sh](../tests/test-workflow-summary.sh) | 从工作流提取摘要脚本做语法检查，在合成产物上执行发布摘要并检查 Markdown |
| [test-multi-target-artifacts.sh](../tests/test-multi-target-artifacts.sh) | `collect-images`、`compose-release` 多目标展平/去重、`publish-branch` 分支布局 |
| [test-release-signing.sh](../tests/test-release-signing.sh) | 临时密钥下的清单签名、验签、篡改检测、错误密钥与缺失项拒绝 |

---

## 三、各测试说明

### 配置生成与机型选择

#### `tests/test-gen-config-all-packages.sh`

**覆盖**：以两个 target 的最小 `target/linux/.../image/boards/test.mk`（分别声明
`zte_g7606v6`、`zte_f4610u`）调用 `scripts/gen-config.py`，并故意传入
`BUILD_ALL_PACKAGES=0`、`BUILD_ALL_KMODS=0`。断言每份 `.config` 中
`CONFIG_ALL=y`、`CONFIG_ALL_NONSHARED=y`、`CONFIG_ALL_KMODS=y`、`CONFIG_SDK=y`、
`CONFIG_IB=y`、`CONFIG_MAKE_TOOLCHAIN=y` 各恰好出现一次；`miniupnpd-iptables`、
`libwebsockets-openssl`、`MOSQUITTO_LWS` 三个互斥符号被显式关闭且无启用赋值；
`miniupnpd-nftables`、`ttyd`、`luci-app-upnp`、`luci-app-ttyd`、`firewall4` 保持 `=y`；
`firewall` 与 `luci-theme-design` 显式关闭，IPTV 四包仍为 `=m`。日志需标明全量用户态包、
全量内核模块及三类构建工具打包；同时静态检查 `gen-config.py` 不再读取旧
`BUILD_ALL_*` 开关，以及 `validate-config.sh` 在 `defconfig` 后校验全部全量开关。

**夹具/模拟**：自建最小 `target/linux` 目录树调用真实的 `gen-config.py`，不访问网络、
不执行编译；断言由内嵌 Python 完成。

#### `tests/test-version-display.sh`

**覆盖**：用只含 `zte_f7005tv3` 的最小目标树调用真实的 `scripts/gen-config.py`，断言生成配置中
`CONFIG_VERSION_DIST="ZWRT"`、`CONFIG_VERSION_NUMBER="v4.0 20261227 235d0a4"`、
`CONFIG_VERSION_FILENAMES=y` 与 `# CONFIG_VERSION_CODE_FILENAMES is not set` 各恰好出现一次，
且无启用的 `CONFIG_VERSION_CODE_FILENAMES` 赋值；同时检查 `validate-config.sh` 对两个文件名开关都有校验。
然后构造与上游 next 原始模板一致的临时 Git 仓库，对 `scripts/patches/fix-version-display-duplicate-hash.patch`
执行 `git apply --check`、`git apply` 与反向检查，按上游 `version.mk` 的占位符规则替换为实际版本参数
`ZWRT`、`v4.0 20261227 235d0a4`、`r0-235d0a4`，断言 `DISTRIB_DESCRIPTION`、`/etc/banner` 版本行、
`PRETTY_NAME`、`OPENWRT_RELEASE` 都只含一次 `235d0a4`，`DISTRIB_RELEASE` 与 `VERSION_ID` 正确；
`DISTRIB_REVISION`、`/etc/openwrt_version` 对应的 `%C`、`BUILD_ID` 仍保留内部 `r0-235d0a4`。
最后按上游 `IMG_PREFIX` 规则核对文件名前缀为 `zwrt-v4.0-20261227-235d0a4-zte-zx279133-zte_f7005tv3`。

**夹具/模拟**：最小目标树、原始 base-files 模板（banner、openwrt_release、os-release，另附原样的 openwrt_version 文件用于确认其未被修改）与临时 Git 仓库；
不访问网络、不执行真实编译，版本模板渲染由内嵌 Python 按 `%D`/`%V`/`%v`/`%C`/`%R` 规则模拟。

#### `tests/test-gen-config-iptv.sh`

**覆盖**：生成四组配置并检查 `.config`：

- `zte-full`：全量 target `zte/zx279133`，IPTV 四包（`luci-app-zte-iptv`、
  `luci-i18n-zte-iptv-zh-cn`、`zte-iptv-msd`、`zte-iptv-omcproxy`）均只有唯一的 `=m`；
  其余 extras 保持 `=y`（`luci-app-lucky`、`lucky` 为 `=m`）；纯路由器
  `zte_zxslc-sr1010`、`zte_zxslc-sr1010-max`、`zte_zxslc-sr7420` 的 per-device 包不含 IPTV；
  光口机型 `star_sg350h`、`zte_g7606v6`、`cmdc_hx5-fm1pro` 的 per-device 包包含
  `luci-app-zte-iptv`、`luci-i18n-zte-iptv-zh-cn` 与 `lucky`。
- `routers-only`：`DEVICES_INPUT` 只选择三款纯路由器，四包仍为 `=m`，per-device 行只有三款且不含 IPTV。
- `generic-full`：`zx279131/generic` 中停建的 `ruijie_t60g` 不出现在任何启用的
  `DEVICE_` 符号或包列表中，也不启用 `CONFIG_TARGET_ALL_PROFILES`；per-device 只剩
  `zte_f4610u`，其包含上述两个 LuCI IPTV 包和 `lucky`。
- `legacy-extras`：调用方仍把 `luci-app-zte-iptv` 放进 `EXTRA_PACKAGES` 时，四包仍只能为 `=m`，
  且三款纯路由器的 per-device 包仍不含 IPTV。

另外检查仓库工作流的全局 `EXTRA_PACKAGES:` 行不包含 `luci-app-zte-iptv`。

**夹具/模拟**：最小 `target/linux` 机型 `.mk` 夹具加真实 `gen-config.py`；设备清单覆盖
纯路由器、光口机型与停建机型，不访问网络。

#### `tests/test-t60g-disabled.sh`

**覆盖**：用合成的最小上游 image 目录调用 `scripts/gen-config.py` 及其 `--matrix`：

- 正常全量矩阵中两个 target 均仍有可构建机型，所以 `include` 同时包含 `zte/zx279133` 与
  `zx279131/generic`。
- 只有 `ruijie_t60g` 的 `zx279131/generic`（由第二个合成根目录构造，另含
  `zte/zx279133`）被跳过，矩阵只剩 `zte/zx279133`。
- `zx279131/generic` 的 `.config` 中停建机型符号显式为 `is not set`，无启用的
  `DEVICE_ruijie_t60g` 符号、无对应 per-device 包列表，也不依赖 `CONFIG_TARGET_ALL_PROFILES`；
  其余三款机型 `zte_f4610u`、`zte_f7610m0`、`zte_f7610u` 保持启用。
  日志报告停建及“已选择 3 / 3 个机型”，写入 `GITHUB_ENV` 的 `ZWRT_DEVICES`、
  `ZWRT_DEVICES_ALL` 不包含停建机型。
- 手动设置 `DEVICES_INPUT=ruijie_t60g` 时，`--matrix` 与配置生成都必须以非零码失败，
  标准错误包含“已暂时停建”、机型 slug 和 `kernel0` 原因。
- `zte/zx279133` 的全量配置语义不受影响：保留 `CONFIG_TARGET_ALL_PROFILES=y` 与
  `zte_g7606v6` 启用行，且不出现停建机型。

**夹具/模拟**：两份临时 `target/linux` 目录树，其中第二份仅让 `zx279131/generic`
剩下停建机型；其余机型与日志均由真实 `gen-config.py` 生成，不访问网络、不执行编译。
注意测试脚本分组提示 echo 中“仅有 T60G 的 zx target”与实际夹具（只有 T60G 的是
`zx279131/generic`，`zte/zx279133` 仍有 `zte_g7606v6`）不一致；该行为属输出消息，
未随注释重构修改，实际断言以矩阵结果为准。

### 宿主工具、CI 与摘要

#### `tests/test-host-llvm.sh`

**覆盖**：

- 用假的 LLVM 工具目录测试 `scripts/setup-host-llvm.sh`：伪造 `clang` 输出
  `Ubuntu clang version 18.1.3 (1ubuntu1)`，并提供 `llc`、`opt`、`llvm-dis`、`llvm-strip`
  可执行占位文件。检查登记后 `zwrt/llvm-bpf/bin` 是指向假工具目录的符号链接、
  `.llvm-version` 记录版本且日志包含版本；重复执行保持登记不变；缺少任一配套工具时报错；
  clang 版本为 `10.0.0` 时报“要求 >= 12”且不破坏已有登记。
- 静态解析工作流并检查：没有独立 `build-sdk` 作业、没有 `actions/cache` 或 SDK 缓存键/步骤；
  `prepare` 解析提交与日期；`build` 超时为 720 分钟、按“清理残留→检出本仓库→检出上游”顺序执行、
  不单独编译工具链或下载缓存产物、只调用一次 `setup-host-llvm.sh`、使用固定的全量
  `gen-config.py` 调用、提交/日期取自 `prepare` 输出、旧构建开关/输入已移除；
  同时检查 `validate-config.sh` 拦截 `CONFIG_USE_LLVM_BUILD` 并检查
  `CONFIG_USE_LLVM_PREBUILT`，以及 `install-deps.sh` 的安装列表含 `clang` 与 `llvm`。

**夹具/模拟**：临时目录中的假可执行文件与 Python 静态文本检查；不安装 LLVM、不编译、不联网。

#### `tests/test-gitea-ci.sh`

**覆盖**：这是覆盖面最广的集成式离线测试，按脚本内的分组覆盖：

1. **工作流静态约定**：断言旧 `.github/workflows/zwrt-autobuild.yml` 不存在，
   读取 `.gitea/workflows/zwrt-autobuild.yml`；`runs-on` 词法结果必须为三个
   `ubuntu-24.04`，作业顺序为 `prepare`、`build`、`publish`；只使用 `GITEA_TOKEN`
   而不使用 GitHub 令牌；`actions/checkout@v7` 出现三次、`actions/download-artifact@v8`
   出现两次；下载/代理/语言镜像变量（`DOWNLOAD_MIRROR`、`RAW_GITHUB_PROXY`、`GOPROXY`、
   `NPM_CONFIG_REGISTRY`、`PIP_INDEX_URL` 等）和 `FORCE_UNSAFE_CONFIGURE="1"` 存在；
   三个作业都配置 GitHub 加速与 Cargo 镜像；
   无 `build-sdk`、`actions/cache` 或旧 SDK 产物/缓存键；`build` 内无下载 artifact、
   无额外工具链编译、清理先于检出、固定全量配置并调用构建/收集；`workflow_dispatch`
   输入只剩 `ref` 与 `release_tag`，旧开关与机型输入已删除。
2. **上游检出**（`checkout-zwrt.sh`）：以临时本地 Git 仓库的 `next` 分支提交为上游，
   按提交哈希检出并校验工作树内容；重复检出清理旧工作树中的 `stale-file`；用 PATH 中
   的假 `git` 包装器让第一次 `fetch` 失败（退出 128）后转交真实 `git`，配合
   `ZWRT_GIT_RETRY_DELAY=0` 验证自动重试一次、重试告警内容及最终 HEAD。
3. **下载工具与构建/预下载脚本**：
   - 假 `curl` 只记录参数：`download-tool.sh` 对 GitHub Release URL 加代理前缀、
     `raw.githubusercontent.com` 使用 `GITHUB_DOWNLOAD_PROXY`（优先于 `RAW_GITHUB_PROXY`）、
     非 GitHub 源保持直连，并检查 `--fail` 参数。
   - 假 `make` 记录参数并按 `FAKE_MAKE_EXIT` 返回：`build.sh` 成功时向 `GITHUB_OUTPUT`
     写入 `rc=0`，三个构建工具归档（SDK、ImageBuilder、工具链）分别缺失时非零退出并写
     `rc=1`；`make world` 返回 2 但关键产物齐全时脚本以 0 退出、写 `rc=2` 并给出
     “部分可选软件包编译失败”告警。`build.sh` 与 `download-sources.sh` 都须把
     `DOWNLOAD_TOOL_CUSTOM` 作为 make 命令行变量 `CONFIG_DOWNLOAD_TOOL_CUSTOM=...` 传入。
4. **软件源与 Git 加速配置**：用临时 `ZWRT_APT_ROOT` 放 deb822 与传统格式的 Ubuntu 源
   （含 `archive`/`security` 主机），运行 `configure-apt-mirror.sh` 后两种格式均切到
   `mirrors.ustc.edu.cn/ubuntu`、更新计数为 2、无官方主机残留；再次运行不重写且传统源文件
   SHA-256 不变。用临时 `HOME` 运行 `configure-github-proxy.sh`：只允许
   `gh-proxy.com`，重跑保持单条 `insteadOf`，非法 `gh-proxy.org` 被拒绝且不写入配置；
   运行 `configure-cargo-mirror.sh` 后 `.cargo/config.toml` 使用 `replace-with = "ustc"`
   与中科大 sparse 索引。
5. **Gitea Release 新建/覆盖/失败回滚**（均对本地回环 HTTP 桩）：
   - 新建：上传带加号和空格的测试附件（`packages+build.tar.gz`、`build log.txt`；
     `README.md` 仅作为 Release 正文来源，不上传），
     审计日志必须呈“查询 tag 404 → 创建草稿 → 全部附件 multipart 上传成功 → 最后 PATCH
     取消草稿”的顺序，输出含发布日期 URL，标准输出/错误及审计日志均不泄露令牌，临时目录已清理。
   - 同名覆盖：桩初始状态含 Release ID 7、标签 `CI_EXISTING`；审计顺序为
     `GET release-by-tag → DELETE release → DELETE tag → POST create-release`，新草稿 ID
     不同于 7，上传完成后发布，并提示将替换旧产物。
   - 上传失败回滚：通过 `MOCK_FAIL_ASSET=zz-fail.bin` 注入失败；脚本非零退出且错误信息
     指出失败附件，审计中不出现发布用的 `PATCH`，最终 `DELETE` 半成品 Release。
6. **分支清理**（`prune-branches.sh`）：桩初始有 `main`、`feature/other` 与 57 个
   `ci-artifact/20260101-*` 分支；保留最近 4 个时，应分页 GET 两次（每页 50）、删除最旧的
   53 个（`000000`–`000052`），保留最新 4 个及非 `ci-artifact/` 分支，输出计数且不泄露令牌；
   再次运行时分支数不超过保留数，输出 `无需清理`。

**夹具/模拟**：临时目录中的本地 Git 上游仓库、假 `curl`/`make` 可执行文件、临时 apt 根目录/
`HOME`；`tests/gitea_mock.py` 在本机回环随机端口启动，每个场景使用独立初始状态、端口文件与
JSONL 审计日志。不启动 Gitea Actions，不访问真实 Gitea 或外网。

#### `tests/test-workflow-summary.sh`

**覆盖**：从真实 `.gitea/workflows/zwrt-autobuild.yml` 提取所有 `- name: 写入任务摘要`
步骤的 `run: |` 脚本，要求其所属作业集合恰好为 `build` 与 `publish`；在替换所有
`${{ ... }}` 表达式后写入临时脚本，并断言没有残留表达式；对 `publish` 摘要另把 tag/branch
替换为固定测试值 `CI_20260102_030405` / `ci-artifact/20260102-030405`。对两份脚本执行
`bash -n` 语法检查；只实际执行 `publish` 摘要，在合成 `staging/` 与 `release-assets/` 上
设置 `GITHUB_STEP_SUMMARY` 和固定 `ZWRT_SHA` 后运行，检查生成的 Markdown 包含标题、标签、
分支、提交、两个构建目标、4 个 Release 附件（不含 `README.md`）、2 项校验和、签名状态，
以及分支计数 `images 2 个文件`、`packages 4 个文件`。

**夹具/模拟**：读取真实工作流文件并在合成目录上运行提取出的发布摘要脚本。夹具包含两个
target 各 1 个 `.bin` 文件（`dev-a.bin`、`dev-b.bin`），另有 3 个 `tar.zst` 工具归档；`packages` 下有 2 个
`build-meta.env`、2 个 `.apk`（共 4 个文件），Release 侧另放 `README.md`、`sha256sums.txt`、
`.sig` 与两个假固件文件。这里的校验和与签名文件只是占位文本，摘要只检查行数/文件存在性，
不执行实际验签或 SHA-256 校验；`build` 摘要脚本仅做语法检查，不在此测试中执行。

### 多目标产物与发布签名

#### `tests/test-multi-target-artifacts.sh`

**覆盖**：

- `collect-images.sh`：在合成的 `bin/targets/zte/zx279133` 下放置 `.bin`、`profiles.json`、
  SDK/ImageBuilder/工具链 `.tar.zst` 及无关的 `not-an-artifact.txt`；断言输出目录收集到
  五类预期文件（均非空），且不收集无关文本文件。
- `compose-release.sh`：构造两个 target 的合成产物树（`zte/zx279133` 标记 `primary`，
  `zx279131/generic` 标记 `secondary`；内核版本均为 `7.3.9`，vermagic 分别为
  `aaa111`、`bbb222`）。主目标的 `profiles.json` 与 `*.buildinfo` 保持无前缀，次目标对应
  元数据带 `<target-id>-` 前缀；各目标 SDK/ImageBuilder/工具链归档按目标 ID 命名展平；
  校验和清单覆盖展平文件及归档、使用 `./` 相对路径而不含 `../`，`sha256sum -c` 通过；
  展平后不留下子目录；原始包目录中的 `Packages.manifest` 不进入 Release；两个目标内容相同的
  `public-key.pem` 被去重而非报冲突；并核对主/次目标归档内容归属。
- `publish-branch.sh`：以本地临时裸仓作为 `ZWRT_PUSH_URL`，推送 `ci-artifact/test` 分支；
  验证 `targets/<board>/<subtarget>/` 下的 `profiles.json`、`packages/`、按各目标
  `kver-krel-vermagic` 命名的 `kmods/` 与 `public-key.pem`，以及根部的 `BUILD-INFO.md`、
  `sha256sums.txt`；固件包压缩包 `zwrt-packages-*.tar.gz` 与构建工具 `.tar.zst` 归档不得进入
  产物分支；kmod 内容与 `BUILD-INFO.md` 分别归属对应 target。

**夹具/模拟**：全部为临时目录中以 `printf`/`gzip -n` 生成的合成文本文件（`.apk`、`.bin`、
`.tar.zst` 只是按扩展名命名的占位文件，`.tar.gz` 也并非真正 tar 包）；分支推送目标是
`git init --bare` 创建的本地裸仓，不访问网络。

#### `tests/test-release-signing.sh`

**覆盖**：

- 准备：优先使用 `USIGN` 指定的可执行文件，否则使用 `tools/usign/usign`；两者都不可执行时调用
  `scripts/build-usign-host.sh` 在临时目录编译 `usign`。用临时 `usign` 生成两对测试密钥
  （正常与错误），权限设为 600；构造合成 Release 目录（假固件 `.bin`、`profiles.json`、
  `config.buildinfo`、SDK/ImageBuilder/工具链 `.tar.zst`、`public-key.pem`），经
  `compose-release.sh` 生成清单并确认 `profiles.json`、`config.buildinfo` 被纳入校验和。
- 签名：用错误私钥签名必须失败且不产生 `sha256sums.txt.sig`；未设置 `FIRMWARE_SIGN_KEY`
  同样失败且不产生签名；正确临时私钥签名成功并通过 `verify-release.sh`，同时检查输出包含
  `已签名发布清单`（此处有意不使用 `grep -q`，避免 `pipefail` 下提前退出让脚本收到 SIGPIPE）。
- 验签失败路径：错误公钥；在固件镜像尾部追加字节、在校验清单追加换行、在
  `profiles.json` 追加换行三种篡改；夹带未签名附件 `extra.bin`；删除
  `sha256sums.txt.sig`。上述情形均须被 `verify-release.sh` 拒绝（非零退出）。

**夹具/模拟**：临时测试密钥（不读取或接触生产固件私钥）、合成发布目录与真实
`sign-release.sh`/`verify-release.sh`/`compose-release.sh`；不访问网络（除非缺少 `usign`
时按上文拉取并编译临时 usign）。

### Gitea 模拟桩 `tests/gitea_mock.py`

`tests/gitea_mock.py` 是 `test-gitea-ci.sh` 使用的内嵌 Gitea REST API 最小模拟实现：

- **启动参数**：`<端口文件> <审计日志> [初始状态 JSON]`。服务绑定 `127.0.0.1` 的随机端口，
  把端口写入端口文件；审计日志以 JSONL 追加记录每项操作；初始状态 JSON 可提供 `releases`
  （含 `id`、`tag_name`、`draft`、`assets` 等）、`tags`、`branches`，默认分支为 `["main"]`。
- **环境变量**：`MOCK_TOKEN`（默认 `test-token`）是唯一接受的令牌，请求须带
  `Authorization: token <令牌>`，否则返回 401；`MOCK_FAIL_ASSET` 指定一个上传时返回 500 的附件名。
- **固定仓库路径**：`/api/v1/repos/testowner/testrepo`，只实现发布/清理脚本用到的子集：
  - `GET .../releases/tags/<tag>`：按标签查找，返回 Release JSON（含固定格式的 `html_url`）或 404。
  - `GET .../branches?page=&limit=`：分页返回分支名，`limit` 最大 50。
  - `DELETE .../releases/<id>`、`.../tags/<tag>`、`.../branches/<name>`：删除对象并记录是否存在，
    存在返回 204、否则 404。
  - `POST .../releases`：按请求 JSON 创建草稿/发布对象并分配递增 ID；`POST .../releases/<id>/assets?name=...`：
    校验附件名非空、不等于失败注入名，且请求体前 4096 字节含 `filename=`（模拟 multipart），
    成功则返回 201 并记录附件。
  - `PATCH .../releases/<id>`：合并 JSON 字段；当 `draft` 为 false 时把标签加入集合，返回更新后的 Release。

它是单进程内存态、固定仓库名和最小字段集的测试桩，不是完整 Gitea 实现；不支持真实鉴权、
数据库持久化、完整附件校验或其他 API。

---

## 四、常见验证项

- **配置**：全量开关（用户态包、非共享包、内核模块、SDK、ImageBuilder、独立工具链）、
  互斥软件包、IPTV 套件的 `=m`/按机型隔离、暂时停建机型的显式关闭与手动点名报错。
- **版本显示**：`CONFIG_VERSION_FILENAMES=y` 与 `CONFIG_VERSION_CODE_FILENAMES` 关闭；版本显示模板补丁
  可正反向应用，系统主显示与文件名只留一段短哈希，内部修订字段与 fwupdate 解析依赖保持不变。
- **工作流**：作业/runner/工具版本约定、无独立 SDK 作业和跨次缓存、提交与日期来源、
  宿主 LLVM 登记、gitea 工作流摘要步骤的语法与发布摘要内容。
- **退出语义**：`build.sh` 的 `rc=0/1/2` 及关键产物校验；`publish-release.sh` 的草稿后发布、
  同名替换顺序和附件失败后的草稿清理；`prune-branches.sh` 的分页与保留数量。
- **产物布局**：`collect-images.sh` 的产物过滤；`compose-release.sh` 的主/次目标元数据命名、
  同名相同内容去重、原始 `Packages.manifest` 排除与校验和覆盖；`publish-branch.sh` 的
  `targets/<board>/<subtarget>/` 与 `kmods/<kver>-<krel>-<vermagic>/` 布局及工具归档排除。
- **幂等与安全**：检出覆盖旧目录、宿主 LLVM 重复登记、apt 源与 Git 加速配置重跑、
  单条化；临时密钥不进生产流程，输出和审计日志不泄露令牌。

---

## 五、限制

- 不执行真实 `make world`、feeds 下载、OpenWrt 工具链/内核/软件包/镜像编译，也不启动
  Gitea Actions runner；`test-gitea-ci.sh` 对工作流只做静态文本断言，Gitea 交互验证仅基于
  本地模拟桩，不代表真实 Gitea 服务端行为。
- 固件、apk、SDK、ImageBuilder、工具链、校验和与签名文件大多是按文件名构造的占位文本，
  不检查真实二进制格式、压缩包结构、镜像可启动/刷写、设备端 `fwupdate` 验签、真实签名密钥
  或 apk 索引签名。
- `test-workflow-summary.sh` 仅执行 `publish` 摘要脚本，`build` 摘要仅通过 `bash -n`；
  摘要测试的校验和与签名内容是占位文本，不实际验证签名或哈希。
- 测试中的日期、提交短哈希、内核版本、`vermagic`、文件名和机型清单都是固定夹具或上游当前
  配置快照，不代表某次真实构建结果；配置或命名规则变更后需同步更新测试和本文。
- 测试为手动运行的本地回归，当前 CI 工作流未自动执行它们；合入前应按改动范围运行相关脚本，
  涉及公共脚本或工作流时建议全部运行。

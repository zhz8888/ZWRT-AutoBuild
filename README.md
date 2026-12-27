# ZWRT AutoBuild

[![CI status](http://100.113.42.54:3088/zhz8888/ZWRT-AutoBuild/actions/workflows/zwrt-autobuild.yml/badge.svg?branch=main)](http://100.113.42.54:3088/zhz8888/ZWRT-AutoBuild/actions)
[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](LICENSE)

为 ZTE ZX279133 与 ZX279131 平台上的 [fxfall/ZWRT](https://github.com/fxfall/ZWRT) 固件提供自动化构建与发布流水线。

> [!WARNING]
> 本仓库尚未在真机上验证构建产物的可刷写性。刷写前请自行确认机型与分区方案。

## 项目简介

ZWRT AutoBuild 只包含流水线编排与构建脚本，不包含 ZWRT 源码本身；源码在构建时从上游检出。

本项目的固件和软件包构建已迁移至本地搭建的 Gitea Actions，以加快构建速度并减少公共资源占用。

Gitea Actions 工作流每周自动运行一次，也可手动触发。每次触发都在本地搭建的 Gitea Actions 上、于清空上次残留的工作目录中从零开始全量构建，不复用源码树、工具链、SDK、源码包或其他跨次缓存。它沿用上游 `next`（ZWRT v4.0）的构建体系，按 target 矩阵分别构建 `zte/zx279133` 与 `zx279131/generic` 两个 target 的全部机型镜像，同时编出全量用户态软件包与内核模块，并产出 SDK、ImageBuilder 与独立交叉工具链归档。

- **双目标独立构建。** 矩阵中的独立作业分别构建并打包 `zte/zx279133` 与 `zx279131/generic`，两者互斥的 Kconfig 配置不能合并进同一份 `.config`。
- **输入可追溯。** 构建前先将上游 `ref` 解析为完整 40 位提交哈希，供全部作业共用；外部仓库固定到工作流中的提交，上游提交记录在 Release 说明与 `BUILD-INFO.md` 中。
- **全量编译，镜像按机型定制。** 每次构建都全量编译所有可选用户态软件包与内核模块，并编出 SDK、ImageBuilder 与独立工具链；镜像仍只安装各机型需要的组件：固定追加的通用 LuCI 应用、仅光口机型安装的 IPTV 套件、仅 USB 机型的 CIFS/Samba 扩展与默认 Aurora 主题。
- **T60G 暂时停建。** 上游 `7de14a2c` 的 `ruijie_t60g` 虽已声明构建 `sysupgrade.bin`，但 NAND 仍是原厂分区：可写的只有 28 MiB `kernel0` 固件槽位与用于 `/etc` overlay 的 4 MiB `persist`，其余 OEM 分区只读，完整 rootfs 放不进 `kernel0`（扣除坏块预留后上限 27.5 MiB）；本仓库已在 `scripts/gen-config.py` 的 `DISABLED_DEVICES` 中暂时排除该机型，待上游放开其他可写分区后再恢复。
- **软件源与更新签名。** apk 索引使用固定的 EC P-256 密钥签名，固件镜像、软件包压缩包与更新元数据由 Ed25519 发布清单保护。构建出的镜像中随附的新版 `fwupdate` 会强制验签；升级前提见[签名与验签](docs/SIGNING.md)。

| 项目 | 当前配置 |
| :--- | :--- |
| 上游基线 | [`fxfall/ZWRT`](https://github.com/fxfall/ZWRT) `next`（ZWRT v4.0） |
| 构建目标 | `zte/zx279133`（32 款）；`zx279131/generic`（当前可构建 3 款；`ruijie_t60g` 暂时停建） |
| 运行环境 | 本地搭建的 Gitea Actions；脚本也可在 Linux 或 WSL 中手动运行 |
| 触发方式 | 每周定时（UTC 周一 18:00，即北京时间周二 02:00）或手动 `workflow_dispatch` |
| 发布渠道 | Gitea Releases 与 `ci-artifact/<北京时间>` 分支 |

## 仓库结构

| 路径 | 作用 |
| :--- | :--- |
| [`.gitea/workflows/zwrt-autobuild.yml`](.gitea/workflows/zwrt-autobuild.yml) | Gitea Actions 触发、作业与流程编排；具体构建逻辑交由脚本执行 |
| [`scripts/`](scripts/) | 构建、配置、打包、签名与发布脚本；上游补丁位于 `scripts/patches/` |
| [`keys/`](keys/) | 仅保存固件验签公钥；私钥不入库 |
| [`tests/`](tests/) | 离线回归测试：Gitea 发布与清理、发布签名、多目标产物、IPTV 隔离、全量包冲突、工作流摘要、宿主 LLVM 登记与停建机型 |
| [`docs/`](docs/README.md) | 详细指南与参考资料；从文档导航开始 |
| [`LICENSE`](LICENSE) | 本仓库脚本的 MIT + No Capture License（MITNC-1.1） |
| [`README.md`](README.md) | 项目主说明文档 |

## 快速开始

### 使用已发布产物

从 [Gitea Releases](http://100.113.42.54:3088/zhz8888/ZWRT-AutoBuild/releases) 下载同一版本的全部附件到同一个目录。在 Linux 或 WSL 中检出本仓库后，于仓库根目录执行：

```bash
bash scripts/verify-release.sh /path/to/release-assets
```

仅在验签成功后，才考虑人工安装或刷写。Release 提供固件、压缩后的软件包/内核模块仓库，以及 SDK、ImageBuilder 与独立交叉工具链归档；原始 `.apk` 目录发布在 `ci-artifact` 分支。发布格式见[发布产物与版本](docs/RELEASES.md)，签名机制、验签边界与升级前提见[签名与验签](docs/SIGNING.md)，官方源能装什么见[官方源可用范围](docs/OFFICIAL-FEED-COMPAT.md)。

### 本地构建

这些脚本可以脱离 Gitea Actions，在 Linux 或 WSL 中单独运行。前置条件、完整命令、验收标准、增量构建与故障排查见[本地构建指南](docs/LOCAL-BUILD.md)。完整构建可能耗时数小时。

## 文档

详细指南与参考资料位于 [`docs/`](docs/README.md)，同样使用简体中文编写。

| 文档 | 内容 |
| :--- | :--- |
| [CI 流水线](docs/CI-PIPELINE.md) | 无缓存全量构建流程、触发方式与参数、提交固化、作业结构、构建结果与输出码、脚本分工 |
| [软件包选择与镜像定制](docs/PACKAGE-SELECTION.md) | 编译范围、全机型通用包、仅光口机型的 IPTV 套件、仅 USB 机型的扩展、额外软件包、固定 rootfs 槽位限制、默认主题、孤立子选项清理 |
| [上游修正补丁](docs/UPSTREAM-PATCHES.md) | 对上游源码应用的补丁、幂等处理，以及随 `next` 演进移除的旧补丁 |
| [支持机型](docs/DEVICES.md) | 32 款机型的统一构建清单：机型名称、Profile、芯片 / 内存 / 闪存、接口规格、定义位置与固件刷机说明；实际信息以上游项目 README 为准 |
| [发布产物与版本](docs/RELEASES.md) | Release 附件格式、`ci-artifact` 分支布局、发布命名、固件版本串、32 字节固件头限制 |
| [签名与验签](docs/SIGNING.md) | apk 索引签名、Ed25519 发布清单、设备端验签、宿主机验签、密钥轮换与信任边界 |
| [本地构建指南](docs/LOCAL-BUILD.md) | 宿主依赖、最短命令路径、完整本地构建、验收标准、常见故障、增量构建 |
| [构建与发布脚本参考](docs/SCRIPTS.md) | 各脚本的用途、参数、环境变量、关键流程、产物与失败语义 |
| [离线回归测试](docs/TESTING.md) | 测试运行方式、各测试覆盖范围、夹具模拟与限制 |
| [官方源可用范围](docs/OFFICIAL-FEED-COMPAT.md) | 官方源可直接安装的包、kmod 依赖、不可用组件与风险 |

## 贡献

欢迎提交 issue 与 pull request。每次改动保持聚焦，运行 [`tests/`](tests/) 下与改动相关的回归测试（例如 `bash tests/test-release-signing.sh`），并同步更新对应文档。源码内只保留简短、与代码一致的基础注释，详细行为与参数写在 [`docs/`](docs/README.md) 的专题文档中。不要在 issue、pull request 或提交中包含私钥、凭据或敏感日志。

## 安全

`APK_SIGN_KEY`（EC P-256）用于签名 apk 软件包源，`FIRMWARE_SIGN_KEY`（Ed25519）用于签名固件发布清单，两者相互独立。私钥只应存放在受保护的 CI secret 或本地被忽略的存储中；切勿提交私钥，也不要将其暴露在 issue、pull request、日志或构建产物中。仓库只跟踪固件验签公钥。密钥处理方式以及发布签名能够防护的范围见[签名与验签](docs/SIGNING.md)。

## 许可证

本仓库自身的流水线编排与构建脚本采用 [MIT + No Capture License（MITNC-1.1）](LICENSE) 发布，Copyright (c) 2026 zhz8888。该许可证属于源码可用许可证，并非 OSI 认可的开源许可证；MITNC 的 NC 指 No Capture，并非 NonCommercial（非商业使用），商业使用、修改与再分发对非排除方仍然开放，具体条款以 [LICENSE](LICENSE) 为准。

构建产物来自 [fxfall/ZWRT](https://github.com/fxfall/ZWRT)，其内容遵循该项目及其上游（OpenWrt、ImmortalWrt 及各软件包）各自的许可证，不在本仓库 MITNC-1.1 许可的覆盖范围内。

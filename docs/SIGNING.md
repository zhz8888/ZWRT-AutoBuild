# 签名与验签

本项目使用两套相互独立的密钥体系：

- **软件包索引签名**：EC P-256，保护 apk 软件包仓库索引，由 `APK_SIGN_KEY` 管理。
- **固件发布签名**：Ed25519，保护固件镜像、软件包压缩包、SDK/ImageBuilder/工具链归档、更新元数据与发布校验清单，
  由 `FIRMWARE_SIGN_KEY` 管理。

apk 索引签名只保护软件包安装；固件镜像、软件包压缩包、SDK/ImageBuilder/工具链归档与更新元数据由独立的固件发布
密钥保护，两把密钥不得混用。私钥均不得提交到仓库。

---

## 一、软件包签名

apk 软件包索引默认使用 `CONFIG_SIGNED_PACKAGES=y` 签名。CI 不再使用每次构建
临时生成的密钥，而是从仓库 secret `APK_SIGN_KEY` 读取固定的 EC P-256 私钥，
写入构建树根目录的 `private-key.pem`，并派生 `public-key.pem`：

- 同一次构建的镜像会把公钥装进 `/etc/apk/keys/`，因此镜像可以直接信任本次构建的仓库；
- `pack-packages.sh` 重新生成 target 与 kmods 的 `packages.adb` 时用同一把私钥签名；
- Release 与 `ci-artifact` 分支都会附带 `public-key.pem`，旧镜像可把它复制到
  `/etc/apk/keys/` 后信任新仓库；
- 未配置 `APK_SIGN_KEY` 时工作流会在写入密钥步骤直接失败，避免静默产出未签名索引。

**密钥轮换**：生成新密钥对后更新 `APK_SIGN_KEY` secret。旧镜像只信任旧公钥，
需要手动把新的 `public-key.pem` 放入 `/etc/apk/keys/`；新构建的镜像会自动包含新公钥。

---

## 二、固件发布签名与在线升级验签

### 仓库公钥与发布清单

- 仓库只保存公钥 [`keys/firmware-signing.pub`](../keys/firmware-signing.pub)（指纹
  `b2718e3acff1112f`）。对应私钥不入库，CI 从 Gitea 仓库 Secret
  **`FIRMWARE_SIGN_KEY`** 读取；本地开发时可放在被 `.gitignore` 忽略的
  `.keys/firmware-signing.key`。
- [`scripts/compose-release.sh`](../scripts/compose-release.sh) 生成 `sha256sums.txt`，
  覆盖全部固件、软件包压缩包、SDK/ImageBuilder/工具链归档（`*.tar.zst`）、`public-key.pem`、
  各目标的 `profiles*.json`、`*.manifest` 与 `*.buildinfo`。[`scripts/sign-release.sh`](../scripts/sign-release.sh) 用私钥生成
  `sha256sums.txt.sig`；密钥缺失、与仓库公钥不配对或签名自检失败时 `publish` job
  直接失败，不会发布未签名清单。
- 构建阶段由 [`scripts/install-firmware-signing-key.sh`](../scripts/install-firmware-signing-key.sh)
  把公钥铺进源码树，`fwupdate` 把它安装到设备只读 rootfs 的
  `/etc/fwupdate/firmware-signing.pub`，并依赖 `usign` 做 Ed25519 验签。公钥不是
  conffile，随新固件升级而更新。

### 设备端 fwupdate

设备端 `fwupdate` 默认检查 `zhz8888/ZWRT-AutoBuild`；从旧固件升级时若保留了
上游默认的 `cnjn/immortalwrt` conffile，首次启动会迁移到本仓库且不改动自定义配置。

每次 `check` 先下载 `sha256sums.txt.sig`、`sha256sums.txt`，按本机
`DISTRIB_TARGET` 选择已签名的目标元数据：主目标 `zte/zx279133` 用 `profiles.json`，
其余目标用 `profiles-<board>-<subtarget>.json`（如 `profiles-zx279131-generic.json`）。
先以内置公钥验签，再核对清单里该目标元数据的 SHA-256，按
`/tmp/sysinfo/board_name` 只选择本机的 `squashfs` sysupgrade 镜像。

`download` 与 `sysupgrade` 前的 `verify` 都会重新验证缓存签名、目标元数据、
机型与落盘镜像 SHA-256；缺签名、错签名、错目标、错机型、缺公钥/工具、
镜像或元数据被改均拒绝更新，不回退到未签名路径。

---

## 三、宿主机验签

宿主机下载发布附件到同一目录（如 `/path/to/release-assets`）后，在仓库根目录验证：

```bash
# /path/to/release-assets 为下载后的发布目录。首次运行时若未安装 usign，会按锁定提交编译到临时目录。
bash scripts/verify-release.sh /path/to/release-assets
# 输出签名有效后，再人工安装或刷写；不要在验签失败时加 --forced 之类的绕过。
```

`verify-release.sh` 先验 `sha256sums.txt.sig` 的签名，再核对清单与发布目录顶层的普通附件
集合一致（`README.md`、清单与签名自身除外），最后执行 `sha256sum -c`；顶层夹带的未签名文件
会被拒绝。覆盖检查不递归子目录，也不检查符号链接，下载后不要在发布目录内解压其他文件。
Gitea Release API 提供的 SHA-256 只作额外参考，不是本项目的信任根。签名与验签脚本自身可用
`bash tests/test-release-signing.sh` 回归（仅生成临时测试密钥，不读取生产私钥）。

---

## 四、安全边界与密钥管理

- 该机制保护“下载到设备/本机的发布附件没有被替换或篡改”，属于签名更新层；
  不改变原厂引导校验链，不防止通过 TTL/TFTP、U-Boot 或编程器绕过系统直接
  刷入其他固件，也不提供设备唯一身份绑定或防降级计数器。
- 攻击者若能同时取得 `FIRMWARE_SIGN_KEY` 并用它重签恶意发布，验签自然失效。
  私钥应仅存放在受保护的 CI 环境/KMS 中，限制仓库写权限与发布环境审批。
  本版本每台设备只内置一把公钥：轮换时先确认旧私钥未泄露，用旧密钥签发
  “内置新公钥”的过渡固件；若旧私钥已泄露，则不能再用它建立新信任，需经可信
  渠道重新刷入受新密钥保护的固件。
- 旧固件内置的是没有验签逻辑的旧版 `fwupdate`；只有刷入包含本改动的固件后，
  在线检查与安装才受设备端签名强制保护。刷入前应先在宿主机用上面的脚本验签。
- 切勿把 `APK_SIGN_KEY`、`FIRMWARE_SIGN_KEY`、本地 `.keys/` 私钥或完整密钥日志
  粘贴到 issue、PR、构建日志或任何受版本控制的文件中；仓库只跟踪固件验签公钥。

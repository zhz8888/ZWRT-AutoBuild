# 上游修正补丁

`scripts/patches/` 下的补丁在检出 ZWRT 源码后、生成配置前应用，由
[`scripts/apply-patches.sh`](../scripts/apply-patches.sh) 幂等处理：已应用则跳过，
上游改动导致冲突则明确报错而非静默跳过。

完整应用顺序为 `prepare-tree.sh` → `aurora-default-theme.sh` → `apply-patches.sh` →
`install-firmware-signing-key.sh`，可脱离 CI 在本地运行，见
[本地构建指南](LOCAL-BUILD.md)。

---

## 当前保留的补丁

| 补丁 | 修正内容 |
| :--- | :--- |
| [`fix-luci-missing-buildpackage.patch`](../scripts/patches/fix-luci-missing-buildpackage.patch) | 13 个 luci 包缺 `BuildPackage` 调用，编译阶段直接失败（v4.0 新增的 zmesh/luci-app-fwupdate/luci-app-lxc/luci-theme-aerowrt/zte-audit/zte-fttr/zx279131-pon 等） |
| [`remove-luci-theme-design.patch`](../scripts/patches/remove-luci-theme-design.patch) | 从三处 `DEVICE_PACKAGES` 移除 design 主题，并删除把默认主题指向它的 uci-defaults |
| [`fix-fwupdate-verify-signed-releases.patch`](../scripts/patches/fix-fwupdate-verify-signed-releases.patch) | 本仓库的 fwupdate 签名验签改造（Ed25519 发布清单、目标 profiles、SHA-256 校验） |
| [`fix-version-display-duplicate-hash.patch`](../scripts/patches/fix-version-display-duplicate-hash.patch) | base-files 的 `DISTRIB_DESCRIPTION`、`/etc/banner` 与 os-release `OPENWRT_RELEASE` 去掉 `%C`，系统主显示只保留版本号中的一段短哈希 |

各补丁对应的镜像行为见：

- `fix-luci-missing-buildpackage.patch`：补齐 LuCI 包的 `BuildPackage` 声明；若被跳过，
  镜像打包会因缺少 luci 包失败。
- `remove-luci-theme-design.patch`：与 `aurora-default-theme.sh` 配合，使镜像只保留
  `luci-theme-bootstrap` 与默认的 `luci-theme-aurora`，详见
  [默认主题](PACKAGE-SELECTION.md#五默认主题)。
- `fix-version-display-duplicate-hash.patch`：只改 `package/base-files/files/etc/openwrt_release`、
  `etc/banner` 与 `usr/lib/os-release` 三个显示模板，把 `%D %V %C` / `%D %V, %C` 收敛为 `%D %V`。
  配合 `gen-config.py` 关闭 `CONFIG_VERSION_CODE_FILENAMES`，镜像文件名与系统主显示只剩下
  `CONFIG_VERSION_NUMBER` 中的一段短哈希；`DISTRIB_REVISION`、`/etc/openwrt_version`、`BUILD_ID`
  等内部字段以及 fwupdate 使用的 `DISTRIB_RELEASE`、`profiles.json` 的 `version_number` 不变。
- `fix-fwupdate-verify-signed-releases.patch`：让 `fwupdate` 依赖 `usign` 并按内置公钥
  验签；紧随其后的 `install-firmware-signing-key.sh` 把仓库固定的公钥铺进 `fwupdate`
  包，供镜像安装到只读 rootfs。密钥管理、设备端行为与信任边界见
  [签名与验签](SIGNING.md)。

---

## 随 next 演进而移除的内容

上游 next 已修复 master 时代的内核 7.3 kmod FILES/DEPENDS 缺陷和 distfeeds
target 源问题，对应的四个补丁已从本仓库删除。`fix-luci` 被跳过后，镜像打包
会因缺少 luci 包失败。官方源的适用范围与历史背景见
[官方源可用范围](OFFICIAL-FEED-COMPAT.md)。

更新上游引用后，若补丁无法干净应用，应检查上游是否已包含等价修复，再决定调整或
删除补丁；不要绕过 `apply-patches.sh` 的失败检查。

#!/usr/bin/env bash
# 释放 GitHub Actions 运行器上不需要的预装组件，为固件编译腾出磁盘空间。
#
# 实测 ubuntu-24.04 运行器的根分区为 145 GiB、可用约 111 GiB，
# 对本次编译（上游 next/v4.0 两个 target 共 31 款机型，默认只编所需 kmod）是够用的，因此只做删除，
# 不再用 loop 设备 + LVM 合并分区。合并方案曾短暂引入，
# 但它的前提（根分区仅剩 29 GiB）与实测不符，属于过度设计，已移除。
#
# 删除项都是单个就占数 GiB 的预装 SDK，与 OpenWrt 编译无关。
set -euo pipefail

echo "=== 释放前 ==="
df -hT /

# 关闭交换分区，避免编译期间因内存交换拖慢甚至卡死
sudo swapoff -a || true
sudo rm -f /mnt/swapfile /swapfile || true

# 删除与本次编译无关的大型预装 SDK
sudo rm -rf /usr/share/dotnet \
            /usr/local/lib/android \
            /opt/ghc \
            /opt/hostedtoolcache \
            /usr/local/share/boost \
            /usr/lib/jvm \
            /usr/local/graalvm \
            /usr/local/.ghcup \
            /etc/mysql /etc/php /opt/microsoft || true

# 清掉预装的 docker 镜像，它们占在 /var/lib/docker 里
sudo docker image prune --all --force >/dev/null 2>&1 || true

# apt 卸载一批体积大且用不到的包，比逐个 rm 目录更彻底
export DEBIAN_FRONTEND=noninteractive
sudo apt-get -y purge \
  azure-cli \
  "ghc*" \
  "zulu*" \
  "llvm*" \
  "firefox*" \
  "google-chrome*" \
  "dotnet*" \
  "aspnetcore*" \
  "powershell*" \
  "openjdk*" \
  "mysql*" \
  "php*" \
  "mongodb*" \
  moby-engine moby-buildx \
  snapd \
  >/dev/null 2>&1 || true

sudo apt-get -y autoremove --purge >/dev/null 2>&1 || true
sudo apt-get clean

echo "=== 释放后 ==="
df -hT /

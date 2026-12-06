#!/usr/bin/env bash
# 释放 GitHub Actions 运行器上不需要的预装组件，为固件编译腾出磁盘空间。
# OpenWrt 全量编译（尤其是 CONFIG_ALL）需要 60 GiB 以上，标准运行器默认不够用。
set -euxo pipefail

# 关闭交换分区，避免编译期间因内存交换拖慢甚至卡死
sudo swapoff -a || true
sudo rm -f /mnt/swapfile || true

# 删除与本次编译无关的大型预装 SDK
sudo rm -rf /usr/share/dotnet \
            /usr/local/lib/android \
            /opt/ghc \
            /opt/hostedtoolcache/CodeQL \
            /usr/local/share/boost \
            /usr/lib/jvm \
            /usr/local/graalvm \
            /usr/local/.ghcup || true

sudo apt-get clean
df -h /

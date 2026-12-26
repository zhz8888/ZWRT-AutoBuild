#!/usr/bin/env bash
# 安装 ZWRT（OpenWrt 构建系统）在 Debian/Ubuntu 上所需的宿主编译依赖。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 将 Ubuntu apt 源切到中科大镜像；已切换则保持不变。
bash "$SCRIPT_DIR/configure-apt-mirror.sh"

sudo apt-get update -qq
# 全量软件包模式会选中依赖 BPF 的包；setup-host-llvm.sh 使用宿主 clang/llvm
# 作为预编译 BPF 工具链，避免 SDK 作业从源码编译 llvm-bpf（约 60–90 分钟）。
sudo apt-get install -y --no-install-recommends \
  autoconf automake autopoint bc binutils bison bzip2 build-essential \
  clang cmake cpio curl device-tree-compiler diffstat file flex gawk \
  gettext gperf git help2man intltool libelf-dev libglib2.0-dev \
  libgmp3-dev libltdl-dev libmpc-dev libmpfr-dev libncurses-dev \
  libpython3-dev libreadline-dev libssl-dev libtool libyaml-dev libz-dev \
  llvm \
  lz4 ninja-build patch pkgconf python3 python3-docutils python3-ply \
  python3-pyelftools rsync scons squashfs-tools subversion swig texinfo \
  unzip upx-ucl wget xmlto xz-utils zlib1g-dev zstd

# 安装完成后清理 apt 包缓存与索引。
sudo apt-get clean
sudo rm -rf /var/lib/apt/lists/*

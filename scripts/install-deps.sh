#!/usr/bin/env bash
# 安装 ZWRT 在 Debian/Ubuntu 上所需的宿主编译依赖。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

bash "$SCRIPT_DIR/configure-apt-mirror.sh"

sudo apt-get update -qq
# clang/llvm 供 setup-host-llvm.sh 登记为预编译 BPF 工具链，避免从源码编译 llvm-bpf。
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

sudo apt-get clean
sudo rm -rf /var/lib/apt/lists/*

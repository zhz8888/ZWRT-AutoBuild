#!/usr/bin/env bash
# 安装 ZWRT（OpenWrt 构建系统）在 Debian/Ubuntu 上所需的宿主编译依赖。
#
# 末尾的 lvm2 与 xfsprogs 供 free-disk.sh 合并磁盘使用：把根分区与临时盘
# 合成一个卷组，才能得到 60 GiB 以上的连续编译空间。
set -euo pipefail

sudo apt-get update -qq
sudo apt-get install -y --no-install-recommends \
  autoconf automake autopoint bc binutils bison bzip2 build-essential \
  ccache cmake cpio curl device-tree-compiler diffstat file flex gawk \
  gettext gperf git help2man intltool libelf-dev libglib2.0-dev \
  libgmp3-dev libltdl-dev libmpc-dev libmpfr-dev libncurses-dev \
  libpython3-dev libreadline-dev libssl-dev libtool libyaml-dev libz-dev \
  lz4 ninja-build patch pkgconf python3 python3-docutils python3-ply \
  python3-pyelftools rsync scons squashfs-tools subversion swig texinfo \
  unzip upx-ucl wget xmlto xz-utils zlib1g-dev zstd \
  lvm2 xfsprogs

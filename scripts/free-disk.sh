#!/usr/bin/env bash
# 为全量编译腾出尽可能多的磁盘空间。
#
# 用法: free-disk.sh <构建目录>
#
# 背景：GitHub 托管的 ubuntu-latest 运行器是一台 84 GiB 系统盘 + 14 GiB 临时盘
# 的机器，但根分区只剩约 29 GiB 可用（预装软件占了大半），临时盘还挂着 swap。
# CONFIG_ALL=y 的全量编译加上 14 款机型镜像，29 GiB 远远不够。
#
# 本脚本做三件事：
#   1. 删掉与编译无关的预装 SDK（dotnet / android / ghc / CodeQL / 工具缓存）
#   2. 关掉 swap 并清空临时盘，把它交给编译用
#   3. 把根分区剩余空间与临时盘合成一块卷，挂到指定目录
#
# 第 3 步是关键：单纯删文件只能拿回十几 GiB，而把两块盘的可用空间合并，
# 才能得到 60 GiB 以上。做法与 ophub/amlogic-s9xxx-openwrt 相同 ——
# 用 loop 设备承载，不依赖第三方 action。
set -euo pipefail

BUILD_ROOT="${1:?用法: free-disk.sh <构建目录>}"

echo "=== 释放前 ==="
df -hT / /mnt 2>/dev/null || df -hT /

# --- 1. 删除无关预装组件 -------------------------------------------------
# 这些都是单个就占数 GiB 的 SDK，与 OpenWrt 编译无关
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

# --- 2. 关 swap 并清空临时盘 ---------------------------------------------
# 编译期间换页会严重拖慢速度，且 swapfile 本身占着临时盘
sudo swapoff -a || true
sudo rm -f /mnt/swapfile /swapfile || true

# --- 3. 合并根分区与临时盘 -----------------------------------------------
# 注意：只把根分区的空闲空间做成卷，等于「换个位置」，总量没变。
# 真正的增量来自那块约 14 GiB 的临时盘，必须把两块盘合并成一个卷组才能拿到。
# 合并需要 LVM，先确保它可用；装不上就明确告警并退出，不假装成功。
if ! command -v vgcreate >/dev/null 2>&1; then
  sudo apt-get -y install lvm2 >/dev/null 2>&1 || true
fi
if ! command -v vgcreate >/dev/null 2>&1; then
  echo "::error::未安装 LVM，无法合并根分区与临时盘，磁盘空间不足以完成全量编译"
  exit 1
fi
# 临时盘通常挂在 /mnt，约 14 GiB，原先只放 swapfile
TMP_DEV=""
if mountpoint -q /mnt 2>/dev/null; then
  TMP_DEV="$(findmnt -no SOURCE /mnt 2>/dev/null || true)"
fi

# 根分区上要留出的余量：apt 安装、日志、docker 等仍写在根上
ROOT_RESERVE_MB=4096
root_avail_mb=$(df --block-size=1M --output=avail / | tail -1)
root_size_mb=$(( root_avail_mb - ROOT_RESERVE_MB ))

if [ "$root_size_mb" -lt 10240 ]; then
  echo "::warning::根分区仅剩 ${root_avail_mb} MiB，放弃合并磁盘，直接使用现有空间"
  df -hT /
  exit 0
fi

echo "根分区可用于合并: ${root_size_mb} MiB"
# 镜像文件放在根分区，不能放在挂载点内部（否则递归）
sudo mkdir -p /buildimg

# 根分区上的镜像文件
IMG_ROOT=/buildimg/root.img
sudo rm -f "$IMG_ROOT"
# 用 fallocate 真正预分配，确保空间确实从根分区划走；
# 退化为 truncate 时是稀疏文件，写满前不占空间，可能导致运行中突然写满。
if ! sudo fallocate -l "${root_size_mb}M" "$IMG_ROOT" 2>/dev/null; then
  echo "::warning::fallocate 不可用，改用稀疏文件；实际写入时才分配空间"
  sudo truncate -s "${root_size_mb}M" "$IMG_ROOT"
fi

LOOP_ROOT="$(sudo losetup --find --show "$IMG_ROOT")"
echo "根分区镜像设备: $LOOP_ROOT"

# 有临时盘就一并合并，得到一块更大的卷
LOOP_TMP=""
if [ -n "$TMP_DEV" ] && [ -b "$TMP_DEV" ]; then
  tmp_avail_mb=$(df --block-size=1M --output=avail /mnt | tail -1)
  tmp_size_mb=$(( tmp_avail_mb - 512 ))
  if [ "$tmp_size_mb" -gt 2048 ]; then
    IMG_TMP=/buildimg/tmp.img
    sudo rm -f "$IMG_TMP"
    sudo fallocate -l "${tmp_size_mb}M" "$IMG_TMP" 2>/dev/null \
      || sudo truncate -s "${tmp_size_mb}M" "$IMG_TMP"
    LOOP_TMP="$(sudo losetup --find --show "$IMG_TMP")"
    echo "临时盘镜像设备: $LOOP_TMP（${tmp_size_mb} MiB）"
  fi
fi

# 合并成一个 LVM 卷组
sudo mkdir -p "$BUILD_ROOT"

if [ -z "$LOOP_TMP" ]; then
  echo "::error::未找到可用的临时盘，单靠根分区无法满足全量编译的空间需求"
  exit 1
fi

# 已有同名卷组时先清掉，避免重复运行时冲突
sudo vgremove -f zwrtvg >/dev/null 2>&1 || true
sudo pvcreate -ff -y "$LOOP_ROOT" "$LOOP_TMP" >/dev/null
sudo vgcreate -f zwrtvg "$LOOP_ROOT" "$LOOP_TMP" >/dev/null
sudo lvcreate -y -l 100%FREE -n zwrtlv zwrtvg >/dev/null
MERGED_DEV=/dev/zwrtvg/zwrtlv
echo "已用 LVM 合并两块盘: $MERGED_DEV"

sudo mkfs.ext4 -F -m 0 -q "$MERGED_DEV"
sudo mount -o noatime "$MERGED_DEV" "$BUILD_ROOT"

# 运行器以 runner 用户执行后续步骤，需要可写
if id -u runner >/dev/null 2>&1; then
  sudo chown -R runner:runner "$BUILD_ROOT"
else
  sudo chown -R "$(id -u):$(id -g)" "$BUILD_ROOT"
fi

echo "=== 释放后 ==="
df -hT / /mnt "$BUILD_ROOT" 2>/dev/null || df -hT /
echo "构建目录: $BUILD_ROOT"

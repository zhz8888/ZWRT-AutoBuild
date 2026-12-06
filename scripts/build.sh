#!/usr/bin/env bash
# 一次编译产出全部机型镜像与全量软件包仓库（make world）。
#
# 用法: build.sh <ZWRT 源码目录> <日志文件>
#
# 镜像与软件包必须来自同一次编译：kmod 包依赖 kernel (=<版本>~<vermagic>)，
# 而 vermagic 是内核配置的 md5。分开构建会得到不同的 vermagic，
# 导致软件包无法安装到镜像上。
#
# 退出码写入 GITHUB_OUTPUT 的 rc，便于后续步骤判断是否完整成功。
set -uo pipefail

ROOT="$(cd "${1:?用法: build.sh <ZWRT 源码目录> <日志文件>}" && pwd)"
LOG="${2:?用法: build.sh <ZWRT 源码目录> <日志文件>}"
cd "$ROOT"

set +e
make -j"$(( $(nproc) + 1 ))" IGNORE_ERRORS="n m" world 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}
set -e

echo "rc=$rc" >> "$GITHUB_OUTPUT"
echo "make world 结束，退出码 $rc"

if [ "$rc" -ne 0 ]; then
  echo "::warning::make world 退出码为 $rc，已编译成功的产物仍会发布"
fi

#!/usr/bin/env bash
# 把宿主机上的 clang/LLVM 登记为 ZWRT 的预编译 BPF 工具链。
#
# 全量软件包模式（CONFIG_ALL）会选中 bridger、qosify、unetd(VXLAN) 等依赖 BPF
# 的包，它们 select NEED_BPF_TOOLCHAIN。上游默认 BPF_TOOLCHAIN_BUILD_LLVM 会在
# tools/compile 阶段从源码编译一整份 LLVM（实测 60–86 分钟），在每次从零
# 全量构建中会白白拉长耗时。这里在源码树中建立 llvm-bpf/.llvm-version 与
# bin 链接，让 Kconfig 自动走 BPF_TOOLCHAIN_PREBUILT / USE_LLVM_PREBUILT，
# 直接使用 install-deps.sh 安装的宿主 LLVM；不改变任何软件包选择，也不需要
# 打开 DEVEL。
#
# 用法: setup-host-llvm.sh <ZWRT 源码目录>
# 环境变量 HOST_LLVM_BIN 可显式指定包含所需工具的 bin 目录（测试用）。
set -euo pipefail

ROOT="$(cd "${1:?用法: setup-host-llvm.sh <ZWRT 源码目录>}" && pwd)"

candidates=()
if [ -n "${HOST_LLVM_BIN:-}" ]; then
  candidates+=("$HOST_LLVM_BIN")
else
  clang_path="$(command -v clang || true)"
  if [ -n "$clang_path" ]; then
    candidates+=("$(dirname "$(readlink -f "$clang_path")")")
  fi
  for d in /usr/lib/llvm-*/bin; do
    [ -d "$d" ] && candidates+=("$d")
  done
fi

LLVM_BIN=""
for d in ${candidates[@]+"${candidates[@]}"}; do
  ok=1
  for tool in clang llc opt llvm-dis llvm-strip; do
    if [ ! -x "$d/$tool" ]; then
      ok=0
      break
    fi
  done
  if [ "$ok" -eq 1 ]; then
    LLVM_BIN="$d"
    break
  fi
done

if [ -z "$LLVM_BIN" ]; then
  echo "::error::未找到可用的宿主机 LLVM 工具链（需要 clang、llc、opt、llvm-dis、llvm-strip）；请先运行 scripts/install-deps.sh"
  exit 1
fi

clang_version="$("$LLVM_BIN/clang" --version | sed -n 's/.*version \([0-9][0-9.]*\).*/\1/p' | head -n1)"
clang_major="${clang_version%%.*}"
if ! printf '%s' "${clang_major:-}" | grep -Eq '^[0-9]+$' || [ "${clang_major:-0}" -lt 12 ]; then
  echo "::error::宿主机 clang 版本过旧或无法识别（${clang_version:-unknown}），OpenWrt 要求 >= 12"
  exit 1
fi

rm -rf "$ROOT/llvm-bpf"
mkdir -p "$ROOT/llvm-bpf"
ln -s "$LLVM_BIN" "$ROOT/llvm-bpf/bin"
printf '%s\n' "$clang_version" > "$ROOT/llvm-bpf/.llvm-version"
echo "已登记宿主机 LLVM 作为 BPF 预编译工具链: $LLVM_BIN (clang $clang_version)"

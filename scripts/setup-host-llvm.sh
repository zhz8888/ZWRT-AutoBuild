#!/usr/bin/env bash
# 把宿主机的 clang/LLVM 登记为 ZWRT 的预编译 BPF 工具链。
# 用法: setup-host-llvm.sh <ZWRT 源码目录>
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

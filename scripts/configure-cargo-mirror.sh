#!/usr/bin/env bash
# 配置 Cargo 使用中科大 crates.io 稀疏索引。
# 若已有其他配置，先备份为 config.toml.zwrt-ci.bak。
set -euo pipefail

CARGO_DIR="${CARGO_HOME:-${HOME:?缺少 HOME，无法定位 Cargo 配置}/.cargo}"
CONFIG="$CARGO_DIR/config.toml"
MARKER="# ZWRT-CI cargo mirror: USTC crates.io sparse index"

mkdir -p "$CARGO_DIR"
if [ -f "$CONFIG" ] && ! grep -Fq "$MARKER" "$CONFIG"; then
  cp -f "$CONFIG" "$CONFIG.zwrt-ci.bak"
fi
if [ -d "$CONFIG" ]; then
  echo "::error::Cargo 配置路径是目录而非文件：$CONFIG" >&2
  exit 1
fi
cat > "$CONFIG" <<'EOF'
# ZWRT-CI cargo mirror: USTC crates.io sparse index
[source.crates-io]
replace-with = "ustc"

[source.ustc]
registry = "sparse+https://mirrors.ustc.edu.cn/crates.io-index/"
EOF
echo "Cargo 软件源已切换到中科大稀疏索引：$CONFIG"

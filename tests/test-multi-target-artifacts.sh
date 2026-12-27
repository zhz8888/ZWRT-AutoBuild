#!/usr/bin/env bash
# 多目标产物回归：用合成产物和本地裸仓验证 collect-images 的产物收集、
# compose-release 的多目标展平/去重，以及 publish-branch 的 ci-artifact 分支布局。
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-artifacts-test.XXXXXX")"
cleanup() { [ "${KEEP_WORK:-0}" = 1 ] && { echo "保留测试目录: $WORK" >&2; return 0; }; rm -rf "$WORK"; }
trap cleanup EXIT
ASSETS="$WORK/assets"

make_target() {
  local board="$1" sub="$2" id="$3" kver="$4" verm="$5" tag="$6"
  local img="$ASSETS/images/$board/$sub" pkg="$ASSETS/packages/$board/$sub"
  mkdir -p "$img" "$pkg/packages" "$pkg/kmods/$kver-1-$verm"
  printf '{"target":"%s/%s","version_number":"v4.0 20261221 44bd614","tag":"%s"}\n' "$board" "$sub" "$tag" > "$img/profiles.json"
  printf 'config-%s\n' "$tag" > "$img/config.buildinfo"
  printf 'feeds-%s\n' "$tag" > "$img/feeds.buildinfo"
  printf 'version-%s\n' "$tag" > "$img/version.buildinfo"
  printf 'firmware-%s\n' "$tag" > "$img/zwrt-v4.0-20261221-44bd614-$id-test-squashfs-sysupgrade.bin"
  printf 'initramfs-%s\n' "$tag" > "$img/zwrt-v4.0-20261221-44bd614-$id-test-initramfs.itb"
  printf 'sdk-%s\n' "$tag" > "$img/zwrt-sdk-$id-20261221.tar.zst"
  printf 'imagebuilder-%s\n' "$tag" > "$img/zwrt-imagebuilder-$id-Linux-x86_64.tar.zst"
  printf 'toolchain-%s\n' "$tag" > "$img/zwrt-toolchain-$id-Linux-x86_64.tar.zst"
  printf '{"profiles":{}}\n' > "$img/zwrt-v4.0-20261221-44bd614-$id.manifest"
  printf 'apk-%s\n' "$tag" > "$pkg/packages/base-files-test.apk"
  printf 'kmod-%s\n' "$tag" > "$pkg/kmods/$kver-1-$verm/kmod-test.apk"
  printf 'idx-%s\n' "$tag" > "$pkg/packages/packages.adb"
  # 原始包目录的 Packages.manifest 不是 Release 附件，不参与展平或重名冲突判断。
  printf 'raw-packages-manifest-%s\n' "$tag" > "$pkg/packages/Packages.manifest"
  printf 'raw-kmods-manifest-%s\n' "$tag" > "$pkg/kmods/$kver-1-$verm/Packages.manifest"
  printf '{"version":2}\n' > "$pkg/packages/index.json"
  printf 'kidx-%s\n' "$tag" > "$pkg/kmods/$kver-1-$verm/packages.adb"
  printf '{"version":2}\n' > "$pkg/kmods/$kver-1-$verm/index.json"
  printf 'pkg-%s\n' "$tag" | gzip -n > "$pkg/zwrt-packages-$id-aarch64_cortex-a53-20261221.tar.gz"
  printf 'kmods-%s\n' "$tag" | gzip -n > "$pkg/zwrt-kmods-$id-$kver-aarch64_cortex-a53-20261221.tar.gz"
  printf 'PUBLIC KEY %s\n' "$tag" > "$pkg/public-key.pem"
  cat > "$pkg/build-meta.env" <<EOF
ZWRT_TARGET=$board/$sub
ZWRT_KVER=$kver
ZWRT_KREL=1
ZWRT_VERMAGIC=$verm
ZWRT_STAMP=20261221
EOF
}

make_target zte zx279133 zte-zx279133 7.3.9 aaa111 primary
make_target zx279131 generic zx279131-generic 7.3.9 bbb222 secondary
# 两个 target 的 public-key.pem 内容相同，展平时应去重而不报冲突。
printf 'PUBLIC KEY shared\n' > "$ASSETS/packages/zte/zx279133/public-key.pem"
printf 'PUBLIC KEY shared\n' > "$ASSETS/packages/zx279131/generic/public-key.pem"

echo "== collect-images 收集固件、元数据与构建工具归档 =="
COLLECT_SRC="$WORK/collect-src"
CBIN="$COLLECT_SRC/bin/targets/zte/zx279133"
mkdir -p "$CBIN/packages"
printf 'fw\n' > "$CBIN/zwrt-v4.0-20261221-abcdef1-test-squashfs-sysupgrade.bin"
printf 'meta\n' > "$CBIN/profiles.json"
printf 'sdk\n' > "$CBIN/zwrt-sdk-zte-zx279133_gcc-test.tar.zst"
printf 'ib\n' > "$CBIN/zwrt-imagebuilder-zte-zx279133.test.tar.zst"
printf 'tc\n' > "$CBIN/zwrt-toolchain-zte-zx279133_gcc-test.tar.zst"
printf 'ignored\n' > "$CBIN/not-an-artifact.txt"
ZWRT_TARGET=zte/zx279133 bash "$REPO_DIR/scripts/collect-images.sh" "$COLLECT_SRC" "$WORK/collect-out" >/dev/null
for f in zwrt-v4.0-20261221-abcdef1-test-squashfs-sysupgrade.bin profiles.json \
         zwrt-sdk-zte-zx279133_gcc-test.tar.zst zwrt-imagebuilder-zte-zx279133.test.tar.zst zwrt-toolchain-zte-zx279133_gcc-test.tar.zst; do
  [ -s "$WORK/collect-out/$f" ] || { echo "FAIL: collect-images 缺少 $f" >&2; exit 1; }
done
[ ! -e "$WORK/collect-out/not-an-artifact.txt" ] || { echo "FAIL: collect-images 不应收集无关文件" >&2; exit 1; }
echo "ok - collect-images 同时收集固件、元数据与 SDK/ImageBuilder/工具链归档"

echo "== compose-release 多目标展平 =="
cp -a "$ASSETS" "$WORK/release"
bash "$REPO_DIR/scripts/compose-release.sh" "$WORK/release" CI_TEST "CI TEST" >/dev/null
for f in profiles.json profiles-zx279131-generic.json config.buildinfo zx279131-generic-config.buildinfo \
         feeds.buildinfo zx279131-generic-feeds.buildinfo version.buildinfo zx279131-generic-version.buildinfo \
         zwrt-sdk-zte-zx279133-20261221.tar.zst zwrt-imagebuilder-zte-zx279133-Linux-x86_64.tar.zst zwrt-toolchain-zte-zx279133-Linux-x86_64.tar.zst \
         zwrt-sdk-zx279131-generic-20261221.tar.zst zwrt-imagebuilder-zx279131-generic-Linux-x86_64.tar.zst zwrt-toolchain-zx279131-generic-Linux-x86_64.tar.zst \
         public-key.pem sha256sums.txt README.md; do
  [ -f "$WORK/release/$f" ] || { echo "FAIL: 缺少 $f" >&2; exit 1; }
done
grep -q '"tag":"primary"' "$WORK/release/profiles.json"
grep -q '"tag":"secondary"' "$WORK/release/profiles-zx279131-generic.json"
[ "$(cat "$WORK/release/config.buildinfo")" = "config-primary" ]
[ "$(cat "$WORK/release/zx279131-generic-config.buildinfo")" = "config-secondary" ]
grep -q '  \./profiles.json$' "$WORK/release/sha256sums.txt"
grep -q '  \./profiles-zx279131-generic.json$' "$WORK/release/sha256sums.txt"
for f in zwrt-sdk-zte-zx279133-20261221.tar.zst zwrt-imagebuilder-zte-zx279133-Linux-x86_64.tar.zst \
         zwrt-toolchain-zte-zx279133-Linux-x86_64.tar.zst zwrt-sdk-zx279131-generic-20261221.tar.zst \
         zwrt-imagebuilder-zx279131-generic-Linux-x86_64.tar.zst zwrt-toolchain-zx279131-generic-Linux-x86_64.tar.zst; do
  grep -Fq "  ./$f" "$WORK/release/sha256sums.txt" || { echo "FAIL: 发布校验和缺少 $f" >&2; exit 1; }
done
[ "$(cat "$WORK/release/zwrt-sdk-zte-zx279133-20261221.tar.zst")" = sdk-primary ] || { echo 'FAIL: 主目标 SDK 归档内容错误' >&2; exit 1; }
[ "$(cat "$WORK/release/zwrt-imagebuilder-zx279131-generic-Linux-x86_64.tar.zst")" = imagebuilder-secondary ] || { echo 'FAIL: 次目标 ImageBuilder 归档内容错误' >&2; exit 1; }
if grep -q '  \.\./' "$WORK/release/sha256sums.txt"; then echo "FAIL: 校验和不应包含上级目录路径" >&2; exit 1; fi
( cd "$WORK/release" && sha256sum -c sha256sums.txt >/dev/null )
if [ -n "$(find "$WORK/release" -mindepth 1 -type d)" ]; then echo "FAIL: 目录未清理" >&2; exit 1; fi
if [ -e "$WORK/release/Packages.manifest" ]; then echo "FAIL: 原始包目录的 Packages.manifest 不应进入 Release" >&2; exit 1; fi
echo "ok - 展平后主目标保留原名，其余目标元数据带目标 ID 前缀，校验和覆盖两者"

echo "== publish-branch 多目标分支布局 =="
BARE="$WORK/remote.git"
git init -q --bare "$BARE"
export GITHUB_OUTPUT="$WORK/github-output" ZWRT_REF=next GITHUB_SHA=testcommit
export ZWRT_SHA=44bd6145ddebf6e445fcff20ab23efc170bd88e0 ZWRT_PUSH_URL="$BARE"
bash "$REPO_DIR/scripts/publish-branch.sh" "$ASSETS" ci-artifact/test "$WORK/fake-owner/fake-repo" >/dev/null
BRANCH=ci-artifact/test
TREE="$(git -C "$BARE" ls-tree -r --name-only "$BRANCH")"
for f in \
  targets/zte/zx279133/profiles.json \
  targets/zte/zx279133/packages/base-files-test.apk \
  targets/zte/zx279133/packages/index.json \
  targets/zte/zx279133/kmods/7.3.9-1-aaa111/kmod-test.apk \
  targets/zte/zx279133/kmods/7.3.9-1-aaa111/packages.adb \
  targets/zte/zx279133/public-key.pem \
  targets/zx279131/generic/profiles.json \
  targets/zx279131/generic/packages/base-files-test.apk \
  targets/zx279131/generic/kmods/7.3.9-1-bbb222/kmod-test.apk \
  targets/zx279131/generic/kmods/7.3.9-1-bbb222/packages.adb \
  targets/zx279131/generic/public-key.pem \
  BUILD-INFO.md sha256sums.txt; do
  grep -qx "$f" <<< "$TREE" || { echo "FAIL: 分支缺少 $f" >&2; echo "$TREE" >&2; exit 1; }
done
if grep -q 'zwrt-packages-.*\.tar\.gz' <<< "$TREE"; then echo "FAIL: 压缩包不应进 ci-artifact 分支" >&2; exit 1; fi
if grep -q '\.tar\.zst$' <<< "$TREE"; then echo "FAIL: SDK/ImageBuilder/工具链归档不应进 ci-artifact 分支" >&2; exit 1; fi
[ "$(git -C "$BARE" show "$BRANCH:targets/zte/zx279133/kmods/7.3.9-1-aaa111/kmod-test.apk")" = "kmod-primary" ]
[ "$(git -C "$BARE" show "$BRANCH:targets/zx279131/generic/kmods/7.3.9-1-bbb222/kmod-test.apk")" = "kmod-secondary" ]
grep -q 'zx279131/generic' <<< "$(git -C "$BARE" show "$BRANCH:BUILD-INFO.md")"
echo "ok - 两个 target 分别落入 targets/<board>/<subtarget>/，kmods 使用各自 vermagic"
echo "全部多目标产物回归测试通过。"

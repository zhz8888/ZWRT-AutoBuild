#!/usr/bin/env bash
# 多 target 产物回归测试：只构造合成文件，验证 compose-release 的元数据隔离，
# 以及 publish-branch 按 target 写入 ci-artifact 分支布局。不访问网络。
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
  printf '{"profiles":{}}\n' > "$img/zwrt-v4.0-20261221-44bd614-$id.manifest"
  printf 'apk-%s\n' "$tag" > "$pkg/packages/base-files-test.apk"
  printf 'kmod-%s\n' "$tag" > "$pkg/kmods/$kver-1-$verm/kmod-test.apk"
  printf 'idx-%s\n' "$tag" > "$pkg/packages/packages.adb"
  # 原始包目录里的同名清单不是 Release 附件，不能参与展平或触发重名冲突。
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
# 同一个公钥在两份 target 产物里内容一致，展平时应去重而不是报冲突。
printf 'PUBLIC KEY shared\n' > "$ASSETS/packages/zte/zx279133/public-key.pem"
printf 'PUBLIC KEY shared\n' > "$ASSETS/packages/zx279131/generic/public-key.pem"

echo "== compose-release 多目标展平 =="
cp -a "$ASSETS" "$WORK/release"
bash "$REPO_DIR/scripts/compose-release.sh" "$WORK/release" CI_TEST "CI TEST" >/dev/null
for f in profiles.json profiles-zx279131-generic.json config.buildinfo zx279131-generic-config.buildinfo \
         feeds.buildinfo zx279131-generic-feeds.buildinfo version.buildinfo zx279131-generic-version.buildinfo \
         public-key.pem sha256sums.txt README.md; do
  [ -f "$WORK/release/$f" ] || { echo "FAIL: 缺少 $f" >&2; exit 1; }
done
grep -q '"tag":"primary"' "$WORK/release/profiles.json"
grep -q '"tag":"secondary"' "$WORK/release/profiles-zx279131-generic.json"
[ "$(cat "$WORK/release/config.buildinfo")" = "config-primary" ]
[ "$(cat "$WORK/release/zx279131-generic-config.buildinfo")" = "config-secondary" ]
grep -q '  \./profiles.json$' "$WORK/release/sha256sums.txt"
grep -q '  \./profiles-zx279131-generic.json$' "$WORK/release/sha256sums.txt"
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
[ "$(git -C "$BARE" show "$BRANCH:targets/zte/zx279133/kmods/7.3.9-1-aaa111/kmod-test.apk")" = "kmod-primary" ]
[ "$(git -C "$BARE" show "$BRANCH:targets/zx279131/generic/kmods/7.3.9-1-bbb222/kmod-test.apk")" = "kmod-secondary" ]
grep -q 'zx279131/generic' <<< "$(git -C "$BARE" show "$BRANCH:BUILD-INFO.md")"
echo "ok - 两个 target 分别落入 targets/<board>/<subtarget>/，kmods 使用各自 vermagic"
echo "全部多目标产物回归测试通过。"

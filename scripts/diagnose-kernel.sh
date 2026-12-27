#!/usr/bin/env bash
# 编译失败时以单线程和详细输出重跑内核或镜像打包相关目标。
# 用法: diagnose-kernel.sh <ZWRT 源码目录> <日志文件>
# 仅作诊断，始终以 0 退出，不改变构建结论。
set -uo pipefail

ROOT="$(cd "${1:?用法: diagnose-kernel.sh <ZWRT 源码目录> <日志文件>}" && pwd)"

# 先固化为绝对路径，避免后续 cd 后相对路径失效。
case "${2:?用法: diagnose-kernel.sh <ZWRT 源码目录> <日志文件>}" in
  /*) LOG="$2" ;;
  *)  LOG="$(pwd)/$2" ;;
esac

cd "$ROOT"

STEP_TIMEOUT=1800

log() { echo "$*" | tee -a "$LOG"; }

# 必须在写入诊断日志前判断，避免追加输出影响对原始失败日志的匹配。
kernel_related=1
if [ -f "$LOG" ]; then
  if ! grep -qE 'package/kernel/(linux|ubootenv)[^ ]* failed|ERROR: .*kernel' "$LOG"; then
    kernel_related=0
  fi
fi

# 镜像打包失败应重跑 install；重跑内核 compile 无法复现此类错误。
image_related=0
if [ -f "$LOG" ] && grep -qE 'make\[[0-9]+\] -C target/linux install' "$LOG"; then
  image_related=1
fi

log ""
log "===== 内核失败诊断（-j1 V=s）====="
log "开始时间: $(date -u '+%Y-%m-%d %H:%M:%S UTC')"

if [ "$image_related" -eq 1 ]; then
  log ""
  log "----- 重跑 target/linux/install（镜像打包）-----"
  timeout "$STEP_TIMEOUT" make target/linux/install V=s -j1 2>&1 \
    | tee -a "$LOG" \
    | tail -n 200
  rc=${PIPESTATUS[0]}
  log ""
  if [ "$rc" -eq 0 ]; then
    log "诊断结论：镜像打包重跑通过，可能是并行竞争或偶发问题，建议整体重跑一次"
  elif [ "$rc" -eq 124 ]; then
    log "::warning::target/linux/install 诊断超时（${STEP_TIMEOUT}s）"
    log "诊断结论：超时未出结果，请查看上方输出"
  else
    log "::error::target/linux/install 重跑失败，退出码 $rc，真实错误见上方输出"
    log "诊断结论：镜像打包可稳定复现失败，问题不在并行竞争或偶发因素"
  fi
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "## 镜像打包失败诊断"
      echo ""
      echo "- 已用 \`make target/linux/install V=s -j1\` 重跑，退出码 $rc"
      echo "- 完整输出见 build.log 的「镜像打包诊断」段落"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 0
fi

if [ "$kernel_related" -eq 0 ]; then
  log "日志中未发现内核相关失败，跳过内核重编"
  log "（若判断有误，可手动用 make package/kernel/linux/compile V=s -j1 复查）"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "## 内核编译失败诊断"
      echo ""
      echo "- 日志中未发现内核相关失败，已跳过重编"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 0
fi

# 按依赖顺序先重跑内核本体，再重跑内核模块集合。
TARGETS=(
  "target/linux/compile"
  "package/kernel/linux/compile"
)

failed_target=""
for target in "${TARGETS[@]}"; do
  log ""
  log "----- 重跑 $target -----"

  # 完整输出写入日志，控制台只显示尾部。
  timeout "$STEP_TIMEOUT" make "$target" V=s -j1 2>&1 \
    | tee -a "$LOG" \
    | tail -n 300
  rc=${PIPESTATUS[0]}

  if [ "$rc" -eq 124 ]; then
    log "::warning::$target 诊断超时（${STEP_TIMEOUT}s），跳过"
    continue
  fi
  if [ "$rc" -ne 0 ]; then
    failed_target="$target"
    log "::error::$target 重跑失败，退出码 $rc，真实错误见上方输出"
    break
  fi
  log "$target 重跑通过"
done

log ""
if [ -n "$failed_target" ]; then
  log "诊断结论：$failed_target 可稳定复现失败，问题不在并行竞争或偶发因素"
else
  log "诊断结论：单线程重跑未复现失败，可能是并行竞争或偶发问题，建议整体重跑一次"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## 内核编译失败诊断"
    echo ""
    if [ -n "$failed_target" ]; then
      echo "- 复现失败的目标：\`$failed_target\`"
      echo "- 结论：可稳定复现，非并行竞争或偶发因素"
    else
      echo "- 单线程重跑未复现失败"
      echo "- 结论：可能是并行竞争或偶发问题，建议整体重跑"
    fi
    echo "- 完整输出见 build.log 的「内核失败诊断」段落"
  } >> "$GITHUB_STEP_SUMMARY"
fi

exit 0

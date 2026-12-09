#!/usr/bin/env bash
# 编译失败时以单线程 + 详细输出重跑内核相关目标。
#
# 用法: diagnose-kernel.sh <ZWRT 源码目录> <日志文件>
#
# 背景：make world 用 -j 并行编译，失败信息会被其他目标的输出冲散。
# 上一次构建的日志里只剩一句 "ERROR: package/kernel/linux failed to build."，
# 看不到真正的错误，无法定位。这里用 -j1 V=s 重跑内核相关目标，
# 把完整编译命令与报错原文打出来。
#
# 只在日志确实出现内核相关失败时才重跑：内核重编动辄半小时以上，
# 若失败原因与内核无关（比如镜像打包脚本出错），重跑纯属浪费。
#
# 该脚本不改变构建结论，始终以 0 退出。
set -uo pipefail

ROOT="$(cd "${1:?用法: diagnose-kernel.sh <ZWRT 源码目录> <日志文件>}" && pwd)"

# 与 build.sh 保持同一规则：日志路径固化为绝对路径。
# 下面会 cd 进源码目录，相对路径会指到错误位置，
# 导致读不到 build.sh 写下的日志、追加的内容也传不上去。
case "${2:?用法: diagnose-kernel.sh <ZWRT 源码目录> <日志文件>}" in
  /*) LOG="$2" ;;
  *)  LOG="$(pwd)/$2" ;;
esac

cd "$ROOT"

# 单个目标最多跑这么久，避免诊断把整个 job 拖到超时
STEP_TIMEOUT=1800

log() { echo "$*" | tee -a "$LOG"; }

# 判断失败是否与内核有关。必须在写任何日志之前完成判断：
# 下面的 log() 会往同一个文件追加内容，先写再查会读到自己的输出，
# 导致「日志不存在」这条兜底逻辑失效。
kernel_related=1
if [ -f "$LOG" ]; then
  if ! grep -qE 'package/kernel/(linux|ubootenv)[^ ]* failed|ERROR: .*kernel' "$LOG"; then
    kernel_related=0
  fi
fi

# 镜像打包（target/linux install）失败是另一类问题：内核本身能编过，
# 挂在 Image/Build 里的脚本上（例如固件头字段超长、镜像超尺寸）。
# 这种情况重跑内核 compile 毫无意义，必须重跑 install 才能看到真实报错。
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

# 按依赖顺序：先内核本体，再内核模块集合。
# 两者都是 OpenWrt 里确定存在的 target，不会因版本差异报「无此规则」。
TARGETS=(
  "target/linux/compile"
  "package/kernel/linux/compile"
)

failed_target=""
for target in "${TARGETS[@]}"; do
  log ""
  log "----- 重跑 $target -----"

  # 完整输出进日志，控制台只留尾部，避免刷屏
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

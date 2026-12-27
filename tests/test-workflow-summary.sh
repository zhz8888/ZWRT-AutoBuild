#!/usr/bin/env bash
# 工作流摘要回归：只读取 .gitea/workflows/zwrt-autobuild.yml 和合成的最小产物目录，
# 不访问网络、不调用 Gitea API、不接触真实发布产物。验证每个作业「写入任务摘要」
# 步骤的真实 run 脚本在替换 Actions 表达式后可被 bash 解析；再在桩目录上执行发布摘要，
# 检查生成的 Markdown 内容、文件计数与退出码。
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zwrt-workflow-summary-test.XXXXXX")"
cleanup() { [ "${KEEP_WORK:-0}" = 1 ] && { echo "保留测试目录: $WORK" >&2; return 0; }; rm -rf "$WORK"; }
trap cleanup EXIT

TEST_TAG="CI_20260102_030405"
TEST_BRANCH="ci-artifact/20260102-030405"
export TEST_TAG TEST_BRANCH

echo "== 提取各作业「写入任务摘要」步骤的真实 run 脚本 =="
python3 - "$REPO_DIR" "$WORK" <<'PY'
from pathlib import Path
import os
import re
import sys

repo = Path(sys.argv[1])
work = Path(sys.argv[2])
text = (repo / ".gitea/workflows/zwrt-autobuild.yml").read_text(encoding="utf-8")
lines = text.splitlines()

def job_of(index):
    for j in range(index - 1, -1, -1):
        m = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", lines[j])
        if m:
            return m.group(1)
    raise AssertionError("未找到摘要步骤所属的 job")

blocks = {}
for i, line in enumerate(lines):
    if line.strip() != "- name: 写入任务摘要":
        continue
    indent = len(line) - len(line.lstrip(" "))
    run_idx = None
    for j in range(i + 1, len(lines)):
        if lines[j] == " " * (indent + 2) + "run: |":
            run_idx = j
            break
        if lines[j].strip() and len(lines[j]) - len(lines[j].lstrip(" ")) <= indent:
            break
    assert run_idx is not None, f"第 {i + 1} 行的摘要步骤没有 run: |"
    body_indent = indent + 4
    body = []
    for content in lines[run_idx + 1:]:
        if content.strip() == "":
            body.append("")
            continue
        if len(content) - len(content.lstrip(" ")) < body_indent:
            break
        assert content.startswith(" " * body_indent), f"摘要脚本缩进异常: {content!r}"
        body.append(content[body_indent:])
    while body and body[-1] == "":
        body.pop()
    job = job_of(i)
    assert job not in blocks, f"job {job} 出现了多个摘要步骤"
    blocks[job] = "\n".join(body) + "\n"

assert set(blocks) == {"build", "publish"}, sorted(blocks)
expr = re.compile(r"\$\{\{.*?\}\}")
for job, script in blocks.items():
    rendered = expr.sub("github_expression_value", script)
    assert "${{" not in rendered, f"{job}: 仍有未替换的 Actions 表达式"
    (work / f"summary-{job}.sh").write_text(rendered, encoding="utf-8", newline="\n")

publish = blocks["publish"]
publish = publish.replace("${{ steps.stamp.outputs.tag }}", os.environ["TEST_TAG"])
publish = publish.replace("${{ steps.stamp.outputs.branch }}", os.environ["TEST_BRANCH"])
assert "${{" not in publish, "publish 摘要含未预期表达式"
(work / "summary-publish-runtime.sh").write_text(publish, encoding="utf-8", newline="\n")
print("已提取摘要步骤:", ", ".join(sorted(blocks)))
PY

echo "== 检查所有摘要脚本的 bash 语法 =="
for script in "$WORK"/summary-build.sh "$WORK"/summary-publish-runtime.sh; do
  bash -n "$script"
  echo "ok - bash -n $(basename "$script")"
done

echo "== 在合成产物目录上执行发布摘要 =="
RUN="$WORK/run"
mkdir -p "$RUN/staging/images/zte/zx279133" "$RUN/staging/images/zx279131/generic" \
  "$RUN/staging/packages/zte/zx279133" "$RUN/staging/packages/zx279131/generic" \
  "$RUN/release-assets"
printf 'a\n' > "$RUN/staging/images/zte/zx279133/dev-a.bin"
printf 'b\n' > "$RUN/staging/images/zx279131/generic/dev-b.bin"
printf 'KVER=7.3.10\n' > "$RUN/staging/packages/zte/zx279133/build-meta.env"
printf 'KVER=7.3.10\n' > "$RUN/staging/packages/zx279131/generic/build-meta.env"
printf 'pkg\n' > "$RUN/staging/packages/zte/zx279133/a.apk"
printf 'pkg\n' > "$RUN/staging/packages/zx279131/generic/b.apk"
# SDK、ImageBuilder 与工具链归档只随 Release 发布，不计入 ci-artifact 分支的 images 文件数。
printf 'sdk\n' > "$RUN/staging/images/zte/zx279133/zwrt-sdk-zte-zx279133-test.tar.zst"
printf 'ib\n' > "$RUN/staging/images/zx279131/generic/zwrt-imagebuilder-zx279131-generic-test.tar.zst"
printf 'tc\n' > "$RUN/staging/images/zte/zx279133/zwrt-toolchain-zte-zx279133-test.tar.zst"
printf '# readme\n' > "$RUN/release-assets/README.md"
printf 'aaa  firmware-a.bin\nbbb  firmware-b.bin\n' > "$RUN/release-assets/sha256sums.txt"
printf 'sig\n' > "$RUN/release-assets/sha256sums.txt.sig"
printf 'firmware\n' > "$RUN/release-assets/firmware-a.bin"
printf 'firmware\n' > "$RUN/release-assets/firmware-b.bin"

SUMMARY_FILE="$WORK/github-step-summary.md"
(
  cd "$RUN"
  GITHUB_STEP_SUMMARY="$SUMMARY_FILE" ZWRT_SHA="dcf957a0c4ac58f89c193d1875f49a79512166b2" \
    bash "$WORK/summary-publish-runtime.sh"
)
test -s "$SUMMARY_FILE"

python3 - "$SUMMARY_FILE" "$TEST_TAG" "$TEST_BRANCH" <<'PY'
from pathlib import Path
import sys

summary = Path(sys.argv[1]).read_text(encoding="utf-8")
tag, branch = sys.argv[2], sys.argv[3]
lines = summary.splitlines()
assert "### 发布结果" in lines
assert f"| Release 标签 | `{tag}` |" in lines, summary
assert f"| 产物分支 | `{branch}` |" in lines, summary
assert "| ZWRT 提交 | `dcf957a0c4ac58f89c193d1875f49a79512166b2` |" in lines, summary
assert "| 构建目标 | `zte/zx279133 zx279131/generic ` |" in lines, summary
assert "**Release 附件**（4 个）" in lines, summary
# 附件列表只列发布文件，不包含说明文件 README.md。
for name in ("firmware-a.bin", "firmware-b.bin", "sha256sums.txt", "sha256sums.txt.sig"):
    assert name in summary, f"摘要缺少附件 {name}:\n{summary}"
assert "README.md" not in summary, summary
assert "校验和：`sha256sums.txt`（2 项）" in lines, summary
assert "固件发布签名：已生成并验证通过（`sha256sums.txt.sig`）" in lines, summary
# 分支内容按文件计数：images 只算固件与元数据 2 个（不含 3 个 tar.zst 构建工具归档），packages 4 个。
assert any(l.startswith("images") and l.split()[-2:] == ["2", "个文件"] for l in lines), summary
assert any(l.startswith("packages") and l.split()[-2:] == ["4", "个文件"] for l in lines), summary
print("ok - 发布摘要 Markdown 包含标签、分支、提交、构建目标、附件清单、计数与签名状态")
PY

echo "全部工作流摘要回归测试通过。"

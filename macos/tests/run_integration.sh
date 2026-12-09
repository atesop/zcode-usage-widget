#!/bin/bash
# 运行 glmu_widget.swift 的进程内集成测试
# 做法：界面源码复制一份、只去掉入口标记（@main），与测试文件一起用 swiftc 编成临时可执行文件后执行。
#       界面源码本身不改；副本与原文件只差那一行，脚本会自检
# 副作用：会短暂显示一个面板（不激活应用、不抢焦点）；不联网；不碰真实的用户配置
# 用法：bash macos/tests/run_integration.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
model="$here/../glmu_model.swift"
widget="$here/../glmu_widget.swift"
tests="$here/test_widget.swift"

for f in "$model" "$widget" "$tests"; do
  if [[ ! -f "$f" ]]; then
    echo "缺少文件: $f" >&2
    exit 2
  fi
done

work="$(mktemp -d "${TMPDIR:-/tmp}/glmu-integration.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/run"

# 一个可执行文件只能有一个入口：界面源码的副本去掉入口标记，入口改由测试文件提供
grep -v -x '@main' "$widget" > "$work/glmu_widget.swift"
lines_before="$(grep -c '' "$widget")"
lines_after="$(grep -c '' "$work/glmu_widget.swift")"
if [[ "$lines_before" -ne "$(( lines_after + 1 ))" ]] || ! cmp -s <(grep -v -x '@main' "$widget") "$work/glmu_widget.swift"; then
  echo "界面源码的副本不对：应当只比原文件少入口标记那一行" >&2
  exit 2
fi

# 部署目标与 build.sh、run.sh 保持一致
target="$(uname -m)-apple-macosx13.0"
if ! xcrun swiftc -Onone -parse-as-library -target "$target" "$model" "$work/glmu_widget.swift" "$tests" \
     -o "$work/test_widget" 2> "$work/build.log"; then
  echo "编译失败：" >&2
  cat "$work/build.log" >&2
  exit 2
fi

"$work/test_widget" "$work/run"

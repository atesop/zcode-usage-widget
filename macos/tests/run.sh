#!/bin/bash
# 运行 glmu_model.swift 的纯逻辑断言
# 做法：把被测源码与断言文件一起用 swiftc 编成临时可执行文件后执行，退出码即结果
# 用法：bash macos/tests/run.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
model="$here/../glmu_model.swift"
tests="$here/test_model.swift"

for f in "$model" "$tests"; do
  if [[ ! -f "$f" ]]; then
    echo "缺少文件: $f" >&2
    exit 2
  fi
done

work="$(mktemp -d "${TMPDIR:-/tmp}/glmu-tests.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# 多文件编译时顶层代码只允许出现在 main.swift，因此断言文件用 @main 入口并按库模式解析；
# 部署目标与 build.sh 保持一致，模型里的可用性问题在断言阶段就能暴露
target="$(uname -m)-apple-macosx13.0"
if ! xcrun swiftc -parse-as-library -target "$target" "$model" "$tests" -o "$work/test_model" 2>"$work/build.log"; then
  echo "编译失败：" >&2
  cat "$work/build.log" >&2
  exit 2
fi

"$work/test_model"

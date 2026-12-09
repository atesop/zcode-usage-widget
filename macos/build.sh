#!/bin/bash
# 构建 Mac 悬浮小组件 glmu-widget.app
# 做法: swiftc 编译两个源文件 → 组装 .app → ad-hoc 签名 → 自检
# 产物: macos/dist/glmu-widget.app（不入库）
# 用法: bash macos/build.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dist="${here}/dist"
app="${dist}/glmu-widget.app"
binary="${app}/Contents/MacOS/glmu-widget"
target="$(uname -m)-apple-macosx13.0"

# 每次构建先清空产物目录，避免旧文件残留
rm -rf "${dist}"
mkdir -p "${app}/Contents/MacOS"

# 多文件编译时顶层代码只允许出现在 main.swift，入口用 @main 并按库模式解析；
# 部署目标与 macos/tests/run.sh 保持一致
xcrun swiftc -O -parse-as-library -target "${target}" \
  "${here}/glmu_model.swift" "${here}/glmu_widget.swift" -o "${binary}"

cp "${here}/Info.plist" "${app}/Contents/Info.plist"

# ad-hoc 签名：本机自建自用，不涉及开发者证书
codesign --force --sign - "${app}"

# 自检：plist 合法、签名可验
plutil -lint "${app}/Contents/Info.plist"
codesign --verify --strict "${app}"
codesign -dv "${app}" 2>&1 | grep -E '^(Identifier|Signature|TeamIdentifier)=' || true

echo "构建完成: ${app}"

#!/bin/bash
# 构建 macos/tests/tools 下的测试工具，产物在 macos/dist/tools/（不入库）
# 注意: bash macos/build.sh 会清空 macos/dist/，重建小组件之后要重新运行本脚本。
#       snapshot 是和小组件源码一起编译的，小组件源码改了也要重新编
# 用法: bash macos/tests/tools/build.sh [目标 ...]     不带参数 = 全部
#       目标: envcheck（环境检查）probe（界面探测）typist（按键对照窗口）snapshot（离屏渲染）
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
macos="$(cd "${here}/../.." && pwd)"
out="${macos}/dist/tools"
# 部署目标与 macos/build.sh、macos/tests/run.sh 保持一致
target="$(uname -m)-apple-macosx13.0"

work="$(mktemp -d "${TMPDIR:-/tmp}/glmu-tools.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"

targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then targets=(envcheck probe typist snapshot); fi

# compile <名称> <输出文件> <swiftc 参数 ...>
compile() {
  local name="$1" binary="$2"
  shift 2
  if ! xcrun swiftc -Onone -target "$target" "$@" -o "$binary" 2> "$work/$name.log"; then
    echo "编译失败（${name}）：" >&2
    grep -E 'error' "$work/$name.log" | sed -E "s#${here}/##" | cut -c1-220 | head -20 >&2
    exit 2
  fi
  if grep -q 'warning' "$work/$name.log"; then
    echo "（${name} 有编译警告）"
    grep -E 'warning' "$work/$name.log" | sed -E "s#${here}/##" | cut -c1-200 | head -10
  fi
  echo "已构建 ${name} → ${binary/#${HOME}/~}"
}

for name in "${targets[@]}"; do
  case "${name}" in
    envcheck|probe)
      # 单文件、顶层代码：不加 -parse-as-library
      compile "${name}" "$out/$name" "${here}/${name}.swift"
      ;;
    typist)
      app="$out/Typist.app"
      rm -rf "$app"
      mkdir -p "$app/Contents/MacOS"
      cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.glmu.widget.tools.typist</string>
  <key>CFBundleName</key><string>typist</string>
  <key>CFBundleExecutable</key><string>typist</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict>
</plist>
PLIST
      compile typist "$app/Contents/MacOS/typist" "${here}/typist.swift"
      # ad-hoc 签名：与小组件一样本机自建自用
      codesign --force --sign - "$app" 2>&1 | grep -v 'replacing existing signature' | head -3 || true
      ;;
    snapshot)
      # 界面源码复制一份、只去掉入口标记（@main），入口改由 snapshot.swift 提供；界面源码本身不改
      grep -v -x '@main' "$macos/glmu_widget.swift" > "$work/glmu_widget.swift"
      if ! cmp -s <(grep -v -x '@main' "$macos/glmu_widget.swift") "$work/glmu_widget.swift"; then
        echo "界面源码的副本不对：应当只比原文件少入口标记那一行" >&2
        exit 2
      fi
      compile snapshot "$out/snapshot" -parse-as-library "$macos/glmu_model.swift" "$work/glmu_widget.swift" "${here}/snapshot.swift"
      ;;
    *)
      echo "未知目标: ${name}（可选 envcheck probe typist snapshot）" >&2
      exit 2
      ;;
  esac
done

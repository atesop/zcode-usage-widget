#!/bin/bash
# 离屏渲染：把小组件 11 种展示状态下的面板画成 PNG，并在进程内核对显示文本与 JSON（S4 在锁屏期间的替身）
# 不截屏（用不着屏幕录制权限）、不发输入、不联网、不动用户正在运行的小组件和它的偏好、日志、缓存；锁屏期间也能跑
# 面板会真的在屏幕左侧依次出现约 20 秒（离屏渲染要求视图已经布局）
# 局限：毛玻璃底与图层的圆角描边不进离屏结果（工具里手工补画），看排版与配色可以，代替不了真机观感
# 用法: bash macos/tests/tools/snapshot.sh [输出目录]      不带参数时输出到临时目录，跑完打印路径
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

OUT="${1:-}"
[ -n "${OUT}" ] || OUT="$(mktemp -d "${TMPDIR}/glmu-snapshot.XXXXXX")"
# snapshot 与小组件的源码一起编译，每次重编，保证与源码一致
build_tools snapshot || exit 2
if ! "${BIN_DIR}/snapshot" "${OUT}" "${TOOLS_DIR}/fixtures/sample.json"; then
  echo "!! 离屏渲染工具运行失败"; exit 1
fi

echo "== 核对"
check "11 种状态各有一张 PNG" "$(ls "${OUT}"/*.png 2>/dev/null | wc -l | tr -d ' ')" "11"
# 进程内核对：界面暴露给读屏软件的文字 vs JSON，期望值由 check_s4.py 按 Windows 版的规则独立复算。
# 用法: s4 <断言名称> <JSON> <可访问文本转储>
s4() {
  local output rc=0 count
  output="$("${PYTHON}" "${TOOLS_DIR}/check_s4.py" "${2}" "${3}" 2>&1)" || rc=$?
  echo "${output}" | sed 's/^/    /'
  count="$(sed -nE 's/^S4 一致：([0-9]+) 条.*/\1/p' <<< "${output}")"
  if [ "${rc}" = "0" ]; then
    ok "${1}（${count} 条文本吻合）"
  else
    bad "${1}（核对脚本退出码 ${rc}，见上）"
  fi
}
s4 "就绪状态的显示文本与样例数据一致" "${TOOLS_DIR}/fixtures/sample.json" "${OUT}/ax_primary.txt"
s4 "三个订阅都成功时的显示文本与数据一致" "${OUT}/sample.json" "${OUT}/ax_sample.txt"
# 仓库里录制的样例转储是脱机自测核对脚本的依据。界面的文字或布局改了，这里会提醒重新录制
if cmp -s "${OUT}/ax_primary.txt" "${TOOLS_DIR}/fixtures/sample_ax.txt"; then
  ok "样例状态的转储与仓库里录制的一致（fixtures/sample_ax.txt）"
else
  bad "样例状态的转储与仓库里录制的不一致：界面的文字或布局变了。确认是有意改动后重新录制——cp \"${OUT}/ax_primary.txt\" \"${TOOLS_DIR}/fixtures/sample_ax.txt\""
  diff "${TOOLS_DIR}/fixtures/sample_ax.txt" "${OUT}/ax_primary.txt" | sed 's/^/    /' | head -20
fi
summary "离屏渲染" || true
echo "图片与转储在 ${OUT}"
[ "${FAIL}" = "0" ]

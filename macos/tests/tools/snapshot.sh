#!/bin/bash
# 离屏渲染：把小组件 12 种展示状态下的面板画成 PNG，并在进程内核对显示文本与 JSON（S4 在锁屏期间的替身）
# 不截屏（用不着屏幕录制权限）、不发输入、不联网、不动用户正在运行的小组件和它的偏好、日志、缓存；锁屏期间也能跑
# 面板会真的在屏幕左侧依次出现约 20 秒（离屏渲染要求视图已经布局）
# 局限：毛玻璃底与图层的圆角描边不进离屏结果（工具里手工补画），看排版与配色可以，代替不了真机观感
# 用法: bash macos/tests/tools/snapshot.sh [输出目录]      不带参数时输出到临时目录，跑完打印路径
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

OUT="${1:-}"
[ -n "${OUT}" ] || OUT="$(mktemp -d "${TMPDIR}/glmu-snapshot.XXXXXX")"
FIXTURES="${TOOLS_DIR}/fixtures"
# snapshot 与小组件的源码一起编译，每次重编，保证与源码一致
build_tools snapshot || exit 2
# 第三个参数是带余额的样例：第 12 种状态（余额：成功 + 失败 + 占位）渲染它
if ! "${BIN_DIR}/snapshot" "${OUT}" "${FIXTURES}/sample.json" "${FIXTURES}/balances.json"; then
  echo "!! 离屏渲染工具运行失败"; exit 1
fi

echo "== 核对"
check "12 种状态各有一张 PNG" "$(ls "${OUT}"/*.png 2>/dev/null | wc -l | tr -d ' ')" "12"
# 标题行放不下的 chip 按规则不画，转储里没有它。哪几枚放不下取决于真实排版，由离屏渲染工具算（--hidden），
# 写成清单交给核对脚本；核对脚本不给清单时保持严格，缺 chip 一律算不一致
# 用法: hidden <断言名称> <JSON> <清单文件>
hidden() {
  local output rc=0
  output="$("${BIN_DIR}/snapshot" --hidden "${2}" "${3}" 2>&1)" || rc=$?
  echo "${output}" | sed 's/^/    /'
  if [ "${rc}" = "0" ]; then
    ok "${1}（清单 ${3#"${OUT}/"}）"
  else
    bad "${1}：离屏渲染工具算不出清单（退出码 ${rc}，见上）"
  fi
}
# 进程内核对：界面暴露给读屏软件的文字 vs JSON，期望值由 check_s4.py 按 Windows 版的规则独立复算。
# 用法: s4 <断言名称> <JSON> <可访问文本转储> <放不下的 chip 清单>
s4() {
  local output rc=0 count
  output="$("${PYTHON}" "${TOOLS_DIR}/check_s4.py" "${2}" "${3}" "${4}" 2>&1)" || rc=$?
  echo "${output}" | sed 's/^/    /'
  count="$(sed -nE 's/^S4 一致：([0-9]+) 条.*/\1/p' <<< "${output}")"
  if [ "${rc}" = "0" ]; then
    ok "${1}（${count} 条文本吻合）"
  else
    bad "${1}（核对脚本退出码 ${rc}，见上）"
  fi
}
hidden "样例数据的放不下清单" "${FIXTURES}/sample.json" "${OUT}/hidden_primary.txt"
hidden "三个订阅都成功的数据的放不下清单" "${OUT}/sample.json" "${OUT}/hidden_sample.txt"
hidden "带余额的样例数据的放不下清单" "${FIXTURES}/balances.json" "${OUT}/hidden_balances.txt"
hidden "九个订阅的数据的放不下清单" "${OUT}/many.json" "${OUT}/hidden_many.txt"
s4 "就绪状态的显示文本与样例数据一致" "${FIXTURES}/sample.json" "${OUT}/ax_primary.txt" "${OUT}/hidden_primary.txt"
s4 "三个订阅都成功时的显示文本与数据一致" "${OUT}/sample.json" "${OUT}/ax_sample.txt" "${OUT}/hidden_sample.txt"
s4 "带余额时的显示文本与样例数据一致" "${FIXTURES}/balances.json" "${OUT}/ax_balances.txt" "${OUT}/hidden_balances.txt"
# 九个订阅的 chip 标题行放不下：下一项测的是核对脚本的"非空清单"这一支，所以先确认清单确实不为空
if [ -n "$(sed -n '1p' "${OUT}/hidden_many.txt" 2>/dev/null | cut -f2-)" ]; then
  ok "九个订阅时确实有 chip 放不下（清单不为空）"
else
  bad "九个订阅时清单是空的：核对脚本的'非空清单'这一支没被测到"
fi
s4 "九个订阅：放不下的 chip 不算缺失，其余文本与数据一致" "${OUT}/many.json" "${OUT}/ax_many.txt" "${OUT}/hidden_many.txt"
# 仓库里录制的样例转储是脱机自测核对脚本的依据。界面的文字或布局改了，这里会提醒重新录制。
# 用法: recorded <断言名称> <这次渲染出的转储> <仓库里录制的转储>
recorded() {
  if cmp -s "${2}" "${3}"; then
    ok "${1}（${3#"${TOOLS_DIR}/"}）"
  else
    bad "${1}：界面的文字或布局变了。确认是有意改动后重新录制——cp \"${2}\" \"${3}\""
    [ -f "${3}" ] && diff "${3}" "${2}" | sed 's/^/    /' | head -20
  fi
}
recorded "样例状态的转储与仓库里录制的一致" "${OUT}/ax_primary.txt" "${FIXTURES}/sample_ax.txt"
recorded "余额状态的转储与仓库里录制的一致" "${OUT}/ax_balances.txt" "${FIXTURES}/balances_ax.txt"
summary "离屏渲染" || true
echo "图片与转储在 ${OUT}"
[ "${FAIL}" = "0" ]

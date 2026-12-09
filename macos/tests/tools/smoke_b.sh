#!/bin/bash
# 冒烟 B：需要真实输入的冒烟——拖动、点击、折叠、悬停提示、Esc、×、键盘焦点、显示文本与 JSON 核对
# 屏幕锁定期间系统不派发合成输入，所以要求已解锁；中途再锁就立刻停手
# 安全约束（由 probe 工具与 lib.sh 保证）：
#   - 注入输入前确认目标位置属于小组件，否则拒绝（防点击穿透到别的程序）
#   - Esc 只在有证据表明小组件面板持有键盘焦点时才发
#   - 结束时鼠标放回原位；测试前备份偏好、日志、缓存，结束后还原；小组件原先在运行就重新打开
# 测试前小组件如果在运行，测完帮用户重新打开
# 启动方式是后台启动（等同登录项），终端的环境变量不传进去（见 lib.sh 的 launch_app）
# 键盘焦点分两件事看：最前面的程序没变（不激活应用）；面板不是接收按键的窗口（不抢按键）。
# 系统级的焦点元素读数不可靠，所以用面板是不是接收按键的窗口来判定；"按键到底落到谁那里"的端到端核对见 focus_check.sh
# 用法: bash macos/tests/tools/smoke_b.sh
# 可选环境变量（一般只在校验"断言会不会变红"时用）：
#   SMOKE_APP=<另一个 .app>   测别的构建产物（比如故意改坏的版本）。它要放在 macos/dist/ 下与正式产物同级，
#                             否则小组件找不到查询脚本，S4 那几条会失败
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TARGET_APP="${SMOKE_APP:-${APP}}"
TAB=$'\t'

# ---------- 前置 ----------
# 先查前置条件，都满足了才建临时目录、备份：条件不满足时什么都不留
build_tools envcheck probe snapshot || exit 2
if locked; then
  echo "!! 屏幕处于锁定状态，输入类冒烟无法进行"; exit 3
fi
# "熄屏了但还没锁"的空档：这时窗口矩形是被缩小过的（见 lib.sh 的 calibrate），换算回来会差 1 像素，拖动位移这类断言
# 说明不了问题；休眠时合成输入派发不派发也没有验证过。不在这种状态下跑
if [ "$(envcheck_value display_asleep)" = "1" ]; then
  echo "!! 主显示器处于休眠状态（熄屏但没锁）：这时窗口矩形是被缩小过的，位移类的断言会差一两个像素。点亮显示器后重跑"; exit 3
fi
if [ "$(envcheck_value ax_trusted)" != "true" ]; then
  echo "!! 运行本脚本的终端没有辅助功能权限，注入输入的自检会全部拒绝（系统设置 → 隐私与安全性 → 辅助功能）"; exit 3
fi
load_screen || exit 3
if [ "${VISIBLE_H}" -lt 700 ]; then
  echo "!! 主屏可见区高度只有 ${VISIBLE_H}，放不下拖动之后展开的小组件"; exit 3
fi
if [ ! -d "${TARGET_APP}" ]; then
  echo "!! 找不到 ${TARGET_APP}，先运行 bash macos/build.sh"; exit 3
fi
init_work
backup_user_state
MOUSE0="$(run_probe mouse)"
trap 'finish_smoke "冒烟 B" $?' EXIT

# 等到数据到达（窗口高于 300）且日志出现首条查询行
query_count() { tail -n +"$(( LOGBASE + 1 ))" "${LOG}" 2>/dev/null | grep -cE '查询(成功|失败)'; }
wait_data() {
  local _ b
  for _ in $(seq 1 80); do
    b="$(bounds_of "${PID}")"
    if [ -n "${b}" ] && [ "$(field "${b}" h)" -gt 300 ] && [ "$(query_count)" -ge 1 ]; then BOUNDS="${b}"; return 0; fi
    sleep 0.5
  done
  return 1
}
# 等查询行数增加
wait_new_query() {
  local before="${1}" limit="${2:-8}" start=$(( $(date +%s) ))
  while [ $(( $(date +%s) - start )) -lt "${limit}" ]; do
    [ "$(query_count)" -gt "${before}" ] && return 0
    sleep 0.3
  done
  return 1
}
# 只数屏上的窗口：提示隐藏后窗口对象还在（变成屏外），连屏外一起数会误判成"提示没消失"
window_count() { run_probe list | grep -c 'onscreen=true .*bounds='; }
# 从可访问文本里找匹配的元素，输出其屏幕坐标中心："X,Y"
# 输出格式: 角色<TAB>x,y wxh<TAB>…；按制表符分列交给 awk（macOS 自带的 sed 不认正则里的 \t，不用它）
center_of() {  # center_of <grep -E 模式>
  run_probe text | grep -E -- "${1}" | head -1 \
    | awk -F "${TAB}" '{ split($2, g, /[ ,x]/); printf "%d,%d", g[1] + g[3] / 2, g[2] + g[4] / 2 }'
}
defaults_int() { defaults read "${DOMAIN}" "${1}" 2>/dev/null | tr -d ' '; }

# ---------- 全新首启 ----------
# 偏好域与缓存都清掉，从"第一次启动"开始测（用户的偏好、日志、缓存已由 backup_user_state 备份）
delete_domain
rm -f "${CACHE}"
launch bg "${TARGET_APP}" || exit 1
wait_data || { echo "!! 数据没有到达"; exit 1; }
echo "首启：窗口 ${BOUNDS}，元素数 $(run_probe text | sed -nE 's/^元素数: ([0-9]+).*/\1/p')"

# ---------- S4 数据一致性 ----------
echo "== S4：显示内容与 JSON 逐项核对（期望值由 Python 按 Windows 版规则独立复算）"
run_probe text > "${WORK}/ax.txt"
# 标题行放不下的 chip 按规则不画，转储里没有它。哪几枚放不下由离屏渲染工具按小组件的真实排版算出清单，
# 交给核对脚本（清单按当前源码排版；SMOKE_APP 指向别的构建时，两边排法不同的话这条会失败）。
# 不给清单时核对脚本是严格的，缺 chip 一律算不一致
hidden_list=""
if "${BIN_DIR}/snapshot" --hidden "${CACHE}" "${WORK}/hidden.txt"; then
  hidden_list="${WORK}/hidden.txt"
else
  bad "算不出放不下的 chip 清单（离屏渲染工具运行失败），下面这条按不给清单核对：有 chip 放不下时会失败"
fi
# shellcheck disable=SC2086
"${PYTHON}" "${TOOLS_DIR}/check_s4.py" "${CACHE}" "${WORK}/ax.txt" ${hidden_list:+"${hidden_list}"} \
  && ok "卡片与 chip 的文本与 JSON 一致" || bad "显示内容与 JSON 不一致（见上）"
has "标题文字在" $'\tvalue=GLM 用量$' "$(cat "${WORK}/ax.txt")"
has "关闭按钮在（读屏标签为'关闭'）" '^AXButton.*label=关闭' "$(cat "${WORK}/ax.txt")"
check "首启位置：主屏右上角" "$(field "${BOUNDS}" x)" "$(default_x "$(field "${BOUNDS}" w)")"

# ---------- S2 首击与命中 ----------
echo "== S2：命中、拖动、不抢焦点"
# 面板默认一露面就自动成为接收按键的窗口，后台启动（登录项）会把用户正在别处打的字抢过来，所以这条必须是"否"
check "后台启动后面板不是接收按键的窗口（启动不抢键盘焦点）" "$(iskey)" "否"
guard_unlocked
TITLE_X=40; TITLE_Y=28
hit="$(run_probe hit "$(( $(field "${BOUNDS}" x) + TITLE_X ))" "$(( $(field "${BOUNDS}" y) + TITLE_Y ))")"
echo "    标题文字处的可访问元素：${hit}"
has "标题文字处点下去落在小组件上（不穿透）" "pid=${PID} " "${hit}"
FRONT0="$(run_probe front)"
if [ "${FRONT0}" = "${DOMAIN}" ]; then
  doubt "后台启动后小组件自己成了最前面的程序——启动会抢一次激活，需人工确认是否可接受"
  FRONT0=""
else
  ok "后台启动后最前面的程序没变（${FRONT0}），启动不激活应用"
fi

guard_unlocked
x0="$(field "${BOUNDS}" x)"; y0="$(field "${BOUNDS}" y)"; h0="$(field "${BOUNDS}" h)"
# 向左拖 300、向下 100。默认位置贴着屏幕右缘，向右拖会把小组件拖出屏幕，后面的点击就落在屏幕外了
run_probe dragat "${TITLE_X}" "${TITLE_Y}" "$(( TITLE_X - 300 ))" "$(( TITLE_Y + 100 ))" | sed 's/^/    /'
sleep 0.8
BOUNDS="$(bounds_of "${PID}")"
check "拖动后 x 位移 -300" "$(( $(field "${BOUNDS}" x) - x0 ))" "-300"
check "拖动后 y 位移 +100" "$(( $(field "${BOUNDS}" y) - y0 ))" "100"
check "拖动不改高度" "$(field "${BOUNDS}" h)" "${h0}"
if [ "$(( $(field "${BOUNDS}" x) + $(field "${BOUNDS}" w) ))" -le "${SCREEN_W}" ] \
   && [ "$(( $(field "${BOUNDS}" y) + $(field "${BOUNDS}" h) ))" -le "${SCREEN_H}" ]; then
  ok "拖动后小组件整个在屏幕内（后面的点击不会落在屏幕外）"
else
  bad "拖动后小组件伸出了屏幕（右边缘或下边缘超出 ${SCREEN_W}×${SCREEN_H}），后面的点击会落空"
fi
sleep 0.5
check "拖动结束时已存位置 x" "$(defaults_int winX)" "$(field "${BOUNDS}" x)"
check "拖动结束时已存上边缘（AppKit 坐标）" "$(defaults_int winY)" "$(( SCREEN_H - $(field "${BOUNDS}" y) ))"
if [ -n "${FRONT0}" ]; then
  FRONT1="$(run_probe front)"
  check "拖动小组件后最前面的程序没变" "${FRONT1}" "${FRONT0}"
fi
# 拖动只是挪窗口，不该把用户正在别处打的字抢过来
check "拖动后面板不是接收按键的窗口（拖动不抢键盘焦点）" "$(iskey)" "否"

# ---------- S3 交互 ----------
echo "== S3：点标题行刷新、悬停提示、点内容区折叠、折叠态点标题展开并刷新"
guard_unlocked
n0="$(query_count)"
run_probe clickat "${TITLE_X}" "${TITLE_Y}" | sed 's/^/    /'
if wait_new_query "${n0}" 8; then ok "点标题行立即发起新查询（日志多一条）"; else bad "点标题行后 8s 内没有新查询"; fi
check "点击不挪窗口" "$(bounds_of "${PID}")" "${BOUNDS}"
if [ -n "${FRONT0}" ]; then
  check "点击小组件后最前面的程序仍没变" "$(run_probe front)" "${FRONT0}"
fi
# 点击才成为接收按键的窗口：Esc 需要它（与 Windows 版一致：点了小组件，Esc 才关得掉）
check "点标题行后面板成为接收按键的窗口（Esc 因此可用）" "$(iskey)" "是"

# chip 的文字形如 "01-w 14%"：按这个特征找它的屏幕坐标中心
wx0="$(field "${BOUNDS}" x)"; wy0="$(field "${BOUNDS}" y)"
chip="$(center_of $'\tvalue=[0-9]{2}-[A-Za-z]( .+)?$')"
if [ -n "${chip}" ]; then
  guard_unlocked
  wcount0="$(window_count)"
  run_probe hover "$(( ${chip%,*} - wx0 ))" "$(( ${chip#*,} - wy0 ))" | sed 's/^/    /'
  sleep 2.5
  wcount1="$(window_count)"
  if [ "${wcount1}" -gt "${wcount0}" ]; then
    ok "鼠标停在 chip 上出现了提示窗口（小组件名下窗口 ${wcount0} → ${wcount1}）"
    run_probe list | sed 's/^/      /'
  else
    bad "鼠标停在 chip 上没有出现提示窗口（窗口数 ${wcount0}）"
  fi
  run_probe hover "${TITLE_X}" "${TITLE_Y}" >/dev/null
  # 提示消失有一小段延迟：每半秒看一次，3 秒内消失算通过
  gone_at=""
  for t in $(seq 1 6); do
    sleep 0.5
    if [ "$(window_count)" -le "${wcount0}" ]; then gone_at=$(( t * 500 )); break; fi
  done
  if [ -n "${gone_at}" ]; then
    ok "鼠标移开后提示消失（${gone_at} 毫秒时已不在屏上）"
  else
    bad "鼠标移开 3 秒后提示仍在屏上（鼠标 $(run_probe mouse)）"
    run_probe list | sed 's/^/      /'
  fi
else
  bad "没找到 chip 元素，悬停项未测"
fi

guard_unlocked
run_probe clickat 165 70 | sed 's/^/    /'
sleep 0.8
BOUNDS="$(bounds_of "${PID}")"
check "点内容区后折叠为 58 高" "$(field "${BOUNDS}" h)" "58"
check "折叠时左上角不动：x" "$(field "${BOUNDS}" x)" "${wx0}"
check "折叠时左上角不动：y" "$(field "${BOUNDS}" y)" "${wy0}"
run_probe text > "${WORK}/ax_collapsed.txt"
if grep -q $'\tvalue=● ' "${WORK}/ax_collapsed.txt"; then bad "折叠后卡片文字仍可被读到"; else ok "折叠后内容区不再可读（只剩标题行）"; fi
has "折叠后 chip 仍在" $'\tvalue=[0-9]{2}-[A-Za-z]' "$(cat "${WORK}/ax_collapsed.txt")"
check "折叠状态已存" "$(defaults_int collapsed)" "1"

guard_unlocked
n1="$(query_count)"
run_probe clickat "${TITLE_X}" "${TITLE_Y}" | sed 's/^/    /'
sleep 0.8
BOUNDS="$(bounds_of "${PID}")"
check_gt "折叠态点标题行：展开" "$(field "${BOUNDS}" h)" "300"
check "展开时左上角不动：x" "$(field "${BOUNDS}" x)" "${wx0}"
check "展开时左上角不动：y" "$(field "${BOUNDS}" y)" "${wy0}"
if wait_new_query "${n1}" 8; then ok "折叠态点标题行同时发起新查询"; else bad "折叠态点标题行后 8s 内没有新查询"; fi
check "展开状态已存" "$(defaults_int collapsed)" "0"

# ---------- S3 Esc ----------
echo "== S3：Esc 关闭（先按住标题行挪 1pt 再松开：算点击，面板因此成为接收按键的窗口，顺带刷新一次）"
guard_unlocked
run_probe dragat "${TITLE_X}" "${TITLE_Y}" "$(( TITLE_X + 1 ))" "${TITLE_Y}" >/dev/null
sleep 0.6
if run_probe iskey > "${WORK}/iskey.txt" 2>&1; then
  ok "点过小组件后面板持有键盘焦点"
  guard_unlocked
  run_probe esc | sed 's/^/    /'
  sleep 1.5
  check "按 Esc 后进程数" "$(count_of)" "0"
else
  doubt "拿不到面板持有键盘焦点的证据，Esc 按键不能发（会落到别的程序），Esc 这一项没测"
fi

# ---------- S6 重启保持 ----------
echo "== S6：重启后保持位置与展开状态"
saved_x="$(defaults_int winX)"
saved_y="$(defaults_int winY)"
launch bg "${TARGET_APP}" || exit 1
wait_data || { echo "!! 数据没有到达"; exit 1; }
BOUNDS="$(bounds_of "${PID}")"
check "重启后 x 与关闭前一致" "$(field "${BOUNDS}" x)" "${saved_x}"
[ -n "${saved_y}" ] && check "重启后上边缘与关闭前一致" "$(( SCREEN_H - $(field "${BOUNDS}" y) ))" "${saved_y}"
check_gt "重启后是展开的数据高度" "$(field "${BOUNDS}" h)" "300"
check "重启（后台启动）后面板不是接收按键的窗口" "$(iskey)" "否"

# ---------- S3 × ----------
echo "== S3：点 × 关闭"
close_center="$(center_of '^AXButton')"
if [ -n "${close_center}" ]; then
  guard_unlocked
  run_probe clickat "$(( ${close_center%,*} - $(field "${BOUNDS}" x) ))" "$(( ${close_center#*,} - $(field "${BOUNDS}" y) ))" | sed 's/^/    /'
  sleep 1.5
  check "点 × 后进程数" "$(count_of)" "0"
else
  bad "没找到 × 按钮"
fi
exit 0

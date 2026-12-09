#!/bin/bash
# 键盘焦点核对：需要人在场时手动跑，不在常规验证之列（它会打扰正在用电脑的人，见下）。验的是：
#   ① 三种启动方式（后台启动、等同双击、直接运行可执行文件）下，小组件都不把键盘焦点从"用户正在里面打字的程序"手里抢走
#   ② 拖动标题行也不抢
#   ③ 点过标题行之后面板持有键盘焦点：按键由小组件接收，不再落到原来的程序
#   ④ Esc 关掉小组件，不会落到别的程序；关掉之后按键回到原来的程序
# 判据是按键有没有被收到：起一个普通窗口做对照（Typist.app，里面没有输入框）充当"用户程序"，发一下单独的左 Shift（对任何程序都无害），
# 看它收没收到。"最前面的程序没变"说明不了没抢按键，系统级的焦点读数也不可靠。
# 小组件一侧用 probe iskey 看面板是不是接收按键的窗口；Esc 只在它持有键盘焦点时才发（probe 自带这道自检）
# 会打扰到人：对照窗口会跳到最前面、拿走键盘焦点约 1 分钟，期间脚本会拖动、点击小组件。跑之前先打招呼。
# 合成的键鼠事件不计入键鼠空闲时长，所以空闲时长能反映"有没有真人在操作"：开跑前要求键鼠已空闲 2 秒；
# 中途有人在打字或点击，相关断言会失真（失败信息里带当时的空闲时长，据此判断要不要重跑）
# 测试前备份偏好、日志、缓存，结束后还原；小组件原先在运行就重新打开
# 用法: bash macos/tests/tools/focus_check.sh
# 可选环境变量: SMOKE_APP=<另一个 .app>（放法同 smoke_a.sh）
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TARGET_APP="${SMOKE_APP:-${APP}}"
TAPP="${BIN_DIR}/Typist.app"
TITLE_X=40; TITLE_Y=28

# ---------- 前置 ----------
# 先查前置条件，都满足了才建临时目录、备份：条件不满足时什么都不留
build_tools envcheck probe typist || exit 2
TYPE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${TAPP}/Contents/Info.plist" 2>/dev/null)"
if locked; then
  echo "!! 屏幕处于锁定状态，按键发不出去"; exit 3
fi
# "熄屏了但还没锁"的空档：这种状态下合成输入派发不派发没有验证过，不在这种状态下跑
if [ "$(envcheck_value display_asleep)" = "1" ]; then
  echo "!! 主显示器处于休眠状态（熄屏但没锁）：这种状态下按键发不发得出去没有验证过。点亮显示器后重跑"; exit 3
fi
if [ "$(envcheck_value ax_trusted)" != "true" ]; then
  echo "!! 运行本脚本的终端没有辅助功能权限，注入输入的自检会全部拒绝（系统设置 → 隐私与安全性 → 辅助功能）"; exit 3
fi
load_screen || exit 3
if [ ! -d "${TARGET_APP}" ]; then
  echo "!! 找不到 ${TARGET_APP}，先运行 bash macos/build.sh"; exit 3
fi
# 本脚本只关自己起的对照窗口（按进程号）。已经有一个在跑就先请人处理，不替人关
if [ "$(pgrep -x typist | wc -l | tr -d ' ')" != "0" ]; then
  echo "!! 已经有一个 typist 进程在运行（上次没关干净？）。请先手动关掉那个标题为“按键对照窗口”的窗口再跑"; exit 3
fi
# 等到键鼠至少空闲若干秒（最多等 limit 秒）
wait_idle() {
  local start="$(date +%s)"
  while [ $(( $(date +%s) - start )) -lt "${2}" ]; do
    awk -v x="$(idle_sec)" -v y="${1}" 'BEGIN { exit !(x >= y) }' && return 0
    sleep 0.3
  done
  return 1
}
if ! wait_idle 2 15; then
  echo "!! 键鼠一直有人在操作，现在不适合跑：对照窗口一跳出来就会抢走正在打字的人的键盘焦点"; exit 3
fi
init_work
backup_user_state
MOUSE0="$(run_probe mouse)"
trap 'finish_smoke "键盘焦点核对" $?' EXIT
delete_domain
rm -f "${CACHE}"

# ---------- 对照窗口 ----------
TYPIST_PID=""; export TYPIST_PID
TYPIST_LOG="${WORK}/typist.log"
# 对照窗口的日志行数：每收到一个按键事件一行（按一下 Shift = 按下、松开两行）
tlines() { [ -f "${TYPIST_LOG}" ] && wc -l < "${TYPIST_LOG}" | tr -d ' ' || echo 0; }
# 起对照窗口并等它记下"已启动"。180 秒后它自己退出，免得脚本中途被杀时留在桌面上
start_typist() {
  open -n "${TAPP}" --args "${TYPIST_LOG}" 180
  local _
  for _ in $(seq 1 40); do
    TYPIST_PID="$(pgrep -x typist | head -1)"
    if [ -n "${TYPIST_PID}" ] && grep -q '^已启动$' "${TYPIST_LOG}" 2>/dev/null; then return 0; fi
    sleep 0.25
  done
  echo "!! 对照窗口没起来"; return 1
}
# 把对照窗口带到最前面（它已在运行时，open 只是激活它）
front_typist() { open "${TAPP}"; sleep 1.2; }
# 发一下 Shift 并断言对照窗口收到没收得到。用法: probe_focus <标签> <收到|收不到> <断言名称>
probe_focus() {
  local before after got idle
  idle="$(idle_sec)"
  before="$(tlines)"
  run_probe shift >/dev/null
  sleep 0.6
  after="$(tlines)"
  got=$(( after - before ))
  echo "    [${1}] 最前面的程序=$(run_probe front)；面板持有键盘焦点=$(iskey)；对照窗口新收到 ${got} 行；键鼠已空闲 ${idle} 秒"
  if [ "${2}" = "收到" ]; then
    if [ "${got}" -ge 2 ]; then ok "${3}"; else bad "${3}（对照窗口只新收到 ${got} 行，按一下 Shift 应当是 2 行）"; fi
  else
    if [ "${got}" = "0" ]; then ok "${3}"; else bad "${3}（对照窗口仍收到 ${got} 行）"; fi
  fi
}

start_typist || exit 1
front_typist
probe_focus "对照窗口刚启动" 收到 "对照窗口在收按键（本次的'用户程序'）"

# ---------- ① 三种启动方式 ----------
for mode in bg open bin; do
  case "${mode}" in
    bg) label="后台启动（等同登录项）";;
    open) label="前台启动（等同在访达里双击）";;
    bin) label="直接运行可执行文件（等同从终端敲路径启动）";;
  esac
  echo "== ${label}"
  front_typist
  probe_focus "启动前" 收到 "${label}：启动前对照窗口在收按键"
  launch "${mode}" "${TARGET_APP}" || { bad "${label}：小组件窗口出现"; continue; }
  sleep 0.6
  probe_focus "面板出现后 0.6 秒" 收到 "${label}：启动后对照窗口仍收到按键（启动不抢键盘焦点）"
  check "${label}：面板不是接收按键的窗口" "$(iskey)" "否"
  check "${label}：最前面的程序没变（启动不激活应用）" "$(run_probe front)" "${TYPE_ID}"
  sleep 2.5
  probe_focus "约 3 秒后" 收到 "${label}：约 3 秒后对照窗口仍收到按键"
  quit
  sleep 1.2
  probe_focus "小组件退出后" 收到 "${label}：小组件退出后对照窗口仍收到按键"
done

# ---------- ② 拖动 ----------
echo "== 拖动标题行"
front_typist
launch bg "${TARGET_APP}" || exit 1
sleep 0.8
guard_unlocked
run_probe dragat "${TITLE_X}" "${TITLE_Y}" -200 80 | sed 's/^/    /'
sleep 1.0
probe_focus "拖动之后" 收到 "拖动标题行后对照窗口仍收到按键（拖动不抢键盘焦点）"
check "拖动后面板不是接收按键的窗口" "$(iskey)" "否"
check "拖动后最前面的程序没变" "$(run_probe front)" "${TYPE_ID}"

# ---------- ③ 点标题行 ----------
echo "== 点标题行"
guard_unlocked
run_probe clickat "${TITLE_X}" "${TITLE_Y}" | sed 's/^/    /'
sleep 1.2
check "点标题行后面板成为接收按键的窗口" "$(iskey)" "是"
probe_focus "点标题行之后" 收不到 "点标题行后对照窗口收不到按键（按键由小组件接收）"
check "点标题行后最前面的程序没变" "$(run_probe front)" "${TYPE_ID}"

# ---------- ④ Esc ----------
echo "== Esc"
guard_unlocked
esc_base="$(tlines)"
rc=0
run_probe esc > "${WORK}/esc.txt" 2>&1 || rc=$?
sed 's/^/    /' "${WORK}/esc.txt"
if [ "${rc}" = "0" ]; then
  sleep 1.5
  check "按 Esc 后进程数" "$(count_of)" "0"
  # 对照窗口只记 keyDown，Esc 的键码是 53。记下 Esc 之后它新收到的行，里面不该有 53
  if tail -n +"$(( esc_base + 1 ))" "${TYPIST_LOG}" 2>/dev/null | grep -q 'keyCode=53'; then
    bad "Esc 落到了对照窗口里"
  else
    ok "Esc 没有落到对照窗口"
  fi
  probe_focus "小组件退出后" 收到 "Esc 关掉小组件后对照窗口又收到按键"
else
  bad "Esc 没有发出：面板不持有键盘焦点时 probe 拒绝发送（见上一行的原因）"
  quit
fi
# 收尾（关对照窗口、鼠标归位、还原用户状态、原先在运行就重新打开、打印汇总）由 trap 里的 finish_smoke 做
exit 0

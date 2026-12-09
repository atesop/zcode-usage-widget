# macos/tests/tools/lib.sh —— 冒烟脚本与自测共用的变量和函数。只被 source，不单独运行
# 调用方先写 set -uo pipefail 再 source 本文件。
# 约定：本文件只定位路径、定义函数，不做有副作用的事。要临时目录、备份用户状态，由脚本显式调用
#       init_work、backup_user_state；收尾统一走 finish_smoke

# ---- 路径：都相对本文件定位，仓库挪到哪都能用 ----
# 本文件靠 BASH_SOURCE 定位自己，只能给 bash 脚本 source（zsh 里没有这个变量，会定位到别处）
if [ -z "${BASH_SOURCE[0]:-}" ]; then
  echo "!! lib.sh 只能给 bash 脚本 source：用 bash 运行调用方，不要在 zsh 里直接 source" >&2
  exit 1
fi
TOOLS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "${TOOLS_DIR}/../.." && pwd)"
APP="${MACOS_DIR}/dist/glmu-widget.app"
BIN_DIR="${MACOS_DIR}/dist/tools"
WORK="${WORK:-}"

# 包标识与可执行文件名从 Info.plist 读：偏好域跟着包标识走，进程名跟着可执行文件名走。
# 日志与缓存目录的名字是小组件代码里写死的 "glmu-widget"，目前与可执行文件名相同；改了其中一处要同步另一处。
# 先确认文件在：PlistBuddy 对不存在的文件会把一句提示打到标准输出，当不成值用
plist_value() {
  [ -f "${MACOS_DIR}/Info.plist" ] || return 1
  /usr/libexec/PlistBuddy -c "Print :${1}" "${MACOS_DIR}/Info.plist" 2>/dev/null
}
DOMAIN="$(plist_value CFBundleIdentifier)"
PROCESS_NAME="$(plist_value CFBundleExecutable)"
VERSION="$(plist_value CFBundleShortVersionString)"
LOG="${HOME}/Library/Logs/${PROCESS_NAME}.log"
CACHE_DIR="${HOME}/Library/Caches/${PROCESS_NAME}"
CACHE="${CACHE_DIR}/last.json"
if [ -z "${DOMAIN}" ] || [ -z "${PROCESS_NAME}" ]; then
  echo "!! 读不到 ${MACOS_DIR}/Info.plist 里的包标识或可执行文件名（仓库不完整？）"
fi
# 核对脚本用的 Python：只用标准库。换别的解释器时设环境变量 PYTHON
PYTHON="${PYTHON:-/usr/bin/python3}"

# 按"访达双击"的最小环境启动时要用到的几个身份变量，缺了就给系统默认值
USER="${USER:-$(id -un)}"
LOGNAME="${LOGNAME:-${USER}}"
SHELL="${SHELL:-/bin/zsh}"
TMPDIR="${TMPDIR:-/tmp}"

# ---- 计数与断言 ----
PASS=0; FAIL=0; DOUBT=0; INTERRUPTED_CASES=0
ok()   { PASS=$(( PASS + 1 )); echo "  PASS  ${1}"; }
bad()  { FAIL=$(( FAIL + 1 )); echo "  FAIL  ${1}"; }
# 存疑：断言没能分清（不算通过，也不算失败），要靠别的取证裁定
doubt() { DOUBT=$(( DOUBT + 1 )); echo "  存疑  ${1}"; }
check()    { if [ "${2}" = "${3}" ]; then ok "${1}"; else bad "${1}（期望 ${3}，实际 ${2}）"; fi; }
# 几何断言：实际值来自窗口的矩形、期望值是常量时用它（比如"宽 330""折叠后 58 高""召回后的位置"）。
# 窗口矩形是换算回来的时候（显示器休眠中，比例不是 1，见 calibrate），同一条边可能差 1 像素、宽高可能差 2，
# 所以带容差 GEO_TOLERANCE，通过的一行里写明差了多少；不换算时与 check 一样严格。
# 同一次运行里前后两次读数的比较（比如"长高时左边缘不动"）照旧用 check
GEO_TOLERANCE=2
check_geo() {
  local delta
  if [ "${2}" = "${3}" ]; then ok "${1}"; return 0; fi
  if [ "${PROBE_WIN_SCALE:-1}" != "1" ] && is_integer "${2}" && is_integer "${3}"; then
    delta=$(( ${2} - ${3} ))
    if [ "${delta}" -le "${GEO_TOLERANCE}" ] && [ "${delta}" -ge "-${GEO_TOLERANCE}" ]; then
      if [ "${delta}" -ge 0 ]; then ok "${1}（多 ${delta} 像素，在容差 ${GEO_TOLERANCE} 内：窗口矩形是换算回来的）"
      else ok "${1}（少 ${delta#-} 像素，在容差 ${GEO_TOLERANCE} 内：窗口矩形是换算回来的）"; fi
      return 0
    fi
  fi
  bad "${1}（期望 ${3}，实际 ${2}）"
  return 0
}
# 是不是整数（允许负号）：去掉开头的负号之后得是纯数字。给容差比较用，免得拿别的东西去做减法
is_integer() {
  case "${1#-}" in
    ''|*[!0-9]*) return 1;;
  esac
  return 0
}
check_gt() { if [ "${2}" -gt "${3}" ] 2>/dev/null; then ok "${1}"; else bad "${1}（期望 > ${3}，实际 ${2}）"; fi; }
check_ge() { if [ "${2}" -ge "${3}" ] 2>/dev/null; then ok "${1}"; else bad "${1}（期望 >= ${3}，实际 ${2}）"; fi; }
# 纯判断（给 if 用）。check、has、bad 只负责打印，返回值恒为 0，不能当条件
matches() { grep -qE -- "${1}" <<< "${2}"; }
has()   { if matches "${2}" "${3}"; then ok "${1}"; else bad "${1}（没有匹配 ${2}）"; fi; }
lacks() { if matches "${2}" "${3}"; then bad "${1}（不该出现 ${2}）"; else ok "${1}"; fi; }
# 按"结论|说明"的格式转给计数器
report() {
  case "${1%%|*}" in
    PASS) ok "${1#*|}";;
    FAIL) bad "${1#*|}";;
    *) doubt "${1#*|}";;
  esac
}
# 打印汇总；有失败或中断时返回 1
summary() {
  echo "== ${1} 结束：PASS ${PASS}，FAIL ${FAIL}，存疑 ${DOUBT}，中断 ${INTERRUPTED_CASES}"
  [ "${FAIL}" = "0" ] && [ "${INTERRUPTED_CASES}" = "0" ]
}

# ---- 临时目录与工具 ----
# 冒烟的日志、备份都放这里，跑完保留供查看
init_work() {
  [ -n "${WORK}" ] || WORK="$(mktemp -d "${TMPDIR}/glmu-smoke.XXXXXX")"
  INTERRUPT_MARK="${WORK}/.interrupted"
  rm -f "${INTERRUPT_MARK}"
  mkdir -p "${WORK}"
}
# 编译工具（见 build.sh）。probe 与 envcheck 很小，每次重编，保证与源码一致
build_tools() { bash "${TOOLS_DIR}/build.sh" "$@"; }
run_probe() { "${BIN_DIR}/probe" "$@"; }
# 面板是不是接收按键的窗口：输出 是/否（要用 PROBE_PID）
iskey() { run_probe iskey > /dev/null 2>&1 && echo 是 || echo 否; }
# 每次注入输入前调用：屏幕又锁了就中止（事件会落到锁屏界面上），收尾由 trap 负责
guard_unlocked() {
  if locked; then echo "!! 屏幕又锁定了，中止（不再注入输入）"; exit 3; fi
}
# 环境检查工具的输出是"键=值"每行一个；取某个键的值
envcheck_value() { "${BIN_DIR}/envcheck" 2>/dev/null | sed -n "s/^${1}=//p" | head -1; }
locked() { [ "$(envcheck_value locked)" = "1" ]; }

# 读主屏尺寸（屏幕坐标，原点在主屏左上）：SCREEN_W、SCREEN_H 是整屏的宽高；
# TOP_INSET 是可见区上缘到整屏顶部的距离（菜单栏高度）；VISIBLE_H 是可见区高度；
# VISIBLE_MAX_X 是可见区的右边缘（程序坞在左右两侧时小于屏宽）
load_screen() {
  local frame visible
  frame="$(envcheck_value screen0_frame)"
  visible="$(envcheck_value screen0_visible)"
  if [ -z "${frame}" ] || [ -z "${visible}" ]; then echo "!! 读不到主屏尺寸（环境检查工具没编出来？）"; return 1; fi
  SCREEN_W="$(field "${frame}" w)"
  SCREEN_H="$(field "${frame}" h)"
  TOP_INSET=$(( SCREEN_H - $(field "${visible}" y) - $(field "${visible}" h) ))
  VISIBLE_H="$(field "${visible}" h)"
  VISIBLE_MAX_X=$(( $(field "${visible}" x) + $(field "${visible}" w) ))
  echo "前置：主屏 ${SCREEN_W}×${SCREEN_H}，顶部留白 ${TOP_INSET}，可见区高 ${VISIBLE_H}"
}
# 默认位置（首次启动、越界召回时）：主屏可见区的右上角，边距 16（规则见 glmu_model.swift 的 defaultOrigin）。
# default_x 的参数是窗口宽度，给出窗口左边缘的横坐标；default_top 给出窗口上边缘的纵坐标
default_x() { echo $(( VISIBLE_MAX_X - ${1} - 16 )); }
default_top() { echo $(( TOP_INSET + 16 )); }

# ---- 窗口坐标标定 ----
# 窗口列表报出的窗口矩形不一定是真实的屏幕坐标：主显示器休眠并锁屏时，窗口服务器把这时新建的窗口等比缩小、居中后再报
# （2026-11-28 在 1920×1080 的屏上实测：缩到 0.9，左右各偏 96、上下各偏 54；已经在屏幕上的旧窗口不受影响）。
# 靠窗口几何下结论的冒烟在这时会把尺寸、位置整体判错。
# envcheck --calibrate 起一个边长已知的透明窗口、读回它的矩形，量出比例与偏移；导出给 probe，由 probe 把读数换算回真实坐标。
# 每次启动小组件之前做一次（见 launch）。标定只在那一刻有效：用例进行到一半显示器休眠或被唤醒，这一用例的几何断言可能失真
CALIBRATION_NOTED=""
calibrate() {
  local output line
  output="$("${BIN_DIR}/envcheck" --calibrate 2>/dev/null)"
  PROBE_WIN_SCALE="$(sed -n 's/^win_scale=//p' <<< "${output}" | head -1)"
  PROBE_WIN_DX="$(sed -n 's/^win_dx=//p' <<< "${output}" | head -1)"
  PROBE_WIN_DY="$(sed -n 's/^win_dy=//p' <<< "${output}" | head -1)"
  if [ -z "${PROBE_WIN_SCALE}" ] || [ "${PROBE_WIN_SCALE}" = "unknown" ] || [ -z "${PROBE_WIN_DX}" ] || [ -z "${PROBE_WIN_DY}" ]; then
    PROBE_WIN_SCALE=1; PROBE_WIN_DX=0; PROBE_WIN_DY=0
    line="窗口坐标标定没做成，按不缩放处理"
  else
    line="窗口坐标标定：比例 ${PROBE_WIN_SCALE}，偏移 ${PROBE_WIN_DX}、${PROBE_WIN_DY}"
    [ "${PROBE_WIN_SCALE}" != "1" ] && line="${line}（窗口列表报出的矩形被缩放过，几何读数已换算回真实坐标）"
  fi
  export PROBE_WIN_SCALE PROBE_WIN_DX PROBE_WIN_DY
  # 结论变了才再说一遍
  if [ "${line}" != "${CALIBRATION_NOTED}" ]; then echo "    ${line}"; CALIBRATION_NOTED="${line}"; fi
  return 0
}

# ---- 启动 ----
# 按访达双击的最小环境启动：没有代理变量，也没有当前 shell 的其它变量。
# 第一个参数是模式：open 等同双击；bg 等同登录项（后台启动，不带到前台）。
# 第三个参数可选，是 open 的其它选项（比如再起一个实例用的 -n）
launch_app() {
  local flag=""
  [ "${1}" = "bg" ] && flag="-g"
  env -i HOME="${HOME}" USER="${USER}" LOGNAME="${LOGNAME}" SHELL="${SHELL}" TMPDIR="${TMPDIR}" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" open ${flag} "${3:-}" "${2}"
}
# 直接运行 .app 里的可执行文件，等同从终端敲路径启动：标准输入接空，输出丢弃，不挂在当前终端上
launch_binary() {
  env -i HOME="${HOME}" USER="${USER}" LOGNAME="${LOGNAME}" SHELL="${SHELL}" TMPDIR="${TMPDIR}" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin" nohup "${1}/Contents/MacOS/${PROCESS_NAME}" </dev/null >/dev/null 2>&1 &
}
pid_of() { pgrep -x "${PROCESS_NAME}" | head -1; }
count_of() { pgrep -x "${PROCESS_NAME}" | wc -l | tr -d ' '; }
# 只按可执行文件的精确名字关小组件，不碰别的程序
quit() {
  pkill -x "${PROCESS_NAME}" 2>/dev/null
  local _
  for _ in $(seq 1 20); do
    [ "$(count_of)" = "0" ] && return 0
    sleep 0.25
  done
  echo "!! 进程退不掉"; return 1
}
# "x,y wxh" 里取一项
field() {
  local geo="${1%% *}" size="${1##* }"
  case "${2}" in
    x) echo "${geo%%,*}";; y) echo "${geo##*,}";;
    w) echo "${size%%x*}";; h) echo "${size##*x}";;
  esac
}
# 屏上主窗口的矩形 "x,y wxh"（屏幕坐标，原点在主屏左上）。提示窗口层级更高，不算。
# 取不到、而且进程已经不在了，就记中断：用标记文件，因为本函数多半在 $(...) 里被调用，改变量传不出去
bounds_of() {
  local b
  b="$(PROBE_PID="${1:-}" run_probe frame 2>/dev/null)"
  [ -z "${b}" ] && [ "$(count_of)" = "0" ] && : > "${INTERRUPT_MARK}"
  echo "${b}"
}
# 启动并等窗口出现；之后 PID、BOUNDS、LOGBASE 可用，环境变量 PROBE_PID 已指向小组件
# （probe 针对目标进程的命令都要它，所以导出，后面的 run_probe 不必每次带）
# 用法: launch                  等同双击
#       launch bg               后台启动（等同登录项）
#       launch bin              直接运行可执行文件（等同从终端敲路径启动）
#       launch <模式> <应用>     启动另一个副本（比如挪出仓库的那一份）
launch() {
  local mode="${1:-open}" target="${APP}" _ b
  [ $# -gt 1 ] && target="${2}"
  LOGBASE="$(log_lines)"
  rm -f "${INTERRUPT_MARK}"
  PID=""; export PROBE_PID=""
  calibrate
  case "${mode}" in
    open|bg) launch_app "${mode}" "${target}";;
    bin) launch_binary "${target}";;
    *) echo "!! 未知的启动方式: ${mode}"; return 2;;
  esac
  # 等窗口登记进窗口列表。轮询要密：小组件启动即查，查询快的时候零点几秒数据就到了，
  # 读得晚会错过"数据到达前"的状态（冒烟 A 的 data 用例要看它）。每轮约 0.1 秒，最多等十来秒
  for _ in $(seq 1 80); do
    PID="$(pid_of)"
    b=""; [ -n "${PID}" ] && b="$(bounds_of "${PID}")"
    if [ -n "${b}" ]; then BOUNDS="${b}"; export PROBE_PID="${PID}"; return 0; fi
    sleep 0.05
  done
  echo "!! 窗口没出现"; return 1
}

# ---- 运行日志 ----
log_lines() { [ -f "${LOG}" ] && wc -l < "${LOG}" | tr -d ' ' || echo 0; }
# 等到日志里出现匹配（带时限），把启动以来的新日志放进全局 NEWLOG
wait_log() {
  local pattern="${1}" limit="${2:-40}" start end
  start="$(date +%s)"
  while :; do
    NEWLOG="$(tail -n +"$(( LOGBASE + 1 ))" "${LOG}" 2>/dev/null)"
    if grep -qE -- "${pattern}" <<< "${NEWLOG}"; then return 0; fi
    end=$(( $(date +%s) - start ))
    [ "${end}" -ge "${limit}" ] && return 1
    sleep 0.5
  done
}
# 等到窗口高度不再等于给定值（带时限）
wait_height_change() {
  local old="${1}" limit="${2:-40}" start b
  start="$(date +%s)"
  while :; do
    b="$(bounds_of "${PID}")"
    if [ -n "${b}" ] && [ "$(field "${b}" h)" != "${old}" ]; then BOUNDS="${b}"; return 0; fi
    [ $(( $(date +%s) - start )) -ge "${limit}" ] && return 1
    sleep 0.25
  done
}
# "HHMMSS" → 当天的秒数（直接把 HHMMSS 当整数相减会把一分钟算成 100）
to_sec() { echo $(( 10#${1:0:2} * 3600 + 10#${1:2:2} * 60 + 10#${1:4:2} )); }
sec_diff() { local d=$(( $(to_sec "${2}") - $(to_sec "${1}") )); [ "${d}" -lt 0 ] && d=$(( d + 86400 )); echo "${d}"; }
# 启动以来的查询行时间列表（"HHMMSS"，每行一个）
query_times() { grep -E '查询(成功|失败)' <<< "${NEWLOG}" | awk '{print $2}' | tr -d ':'; }
# 启动以来的查询行里，有没有至少一条"全部订阅成功"的（订阅=成功数/总数，两数相等且不为 0）；有则返回 0。
# 不用正则的反向引用：自带的 grep 在多行、含中文的输入上反向引用不可靠（2026-11-28 实测），改用 awk 拆字段。
# 拆分符写单个字符的字符串，不写成 /[=/]/：awk 的正则里 [= 开头是"等价类"，会报语法错
all_succeeded() {
  awk '/查询成功 耗时=[0-9]+\.[0-9]s 订阅=/ {
         if (split($NF, parts, "=") == 2 && split(parts[2], counts, "/") == 2 && counts[1] > 0 && counts[1] == counts[2]) hit = 1
       }
       END { exit (hit ? 0 : 1) }' <<< "${NEWLOG}"
}

# ---- 自动刷新的裁定：只做算术和判断的纯函数，selftest.sh 用合成数据脱机验证 ----
# 首条之后最早的一条不早于 58 秒的查询行（没有则输出空）
# 用法: first_timed <首条 HHMMSS> <查询行时刻...>
first_timed() {
  local a="${1}" t
  shift
  for t in "${@}"; do
    [ -n "${t}" ] && [ "$(sec_diff "${a}" "${t}")" -ge 58 ] && { echo "${t}"; return 0; }
  done
  return 0
}
# 定时器那一条的结论：间隔要在 58~63 秒之间。用法: judge_timed <首条> <定时器那条，或空>
judge_timed() {
  local a="${1}" timed="${2}" gap
  if [ -z "${timed}" ]; then echo "FAIL|首条之后 75 秒内定时器没有刷新"; return 0; fi
  gap="$(sec_diff "${a}" "${timed}")"
  if [ "${gap}" -lt 58 ]; then echo "FAIL|定时器刷新来早了（间隔 ${gap}s）"
  elif [ "${gap}" -le 63 ]; then
    echo "PASS|首条之后 58~63 秒定时器刷新了一次（间隔 ${gap}s）"
  else
    echo "FAIL|定时器刷新来晚了（间隔 ${gap}s）"
  fi
}
# 首条之后 58 秒之前的查询行的结论。每一条前后 2 秒内都得有键鼠输入：
#   没有 = PASS；都有输入解释 = 存疑（用户连续动鼠标时，真的定时器提前也会被解释掉，所以不算通过）；
#   有解释不了的 = FAIL。首条自己（间隔 0 秒）不算
# 用法: judge_early <首条> <查询行时刻，空格分隔> <键鼠输入时刻，空格分隔>
judge_early() {
  local a="${1}" times="${2}" inputs="${3}" early=0 unexplained=0 near=0 i delta t d
  for t in ${times}; do
    d="$(sec_diff "${a}" "${t}")"
    [ "${d}" -le 0 ] && continue
    [ "${d}" -ge 58 ] && continue
    early=$(( early + 1 ))
    near=0
    for i in ${inputs}; do
      delta=$(( $(to_sec "${i}") - $(to_sec "${t}") )); [ "${delta}" -lt 0 ] && delta=$(( -delta ))
      [ "${delta}" -le 2 ] && near=1
    done
    [ "${near}" = "1" ] || unexplained=$(( unexplained + 1 ))
  done
  if [ "${early}" = "0" ]; then
    echo "PASS|58 秒内没有提前的查询行"
  elif [ "${unexplained}" = "0" ]; then
    echo "DOUBT|58 秒内有 ${early} 条提前的查询行，前后都有键鼠输入（很可能是手动刷新；键鼠输入时刻：${inputs:-无}）"
  else
    echo "FAIL|${unexplained} 条提前的查询行前后没有键鼠输入：定时器提前刷新了（期间键鼠输入时刻：${inputs:-无}）"
  fi
}
# 键鼠已空闲多少秒
idle_sec() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ { print $NF / 1000000000; exit }'; }

# ---- 用户状态：测试会改偏好、日志、缓存，跑之前备份，跑完还原 ----
# 删掉偏好域。defaults delete 之后会剩一个空壳文件，内容确认是空字典才删文件
delete_domain() {
  local file="${HOME}/Library/Preferences/${DOMAIN}.plist"
  defaults delete "${DOMAIN}" >/dev/null 2>&1
  if [ -e "${file}" ] && [ "$(plutil -convert json -o - "${file}" 2>/dev/null)" = "{}" ]; then rm -f "${file}"; fi
}
# 记下测试前的样子。之后 WAS_RUNNING、DOMAIN_EXISTED、LOG_EXISTED、CACHE_EXISTED、CACHE_DIR_EXISTED 可用（0 或 1）
backup_user_state() {
  STATE_DIR="${WORK}/user-state"
  mkdir -p "${STATE_DIR}"
  WAS_RUNNING=0
  [ "$(count_of)" != "0" ] && WAS_RUNNING=1
  DOMAIN_EXISTED=0
  if defaults export "${DOMAIN}" - > "${STATE_DIR}/domain.plist" 2>/dev/null && [ -s "${STATE_DIR}/domain.plist" ] \
     && [ "$(plutil -convert json -o - "${STATE_DIR}/domain.plist" 2>/dev/null)" != "{}" ]; then
    DOMAIN_EXISTED=1
  fi
  LOG_EXISTED=0
  [ -f "${LOG}" ] && { LOG_EXISTED=1; cp "${LOG}" "${STATE_DIR}/widget.log"; }
  CACHE_EXISTED=0
  [ -f "${CACHE}" ] && { CACHE_EXISTED=1; cp "${CACHE}" "${STATE_DIR}/last.json"; }
  CACHE_DIR_EXISTED=0
  [ -d "${CACHE_DIR}" ] && CACHE_DIR_EXISTED=1
  local running="没在运行" domain_state="不存在"
  [ "${WAS_RUNNING}" = "1" ] && running="正在运行，测完重新打开"
  [ "${DOMAIN_EXISTED}" = "1" ] && domain_state="有内容，已备份，测完还原"
  echo "前置：小组件${running}；偏好域${domain_state}"
}
# 还原成 backup_user_state 记下的样子。要先关掉小组件再调用，免得它退出时又把状态写回来
restore_user_state() {
  [ -n "${STATE_DIR:-}" ] || return 0
  # 偏好：先删后灌，测试留下的键不会残留；原本没有就把域删干净
  delete_domain
  if [ "${DOMAIN_EXISTED}" = "1" ]; then
    defaults import "${DOMAIN}" "${STATE_DIR}/domain.plist" >/dev/null 2>&1
  fi
  # 日志与缓存：原本有就换回备份，原本没有就删掉
  if [ "${LOG_EXISTED}" = "1" ]; then cp "${STATE_DIR}/widget.log" "${LOG}"; else rm -f "${LOG}"; fi
  if [ "${CACHE_EXISTED}" = "1" ]; then
    mkdir -p "${CACHE_DIR}" && cp "${STATE_DIR}/last.json" "${CACHE}"
  else
    rm -f "${CACHE}"
    # 缓存目录原本不存在：只剩单实例锁文件的话，把目录也删掉
    if [ "${CACHE_DIR_EXISTED}" = "0" ] && [ -d "${CACHE_DIR}" ]; then
      rm -f "${CACHE_DIR}/instance.lock"
      rmdir "${CACHE_DIR}" 2>/dev/null || true
    fi
  fi
}
# 冒烟收尾：鼠标归位 → 关小组件 → 留一份运行日志 → 还原用户状态 → 原先在运行就重新打开 → 打印汇总
# 用法: trap 'finish_smoke "冒烟 A" $?' EXIT
finish_smoke() {
  local name="${1}" status="${2:-0}"
  trap - EXIT
  if [ -n "${MOUSE0:-}" ] && [ -x "${BIN_DIR}/probe" ]; then
    run_probe move "${MOUSE0%,*}" "${MOUSE0#*,}" >/dev/null 2>&1
  fi
  # 按键对照窗口（focus_check.sh 起的）按进程号关，不按名字，免得误关别的同名程序
  [ -n "${TYPIST_PID:-}" ] && kill "${TYPIST_PID}" 2>/dev/null
  [ "$(count_of)" != "0" ] && quit
  # 冒烟 A 拷出来的独立副本：留着会被系统的启动服务登记成又一个应用，删掉
  [ -n "${WORK:-}" ] && rm -rf "${WORK}/standalone"
  if [ -n "${WORK:-}" ] && [ -f "${LOG}" ]; then cp "${LOG}" "${WORK}/widget.log" 2>/dev/null; fi
  restore_user_state
  # 原先在运行：按脚本当前的环境重新打开，与用户自己 open 的效果一致
  [ "${WAS_RUNNING:-0}" = "1" ] && open "${APP}"
  summary "${name}" || status=1
  [ -n "${WORK:-}" ] && echo "本次的日志与临时文件在 ${WORK}，小组件运行日志是其中的 widget.log"
  exit "${status}"
}

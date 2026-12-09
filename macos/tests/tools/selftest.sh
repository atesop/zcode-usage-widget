#!/bin/bash
# 脱机自测：不启动小组件、不发任何输入、不联网，只用合成数据验证三样东西——
#   ① lib.sh 里的纯函数，以及两个工具里做算术的部分：时间换算、自动刷新的裁定、断言计数（含几何断言的容差）、
#      主屏尺寸与默认位置、运行日志读取与订阅计数、窗口坐标换算（probe convert，参数取自真机实测的数据）。
#      只有"窗口坐标标定"一项例外：它会起一个边长已知的透明窗口、读回矩形再关掉，量出这台机器此刻的换算参数
#   ② 核对脚本 check_s4.py：拿仓库里录制的样例转储来核对，再故意改坏，看它报不报不一致
#   ③ 用户状态的备份与还原：用一次性的偏好域 com.glmu.widget.selftest，不碰小组件自己的偏好、日志、缓存
# 用法: bash macos/tests/tools/selftest.sh
# 断言会不会变红：把 lib.sh 里对应的函数改坏再跑一遍，应当报 FAIL
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
if [ -z "${DOMAIN}" ] || [ -z "${PROCESS_NAME}" ]; then
  echo "!! 读不到 ${MACOS_DIR}/Info.plist 里的包标识或可执行文件名，自测没法做"; exit 2
fi

CREATED_WORK=0
[ -n "${WORK}" ] || CREATED_WORK=1
init_work
# 要编两个工具：坐标换算在 probe 里，坐标标定在 envcheck 里。只编译，不启动小组件
build_tools envcheck probe || exit 2
# 一次性偏好域：正常路径下每段结束时都已删掉，这里是自测中途被杀时的兜底
SELFTEST_DOMAIN="com.glmu.widget.selftest"
cleanup_selftest() {
  defaults delete "${SELFTEST_DOMAIN}" >/dev/null 2>&1
  rm -f "${HOME}/Library/Preferences/${SELFTEST_DOMAIN}.plist"
  rm -rf "${WORK}/selftest" "${WORK}/user-state"
  [ "${CREATED_WORK}" = "1" ] && rmdir "${WORK}" 2>/dev/null
  true
}
trap cleanup_selftest EXIT

SPASS=0; SFAIL=0
# expect <名称> <期望> <实际>
expect() {
  if [ "${2}" = "${3}" ]; then
    SPASS=$(( SPASS + 1 )); echo "  PASS  ${1}"
  else
    SFAIL=$(( SFAIL + 1 )); echo "  FAIL  ${1}（期望 ${2}，实际 ${3}）"
  fi
}
# verdict <名称> <期望结论 PASS|FAIL|DOUBT> <裁定函数的输出"结论|说明">
verdict() {
  local got="${3%%|*}"
  if [ "${2}" = "${got}" ]; then
    SPASS=$(( SPASS + 1 )); echo "  PASS  ${1}（${3#*|}）"
  else
    SFAIL=$(( SFAIL + 1 )); echo "  FAIL  ${1}（期望 ${2}，实际 ${3}）"
  fi
}
# 在子壳里跑一条断言，回报"PASS FAIL 存疑"三个计数的变化
tally() ( PASS=0; FAIL=0; DOUBT=0; "${@}" >/dev/null; echo "${PASS} ${FAIL} ${DOUBT}" )
# 文件在不在
exists() { [ -e "${1}" ] && echo 在 || echo 不在; }
# 某个键还在不在偏好域里：在 = 0，不在 = 1
key_status() { local rc=0; defaults read "${DOMAIN}" "${1}" >/dev/null 2>&1 || rc=$?; echo "${rc}"; }

echo "== 时间换算（to_sec、sec_diff）"
expect "HHMMSS 换成当天的秒数" "39590" "$(to_sec 105950)"
expect "同一天的两个时刻相减" "60" "$(sec_diff 105950 110050)"
expect "跨零点算 60 秒，不是负数" "60" "$(sec_diff 235958 000058)"

echo "== 定时器那一条（judge_timed）"
verdict "正常：首条之后 59 秒刷新" PASS "$(judge_timed 100000 100059)"
verdict "正常：首条之后 60 秒刷新" PASS "$(judge_timed 100000 100100)"
verdict "跨分钟：10:59:50 → 11:00:50 算 60 秒" PASS "$(judge_timed 105950 110050)"
verdict "下限：58 秒" PASS "$(judge_timed 100000 100058)"
verdict "上限：63 秒" PASS "$(judge_timed 100000 100103)"
verdict "来晚了：64 秒" FAIL "$(judge_timed 100000 100104)"
verdict "来得太早：57 秒" FAIL "$(judge_timed 100000 100057)"
verdict "等不到：没有定时器那一条" FAIL "$(judge_timed 100000 "")"
expect "first_timed 取最早的不早于 58 秒的那条" "100059" "$(first_timed 100000 100000 100020 100040 100059 101000)"
expect "first_timed 没有则输出空" "" "$(first_timed 100000 100000 100020)"
expect "first_timed 跨零点：23:59:58 → 00:00:58" "000058" "$(first_timed 235958 235958 000058)"

echo "== 提前的查询行（judge_early）"
verdict "正常：没有提前的查询行" PASS "$(judge_early 100000 "100000 100059 " "")"
verdict "首条自己不算提前的查询行" PASS "$(judge_early 100000 "100000 100060 " "")"
verdict "定时器提前（20 秒一次），没有键鼠输入" FAIL "$(judge_early 100000 "100000 100020 100040 100059 " "")"
verdict "定时器提前，键鼠输入离得远，解释不了" FAIL "$(judge_early 100000 "100000 100020 100040 100059 " "100005 100051")"
early_info="$(judge_early 100000 "100000 100020 100040 100059 " "100005 100051")"
expect "两条提前的都解释不了：说明的其余部分" "提前的查询行前后没有键鼠输入：定时器提前刷新了（期间键鼠输入时刻：100005 100051）" "${early_info#"FAIL|2 条"}"
# bash 3.2 解析不了写在命令替换里的 case，先算进变量
early_head="不"
case "${early_info#FAIL|}" in "2 条"*) early_head="是";; esac
expect "两条提前的都解释不了：说明以条数开头" "是" "${early_head}"
verdict "点过标题行：提前的查询行前后有键鼠输入" DOUBT "$(judge_early 100000 "100000 100032 100059 " "100031")"
verdict "键鼠输入在查询行之后 2 秒内也算解释" DOUBT "$(judge_early 100000 "100000 100032 100059 " "100034")"
verdict "一条解释得了、一条解释不了：按失败算" FAIL "$(judge_early 100000 "100000 100032 100040 100059 " "100032")"
verdict "键鼠输入在 3 秒前：隔得太远，解释不了" FAIL "$(judge_early 100000 "100000 100032 100059 " "100029")"
verdict "跨零点：23:59:58 启动，3 秒后被点了一下" DOUBT "$(judge_early 235958 "235958 000001 000058 " "000000")"
verdict "跨分钟：10:59:50 启动，11:00:22 被点了一下" DOUBT "$(judge_early 105950 "105950 110022 110050 " "110021")"

echo "== 窗口矩形取值（field）"
expect "x" "1555" "$(field "1555,115 330x58" x)"
expect "y" "115" "$(field "1555,115 330x58" y)"
expect "宽" "330" "$(field "1555,115 330x58" w)"
expect "高" "58" "$(field "1555,115 330x58" h)"
expect "负的 x（记在屏幕外的位置）" "-5000" "$(field "-5000,46 330x58" x)"

echo "== 断言计数（check、has、lacks、report、summary）"
expect "check 相等记通过" "1 0 0" "$(tally check 名称 a a)"
expect "check 不等记失败" "0 1 0" "$(tally check 名称 a b)"
expect "check_gt 大于记通过" "1 0 0" "$(tally check_gt 名称 301 300)"
expect "check_gt 等于记失败" "0 1 0" "$(tally check_gt 名称 300 300)"
expect "check_gt 空值记失败，不报错" "0 1 0" "$(tally check_gt 名称 "" 300)"
expect "check_ge 等于记通过" "1 0 0" "$(tally check_ge 名称 300 300)"
expect "has 匹配到记通过" "1 0 0" "$(tally has 名称 'a+b' "xxaabb")"
expect "has 没匹配到记失败" "0 1 0" "$(tally has 名称 'a+b' "xxbb")"
expect "lacks 没出现记通过" "1 0 0" "$(tally lacks 名称 'a+b' "xxbb")"
expect "lacks 出现了记失败" "0 1 0" "$(tally lacks 名称 'a+b' "xxaabb")"
expect "report：PASS 转给计数器" "1 0 0" "$(tally report 'PASS|x')"
expect "report：FAIL 转给计数器" "0 1 0" "$(tally report 'FAIL|x')"
expect "report：DOUBT 转给计数器" "0 0 1" "$(tally report 'DOUBT|x')"
expect "report：认不出的结论记存疑" "0 0 1" "$(tally report 'WHATEVER|x')"
expect "check 失败时说明里带期望与实际" "1" "$(check 名称 a b | grep -c '期望 b，实际 a')"
expect "summary：全过时返回 0" "0" "$(PASS=1; FAIL=0; DOUBT=1; INTERRUPTED_CASES=0; summary "样例" >/dev/null; echo "${?}")"
expect "summary：有失败时返回 1" "1" "$(PASS=1; FAIL=1; DOUBT=0; INTERRUPTED_CASES=0; summary "样例" >/dev/null; echo "${?}")"
expect "summary：有中断时返回 1" "1" "$(PASS=1; FAIL=0; DOUBT=0; INTERRUPTED_CASES=1; summary "样例" >/dev/null; echo "${?}")"
idle="$(idle_sec)"
expect "键鼠空闲时长读得出来（秒）" "是" "$(matches '^[0-9]+(\.[0-9]+)?$' "${idle}" && echo 是 || echo 不)"

echo "== 主屏尺寸与默认位置（load_screen、default_x、default_top）"
# 假的环境检查工具：整屏与可见区矩形由 FAKE_FRAME、FAKE_VISIBLE 给出（AppKit 坐标，原点在左下）
FAKE_FRAME=""; FAKE_VISIBLE=""
envcheck_value() {
  case "${1}" in
    screen0_frame) echo "${FAKE_FRAME}";;
    screen0_visible) echo "${FAKE_VISIBLE}";;
  esac
}
# 一块 1920×1080 的屏，菜单栏 30
FAKE_FRAME="0,0 1920x1080"; FAKE_VISIBLE="0,90 1920x960"
load_screen >/dev/null
expect "整屏宽度" "1920" "${SCREEN_W}"
expect "整屏高度" "1080" "${SCREEN_H}"
expect "顶部留白 = 屏高 − 可见区纵坐标 − 可见区高度" "30" "${TOP_INSET}"
expect "可见区高度" "960" "${VISIBLE_H}"
expect "可见区右边缘" "1920" "${VISIBLE_MAX_X}"
expect "默认位置 x = 可见区右边缘 − 窗口宽 − 16" "1574" "$(default_x 330)"
expect "默认位置的上边缘 = 顶部留白 + 16" "46" "$(default_top)"
# 一块 1440×900 的屏，菜单栏 25
FAKE_FRAME="0,0 1440x900"; FAKE_VISIBLE="0,0 1440x875"
load_screen >/dev/null
expect "换一块屏：顶部留白 25" "25" "${TOP_INSET}"
expect "换一块屏：默认位置 x" "1094" "$(default_x 330)"
expect "换一块屏：默认位置的上边缘 41" "41" "$(default_top)"
# 程序坞在右侧：可见区右边缘比屏宽小，默认位置要避开程序坞
FAKE_FRAME="0,0 1920x1080"; FAKE_VISIBLE="0,90 1870x960"
load_screen >/dev/null
expect "程序坞在右侧：默认位置 x = 1870 − 330 − 16" "1524" "$(default_x 330)"
# 读不到整屏尺寸
FAKE_FRAME=""; FAKE_VISIBLE="0,90 1920x960"
rc=0; load_screen >/dev/null 2>&1 || rc=$?
expect "读不到整屏尺寸时返回 1" "1" "${rc}"

echo "== 运行日志（wait_log、query_times）"
MUT="${WORK}/selftest"
mkdir -p "${MUT}"
LOG="${WORK}/selftest/wait.log"
printf 'a\nb\nc\n' > "${LOG}"
LOGBASE=2; NEWLOG=""
rc=0; wait_log 'c' 2 || rc=$?
expect "只看启动之后的新日志（第 LOGBASE+1 行起）" "0|c" "${rc}|${NEWLOG}"
LOGBASE=0; rc=0; wait_log 'zzz' 1 || rc=$?
expect "等不到时到时限返回 1，新日志是启动以来的全部" "1|a b c" "${rc}|$(tr '\n' ' ' <<< "${NEWLOG}" | sed 's/ $//')"
NEWLOG=$'2026-11-28 10:59:50 查询成功 耗时=1.2s 订阅=3/3\n2026-11-28 11:00:50 查询失败 耗时=1.1s 原因=x'
expect "查询行的时刻列表（HHMMSS）" "105950 110050" "$(query_times | tr '\n' ' ' | sed 's/ $//')"

echo "== 查询行的订阅计数（all_succeeded）"
# 用法: NEWLOG=<启动以来的日志>; all_succeeded。有至少一条"订阅=成功数/总数"两数相等且不为 0 的查询成功行，返回 0
count_rc() { local rc=0; NEWLOG="${1}"; all_succeeded >/dev/null 2>&1 || rc=$?; echo "${rc}"; }
expect "全部订阅成功算成功" "0" "$(count_rc $'… 启动 版本=0.1.0\n2026-11-28 11:12:10 查询成功 耗时=0.4s 订阅=3/3')"
expect "九个订阅全部成功也算" "0" "$(count_rc '2026-11-28 11:12:10 查询成功 耗时=4.4s 订阅=9/9')"
expect "有一个订阅失败不算" "1" "$(count_rc '2026-11-28 11:12:10 查询成功 耗时=0.4s 订阅=2/3')"
expect "全部失败不算" "1" "$(count_rc '2026-11-28 11:15:00 查询成功 耗时=0.0s 订阅=0/1')"
expect "一个订阅都没有（0/0）不算" "1" "$(count_rc '2026-11-28 11:15:00 查询成功 耗时=0.0s 订阅=0/0')"
expect "计数不是两段（3/3/1）不算：格式对不上就不认" "1" "$(count_rc '2026-11-28 11:15:00 查询成功 耗时=0.0s 订阅=3/3/1')"
expect "计数不是数字（a/b）不算" "1" "$(count_rc '2026-11-28 11:15:00 查询成功 耗时=0.0s 订阅=a/b')"
expect "先失败后成功，算成功" "0" "$(count_rc $'查询成功 耗时=0.4s 订阅=2/3\n查询成功 耗时=0.3s 订阅=3/3')"
expect "没有查询成功行不算" "1" "$(count_rc $'启动 版本=0.1.0\n查询失败 耗时=0.1s 原因=x')"
expect "空日志不算" "1" "$(count_rc "")"

echo "== 窗口坐标换算（probe convert）"
# 窗口列表报出的矩形 → 真实屏幕坐标。参数是 2026-11-28 在 1920×1080 的屏上实测的：比例 0.9、偏移 96、54。
# 报出的矩形在窗口服务器那头已贴着像素取过整（左、上向下取整，右、下向上取整），输入都用当时读到的原样数值
CONVERT_ENV=(PROBE_WIN_SCALE=0.9 PROBE_WIN_DX=96 PROBE_WIN_DY=54)
expect "实测一：用户的小组件（折叠，记在 x=1555、上边缘 115）" "1555,115 330x58" "$(env "${CONVERT_ENV[@]}" "${BIN_DIR}/probe" convert '1495,157 298x53')"
expect "实测二：召回后的默认位置与折叠高度" "1574,46 330x58" "$(env "${CONVERT_ENV[@]}" "${BIN_DIR}/probe" convert '1512,95 298x53')"
expect "换算：记在 x=400、上边缘 210 的展开窗口" "400,210 330x128" "$(env "${CONVERT_ENV[@]}" "${BIN_DIR}/probe" convert '456,243 297x116')"
expect "换算：恰好落在像素上的边缘不因浮点误差多 1" "400,46 330x58" "$(env "${CONVERT_ENV[@]}" "${BIN_DIR}/probe" convert '456,95 297x53')"
expect "没设换算参数时原样输出" "1555,115 330x58" "$("${BIN_DIR}/probe" convert '1555,115 330x58')"
expect "比例为 1、偏移为 0 时原样输出" "1555,115 330x58" "$(env PROBE_WIN_SCALE=1 PROBE_WIN_DX=0 PROBE_WIN_DY=0 "${BIN_DIR}/probe" convert '1555,115 330x58')"
expect "放大一倍并偏移的换算" "50,20 100x50" "$(env PROBE_WIN_SCALE=2 PROBE_WIN_DX=10 PROBE_WIN_DY=20 "${BIN_DIR}/probe" convert '110,60 200x100')"
expect "参数不是数字时原样输出" "110,60 200x100" "$(env PROBE_WIN_SCALE=abc PROBE_WIN_DX=10 PROBE_WIN_DY=20 "${BIN_DIR}/probe" convert '110,60 200x100')"
expect "比例为 0 时原样输出（不能除以 0）" "110,60 200x100" "$(env PROBE_WIN_SCALE=0 PROBE_WIN_DX=10 PROBE_WIN_DY=20 "${BIN_DIR}/probe" convert '110,60 200x100')"
expect "参数缺一半时原样输出" "110,60 200x100" "$(env PROBE_WIN_SCALE=2 "${BIN_DIR}/probe" convert '110,60 200x100')"
expect "矩形写错了时报用法有误" "2" "$(env "${CONVERT_ENV[@]}" "${BIN_DIR}/probe" convert '1495,157' >/dev/null 2>&1; echo "${?}")"

echo "== 几何断言的容差（check_geo、is_integer）"
# 窗口矩形是换算回来的时候（比例不是 1），同一条边可能差 1 像素、宽高可能差 2，所以几何断言带容差；不换算时与 check 一样严格。
# 用法: tally_geo <比例> <实际> <期望>，回报"PASS FAIL"
tally_geo() ( PASS=0; FAIL=0; DOUBT=0; PROBE_WIN_SCALE="${1}"; check_geo 名称 "${2}" "${3}" >/dev/null; echo "${PASS} ${FAIL}" )
# 同上，但模拟"从没标定过"：换算参数在环境里根本不存在
tally_noscale() ( PASS=0; FAIL=0; DOUBT=0; unset PROBE_WIN_SCALE; check_geo 名称 "${1}" "${2}" >/dev/null; echo "${PASS} ${FAIL}" )
# 同上，但回报断言写到错误输出里的内容（应当是空的：不能拿不是整数的东西去做减法而报错）。
# 错误文件在子壳退出之后由父壳读：子壳要是被 set -u 中途打断，错误文件里会有内容
tally_geo_err() {
  ( PASS=0; FAIL=0; DOUBT=0; PROBE_WIN_SCALE="${1}"; check_geo 名称 "${2}" "${3}" >/dev/null 2>"${MUT}/tally-err.txt" )
  cat "${MUT}/tally-err.txt"
}
expect "不换算：相等记通过" "1 0" "$(tally_geo 1 330 330)"
expect "不换算：差 1 也记失败" "0 1" "$(tally_geo 1 331 330)"
expect "换算中：相等记通过" "1 0" "$(tally_geo 0.9 330 330)"
expect "换算中：宽多 1 记通过" "1 0" "$(tally_geo 0.9 331 330)"
expect "换算中：宽少 2 记通过" "1 0" "$(tally_geo 0.9 328 330)"
expect "换算中：宽多 3 记失败" "0 1" "$(tally_geo 0.9 333 330)"
expect "换算中：宽少 3 也记失败" "0 1" "$(tally_geo 0.9 327 330)"
expect "换算中：高 58 与 128 分得清（记失败）" "0 1" "$(tally_geo 0.9 128 58)"
expect "换算中：负的坐标也按容差比" "1 0" "$(tally_geo 0.9 -299 -300)"
expect "换算中：期望值不是数字时记失败，不乱比" "0 1" "$(tally_geo 0.9 330 abc)"
expect "换算中：实际值是空的时候记失败" "0 1" "$(tally_geo 0.9 "" 330)"
expect "换算中：期望值不是数字时不往错误输出里写东西" "" "$(tally_geo_err 0.9 330 abc)"
expect "换算中：期望值是带小数点的数时不往错误输出里写东西" "" "$(tally_geo_err 0.9 330 58.5)"
expect "换算中：实际值不是数字时不往错误输出里写东西" "" "$(tally_geo_err 0.9 abc 330)"
expect "换算中：实际值是带小数点的数时不往错误输出里写东西" "" "$(tally_geo_err 0.9 330.5 330)"
expect "换算中：实际值是带小数点的数时记失败" "0 1" "$(tally_geo 0.9 330.5 330)"
expect "没标定过（变量没设）时严格比较" "0 1" "$(tally_noscale 331 330)"
expect "换算中：通过的一行里写明差了多少像素" "1" "$(PROBE_WIN_SCALE=0.9; check_geo 名称 331 330 | grep -c '多 1 像素')"
expect "换算中：少 2 像素的说法" "1" "$(PROBE_WIN_SCALE=0.9; check_geo 名称 328 330 | grep -c '少 2 像素')"
expect "is_integer：整数" "是 是 是 是" "$(is_integer 330 && echo 是) $(is_integer -300 && echo 是) $(is_integer 0 && echo 是) $(is_integer -0 && echo 是)"
expect "is_integer：不是整数" "不 不 不 不 不" "$(is_integer "" || echo 不) $(is_integer abc || echo 不) $(is_integer 1-2 || echo 不) $(is_integer - || echo 不) $(is_integer 3.5 || echo 不)"

echo "== 窗口坐标标定（calibrate）"
# 起一个已知大小的透明窗口读回矩形，量出换算参数并导出。这里只验"量出来了、是个正数"；
# 量得对不对由真机冒烟核对（标定后的窗口尺寸必须是布局常量）
calibrate > "${MUT}/calibrate.txt" 2>&1
expect "标定后导出了比例" "是" "$(matches '^[0-9]+(\.[0-9]+)?$' "${PROBE_WIN_SCALE:-}" && echo 是 || echo 不)"
expect "标定后导出了横、纵偏移" "是 是" "$(matches '^-?[0-9]+(\.[0-9]+)?$' "${PROBE_WIN_DX:-}" && echo 是 || echo 不) $(matches '^-?[0-9]+(\.[0-9]+)?$' "${PROBE_WIN_DY:-}" && echo 是 || echo 不)"
expect "标定的说明里写了比例" "是" "$(matches "比例 ${PROBE_WIN_SCALE}" "$(cat "${MUT}/calibrate.txt")" && echo 是 || echo 不)"

echo "== 核对脚本（check_s4.py）"
FIXTURES="${TOOLS_DIR}/fixtures"
# 跑一次核对，返回退出码（输出丢弃）
check_rc() { local rc=0; "${PYTHON}" "${TOOLS_DIR}/check_s4.py" "${1}" "${2}" >/dev/null 2>&1 || rc=$?; echo "${rc}"; }
expect "录制的样例转储与样例数据一致：退出码 0" "0" "$(check_rc "${FIXTURES}/sample.json" "${FIXTURES}/sample_ax.txt")"
rc=0; "${PYTHON}" "${TOOLS_DIR}/check_s4.py" "${FIXTURES}/sample.json" >/dev/null 2>&1 || rc=$?
expect "参数个数不对：退出码 2" "2" "${rc}"
expect "文件不存在：退出码 2" "2" "$(check_rc "${FIXTURES}/nope.json" "")"
sed 's/剩 89%/剩 90%/' "${FIXTURES}/sample_ax.txt" > "${MUT}/number.txt"
expect "界面改了一个数：退出码 1" "1" "$(check_rc "${FIXTURES}/sample.json" "${MUT}/number.txt")"
grep -v 'value=GLM 用量' "${FIXTURES}/sample_ax.txt" > "${MUT}/missing.txt"
expect "界面少了一行：退出码 1" "1" "$(check_rc "${FIXTURES}/sample.json" "${MUT}/missing.txt")"
{ cat "${FIXTURES}/sample_ax.txt"; printf 'AXStaticText\t0,0 1x1\tvalue=多出来的\n'; } > "${MUT}/extra.txt"
expect "界面多了一行：退出码 1" "1" "$(check_rc "${FIXTURES}/sample.json" "${MUT}/extra.txt")"
: > "${MUT}/empty.txt"
expect "空转储：退出码 1" "1" "$(check_rc "${FIXTURES}/sample.json" "${MUT}/empty.txt")"
sed 's/"pct": 11,/"pct": 12,/' "${FIXTURES}/sample.json" > "${MUT}/data.json"
expect "数据改了而界面没跟上：退出码 1" "1" "$(check_rc "${MUT}/data.json" "${FIXTURES}/sample_ax.txt")"

echo "== 核对脚本（check_s4.py）：余额"
# 期望值的规则同小组件，但在脚本里独立复算（不调用小组件的代码）：占位条目不出 chip；chip 的金额两位小数；
# 余额卡片标题"API 余额"，成功条目显示余额值，占位与失败条目显示原因
expect "带余额的样例转储与样例数据一致：退出码 0" "0" "$(check_rc "${FIXTURES}/balances.json" "${FIXTURES}/balances_ax.txt")"
grep -v 'value=de ¥168.92' "${FIXTURES}/balances_ax.txt" > "${MUT}/no-balance-chip.txt"
expect "界面少了一枚余额 chip：退出码 1" "1" "$(check_rc "${FIXTURES}/balances.json" "${MUT}/no-balance-chip.txt")"
sed 's/de ¥168.92/de ¥168.93/' "${FIXTURES}/balances_ax.txt" > "${MUT}/balance-amount.txt"
expect "余额 chip 的金额改了：退出码 1" "1" "$(check_rc "${FIXTURES}/balances.json" "${MUT}/balance-amount.txt")"
{ cat "${FIXTURES}/balances_ax.txt"; printf 'AXStaticText\t0,0 1x1\tvalue=le ✗\n'; } > "${MUT}/placeholder-chip.txt"
expect "占位条目多出一枚 chip：退出码 1" "1" "$(check_rc "${FIXTURES}/balances.json" "${MUT}/placeholder-chip.txt")"
grep -v 'value=legacy  ' "${FIXTURES}/balances_ax.txt" > "${MUT}/no-placeholder-row.txt"
expect "余额卡片少一行：退出码 1" "1" "$(check_rc "${FIXTURES}/balances.json" "${MUT}/no-placeholder-row.txt")"
sed 's/"total": "168.92"/"total": "168.93"/' "${FIXTURES}/balances.json" > "${MUT}/balances.json"
expect "余额数据改了而界面没跟上：退出码 1" "1" "$(check_rc "${MUT}/balances.json" "${FIXTURES}/balances_ax.txt")"
sed 's/"balances": \[/"balances": "oops", "ignored": [/' "${FIXTURES}/balances.json" > "${MUT}/balances-not-array.json"
grep -v 'value=de ¥\|value=ai ✗\|API 余额\|value=deepseek  \|value=aicodewith  余额\|value=legacy  ' "${FIXTURES}/balances_ax.txt" > "${MUT}/no-balances.txt"
expect "balances 不是数组：当作没有余额，与不带余额的界面一致" "0" "$(check_rc "${MUT}/balances-not-array.json" "${MUT}/no-balances.txt")"
# 脚本自己的规则：直接调它的函数，免得只在"拿录制好的转储核对"时才被间接触发
# 用法: oracle <表达式>，表达式里 c 是 check_s4 模块；输出用 " / " 连接，方便与期望值逐项对照
oracle() { "${PYTHON}" -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_s4 as c; print(eval(sys.argv[2]))' "${TOOLS_DIR}" "${1}"; }
# 这条期望值里有 "$3.00"，必须用单引号：双引号里的 $3 会被当成位置参数展开
expect "金额两位小数；不是数字、nan 按 0；币种不分大小写，未收录的用代码本身" '¥12.50 / ¥0.00 / ¥0.00 / $3.00 / EUR7.00' \
  "$(oracle '" / ".join(c.balance_amount(x) for x in [{"total": "12.5", "currency": "CNY"}, {"total": "abc", "currency": "cny"}, {"total": "nan", "currency": "CNY"}, {"total": " 3 ", "currency": "USD"}, {"total": "7", "currency": "EUR"}])')"
expect "余额值文案按 JSON 原文，不补零" "¥171.9（充值 171.90 · 赠送 0）" \
  "$(oracle 'c.balance_value({"currency": "CNY", "total": "171.9", "topped_up": "171.90", "granted": "0"})')"
expect "占位条目不出 chip；失败条目出红叉 chip；卡片标题在前、三种条目各一行；缺的字段回空串" \
  "GLM 用量 / ● API 余额 / de ¥168.92 / deepseek  ¥168.92（充值  · 赠送 ） / ai ✗ / aicodewith  x / legacy  y" \
  "$(oracle '" / ".join(c.expected_values({"results": [], "balances": [{"name": "deepseek", "ok": True, "total": "168.92", "currency": "CNY"}, {"name": "aicodewith", "ok": False, "kind": "balance", "error": "x"}, {"name": "legacy", "ok": False, "kind": "placeholder", "error": "y"}]}))')"
expect "占位判定不分大小写（同 ps1 的 -eq）；成功条目不算占位" "True / False" \
  "$(oracle '" / ".join(str(c.is_placeholder(x)) for x in [{"ok": False, "kind": "Placeholder"}, {"ok": True, "kind": "placeholder"}])')"
expect "balances 里有不是对象的元素：整组当没有（同小组件的解码规则）" "0 / 0 / 0 / 1" \
  "$(oracle '" / ".join(str(len(c.balances_of(x))) for x in [{"balances": [{"name": "deepseek"}, None]}, {"balances": [{"name": "deepseek"}, "oops"]}, {"balances": [42]}, {"balances": [{"name": "deepseek"}]}])')"

echo "== 核对脚本（check_s4.py）：放不下的 chip"
# 标题行放不下的 chip 按规则不画，转储里就没有它。核对脚本自己分不出"按规则没画"和"该画没画"，
# 所以由离屏渲染工具按小组件的真实排版算出清单交给它（snapshot --hidden）。
# 清单两行：fresh 是不带"缓存"小标时藏起的 chip，stale 是带小标时藏起的，chip 文字之间用制表符分隔。
# 不给清单时保持严格：缺 chip 一律算不一致
# 用法: check_rc3 <JSON> <转储> <清单>
check_rc3() { local rc=0; "${PYTHON}" "${TOOLS_DIR}/check_s4.py" "${1}" "${2}" "${3}" >/dev/null 2>&1 || rc=$?; echo "${rc}"; }
grep -v 'value=ai ✗' "${FIXTURES}/balances_ax.txt" > "${MUT}/no-failed-chip.txt"
printf 'fresh\t\nstale\t\n' > "${MUT}/hidden-none.txt"
printf 'fresh\tai ✗\tde ¥168.92\nstale\t\n' > "${MUT}/hidden-fresh.txt"
printf 'fresh\t\nstale\tai ✗\n' > "${MUT}/hidden-stale.txt"
printf 'fresh\t× nope\nstale\t\n' > "${MUT}/hidden-unknown.txt"
printf 'fresh\t● API 余额\nstale\t\n' > "${MUT}/hidden-not-chip.txt"
{ cat "${FIXTURES}/balances_ax.txt"; printf 'AXStaticText\t60,273 24x12\tvalue=缓存\n'; } > "${MUT}/stale-badge.txt"
grep -v 'value=ai ✗' "${MUT}/stale-badge.txt" > "${MUT}/stale-badge-no-chip.txt"
grep -v 'value=legacy  ' "${MUT}/no-failed-chip.txt" > "${MUT}/no-chip-no-row.txt"
expect "不给清单：缺一枚 chip 仍然退出码 1" "1" "$(check_rc "${FIXTURES}/balances.json" "${MUT}/no-failed-chip.txt")"
expect "清单是空的：缺一枚 chip 仍然退出码 1" "1" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/no-failed-chip.txt" "${MUT}/hidden-none.txt")"
expect "缺的 chip 在 fresh 清单里、界面不带小标：退出码 0" "0" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/no-failed-chip.txt" "${MUT}/hidden-fresh.txt")"
expect "缺的 chip 只在 stale 清单里、界面不带小标：退出码 1" "1" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/no-failed-chip.txt" "${MUT}/hidden-stale.txt")"
expect "界面带着缓存小标：小标不算多出的文本" "0" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/stale-badge.txt" "${MUT}/hidden-none.txt")"
expect "界面带着缓存小标：按 stale 清单算，退出码 0" "0" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/stale-badge-no-chip.txt" "${MUT}/hidden-stale.txt")"
expect "界面带着缓存小标：fresh 清单里的不算，退出码 1" "1" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/stale-badge-no-chip.txt" "${MUT}/hidden-fresh.txt")"
expect "清单只管 chip：卡片少一行仍然退出码 1" "1" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/no-chip-no-row.txt" "${MUT}/hidden-fresh.txt")"
expect "清单里有 JSON 里没有的 chip：退出码 2" "2" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/no-failed-chip.txt" "${MUT}/hidden-unknown.txt")"
expect "清单里列的不是 chip：退出码 2" "2" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/no-failed-chip.txt" "${MUT}/hidden-not-chip.txt")"
expect "清单文件不存在：退出码 2" "2" "$(check_rc3 "${FIXTURES}/balances.json" "${MUT}/no-failed-chip.txt" "${MUT}/no-such-list.txt")"
# 文本匹配类的断言要包进 expect：直接用共用库的 has，计数进的是另一套，不影响这里的汇总和退出码
out="$("${PYTHON}" "${TOOLS_DIR}/check_s4.py" "${FIXTURES}/balances.json" "${MUT}/no-failed-chip.txt" "${MUT}/hidden-fresh.txt" 2>&1)"
expect "输出里写明按规则未显示几枚" "是" "$(matches '按规则未显示 1 枚 chip: ai ✗' "${out}" && echo 是 || echo 不)"
expect "一致的那一行仍以'S4 一致：N 条'开头，另注明未显示的 chip 数" "是" \
  "$(matches '^S4 一致：16 条文本逐项吻合（另有 1 枚 chip 按规则未显示）$' "${out}" && echo 是 || echo 不)"
# 两个订阅的 chip 文字相同（简写与百分比都一样）。清单按个数抵扣：许藏一枚，界面上就得留一枚
cat > "${MUT}/twins.json" <<'JSON'
{"queried_at": "2026-12-09 02:00:00", "results": [
  {"name": "01-alpha", "ok": true, "level": "", "rows": [{"name": "5 小时窗口", "pct": 10, "extra": "", "reset": "未知", "details": ""}], "error": ""},
  {"name": "01-aardvark", "ok": true, "level": "", "rows": [{"name": "5 小时窗口", "pct": 10, "extra": "", "reset": "未知", "details": ""}], "error": ""}]}
JSON
# 用法: twins_dump <画了几枚同文的 chip> <输出文件>
# （不用 seq 1 N：macOS 的 seq 1 0 会倒数输出两行，"画 0 枚"就成了画 2 枚）
twins_dump() {
  local drawn=0 twin
  {
    printf 'AXStaticText\t14,14 63x17\tvalue=GLM 用量\n'
    while [ "${drawn}" -lt "$1" ]; do
      printf 'AXStaticText\t83,3 30x31\tvalue=01-a 10%%\n'
      drawn=$(( drawn + 1 ))
    done
    for twin in 01-alpha 01-aardvark; do
      printf 'AXStaticText\t14,50 282x16\tvalue=● %s  〔〕\n' "${twin}"
      printf 'AXStaticText\t14,70 282x16\tvalue=5 小时窗口 10%%  · 重置 未知\n'
      printf 'AXStaticText\t14,90 282x13\tvalue= · 重置 未知\n'
    done
  } > "$2"
}
twins_dump 2 "${MUT}/twins-both.txt"
twins_dump 1 "${MUT}/twins-one.txt"
twins_dump 0 "${MUT}/twins-none.txt"
printf 'fresh\t01-a 10%%\nstale\t\n' > "${MUT}/hidden-twins.txt"
# 对照条件：三份转储里 chip 的行数确实是 2、1、0
expect "对照条件：三份同文 chip 的转储里 chip 各有 2、1、0 行" "2 1 0" \
  "$(for f in both one none; do printf '%s%s ' "$(grep -c 'value=01-a 10%' "${MUT}/twins-${f}.txt")" ""; done | sed 's/ $//')"
expect "对照条件：两枚同文 chip 都画了的转储是一致的" "0" "$(check_rc "${MUT}/twins.json" "${MUT}/twins-both.txt")"
expect "两枚同文 chip 画了一枚、清单许藏一枚：退出码 0" "0" "$(check_rc3 "${MUT}/twins.json" "${MUT}/twins-one.txt" "${MUT}/hidden-twins.txt")"
expect "两枚同文 chip 一枚都没画、清单只许藏一枚：退出码 1" "1" "$(check_rc3 "${MUT}/twins.json" "${MUT}/twins-none.txt" "${MUT}/hidden-twins.txt")"

echo "== 用户状态的备份与还原（backup_user_state、restore_user_state；用一次性偏好域 ${SELFTEST_DOMAIN}）"
# 把 lib.sh 里指向小组件自己的那几个变量改指到一次性偏好域和临时目录
DOMAIN="${SELFTEST_DOMAIN}"
LOG="${WORK}/selftest/widget.log"
CACHE_DIR="${WORK}/selftest/cache"
CACHE="${CACHE_DIR}/last.json"
STATE_DIR=""
rm -rf "${WORK}/selftest"
mkdir -p "${MUT}"

echo "-- 原本什么都没有"
backup_user_state >/dev/null
expect "记下：偏好域原本不存在" "0" "${DOMAIN_EXISTED}"
expect "记下：日志原本不存在" "0" "${LOG_EXISTED}"
expect "记下：缓存原本不存在" "0" "${CACHE_EXISTED}"
expect "记下：缓存目录原本不存在" "0" "${CACHE_DIR_EXISTED}"
# 模拟一次冒烟：留下偏好、日志、缓存
defaults write "${DOMAIN}" winX -float 400
mkdir -p "${CACHE_DIR}"
echo dirty > "${LOG}"
echo dirty > "${CACHE}"
restore_user_state
expect "还原后偏好域里没有键" "1" "$(key_status winX)"
expect "还原后偏好域的文件不在" "不在" "$(exists "${HOME}/Library/Preferences/${DOMAIN}.plist")"
expect "还原后日志不在" "不在" "$(exists "${LOG}")"
expect "还原后缓存文件不在" "不在" "$(exists "${CACHE}")"
expect "还原后缓存目录不在" "不在" "$(exists "${CACHE_DIR}")"

echo "-- 原本都有"
defaults write "${DOMAIN}" winX -float 400
defaults write "${DOMAIN}" collapsed -bool true
mkdir -p "${CACHE_DIR}"
printf 'line1\nline2\n' > "${LOG}"
printf '{"a":1}\n' > "${CACHE}"
defaults export "${DOMAIN}" - > "${MUT}/domain-before.plist"
cp "${LOG}" "${MUT}/log-expected.txt"
cp "${CACHE}" "${MUT}/cache-expected.json"
backup_user_state >/dev/null
expect "记下：偏好域原本有内容" "1" "${DOMAIN_EXISTED}"
expect "记下：日志原本在" "1" "${LOG_EXISTED}"
expect "记下：缓存原本在" "1" "${CACHE_EXISTED}"
expect "记下：缓存目录原本在" "1" "${CACHE_DIR_EXISTED}"
# 模拟一次冒烟：加键、改值、换日志、删缓存
defaults write "${DOMAIN}" queryCommand -string "sleep 40"
defaults write "${DOMAIN}" winX -float 1
printf 'dirty\n' > "${LOG}"
rm -f "${CACHE}"
restore_user_state
defaults export "${DOMAIN}" - > "${MUT}/domain-after.plist"
expect "还原后偏好域与备份逐字节一致" "一致" "$(cmp -s "${MUT}/domain-before.plist" "${MUT}/domain-after.plist" && echo 一致 || echo 不一致)"
expect "测试加的键没有残留" "1" "$(key_status queryCommand)"
expect "还原后日志与备份一致" "一致" "$(cmp -s "${MUT}/log-expected.txt" "${LOG}" && echo 一致 || echo 不一致)"
expect "还原后缓存与备份一致" "一致" "$(cmp -s "${MUT}/cache-expected.json" "${CACHE}" && echo 一致 || echo 不一致)"
expect "还原后缓存目录还在" "在" "$(exists "${CACHE_DIR}")"

echo "-- 偏好域只剩一个空壳文件"
delete_domain
defaults write "${DOMAIN}" winX -float 400
defaults delete "${DOMAIN}" >/dev/null 2>&1
backup_user_state >/dev/null
expect "空壳不算有内容" "0" "${DOMAIN_EXISTED}"
defaults write "${DOMAIN}" collapsed -bool true
restore_user_state
expect "还原后空壳文件被清掉" "不在" "$(exists "${HOME}/Library/Preferences/${DOMAIN}.plist")"

echo "== 自测结束：PASS ${SPASS}，FAIL ${SFAIL}"
[ "${SFAIL}" = "0" ]

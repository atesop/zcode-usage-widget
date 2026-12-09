#!/bin/bash
# 冒烟 A：不需要输入事件的行为冒烟——启动即查、折叠记忆、位置记忆与召回、各种失败、单实例、自动刷新、在途跳过、缓存保护
# 依据只有三样：系统窗口列表里的窗口几何、运行日志、偏好域。所以屏幕锁定时也能跑，也不需要辅助功能权限
# 其中的 data、collapsed、recall、offscreen、single、auto 用例走默认的查询命令（会联网查询，小组件平时就是这么查的）；
# 其余用例把查询命令覆盖成 sleep、echo 之类，不联网
# 测试会反复关闭、重启小组件，并临时改写它的偏好、日志、缓存：开跑前备份偏好、日志、缓存，结束后还原；
# 小组件原先在运行，测完重新打开
# 用法: bash macos/tests/tools/smoke_a.sh [用例名 ...]     不带参数 = 全部
#       用例: data collapsed recall offscreen badcmd noscript timeout single auto inflight allfail nocache_fail
#       单独跑某几个用例时，依赖缓存的那几个（collapsed、badcmd、noscript、timeout、allfail）要用现成的磁盘缓存
# 可选环境变量（一般只在校验"断言会不会变红"时用）：
#   SMOKE_APP=<另一个 .app>   测别的构建产物（比如故意改坏的版本）。它要放在 macos/dist/ 下与正式产物同级，
#                             否则小组件从 .app 所在目录向上三层找不到 glm_usage_all.py，走默认命令的用例会失败
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TARGET_APP="${SMOKE_APP:-${APP}}"

# ---------- 前置 ----------
# 先查前置条件，都满足了才建临时目录、备份：条件不满足时什么都不留
build_tools envcheck probe || exit 2
load_screen || exit 3
if [ ! -d "${TARGET_APP}" ]; then
  echo "!! 找不到 ${TARGET_APP}，先运行 bash macos/build.sh"; exit 3
fi
init_work
backup_user_state
trap 'finish_smoke "冒烟 A" $?' EXIT
# 偏好从零开始：用户自己的偏好里可能有刷新间隔、查询命令覆盖，带着它们测，结果说明不了问题
delete_domain

# 冒烟 A 都用等同双击的方式启动：默认产物，或 SMOKE_APP 指定的产物
start_widget() { launch open "${TARGET_APP}"; }

# ---------- 用例 ----------

# S1 / S8：最小环境启动，出数据后窗口长高、左上角不动
t_data() {
  echo "== data：启动即查，数据到达后长高（S1、S8 的最小环境部分）"
  quit
  # 这是"首次启动"的用例：先清掉之前用例留下的缓存
  rm -f "${CACHE}"
  start_widget || { bad "窗口出现"; return; }
  local h0 x0 y0
  h0="$(field "${BOUNDS}" h)"; x0="$(field "${BOUNDS}" x)"; y0="$(field "${BOUNDS}" y)"
  check_geo "初始宽度 330" "$(field "${BOUNDS}" w)" "330"
  if [ "${h0}" -gt 300 ]; then
    # 查询快（零点几秒）而窗口登记得慢时，第一次读到窗口数据就已经到了，"到达前"的状态这一轮观察不到。
    # 不算失败，也不算通过：记存疑，重跑一轮一般就能读到
    doubt "数据到达前的状态没观察到（窗口第一次读到时高 ${h0}，数据已经到了）：到达前的高度、数据到达后长高、长高时左上角不动，共四条这一轮没测到"
  else
    check_geo "数据到达前：标题行 + 70pt 最小内容区 = 128" "${h0}" "128"
    if wait_height_change "${h0}" 40; then
      check_gt "数据到达后长高" "$(field "${BOUNDS}" h)" "300"
      check "长高时左边缘不动" "$(field "${BOUNDS}" x)" "${x0}"
      check "长高时上边缘不动（左上角钉住）" "$(field "${BOUNDS}" y)" "${y0}"
    else
      bad "40s 内窗口没有长高"
    fi
  fi
  if wait_log '查询(成功|失败)' 5; then
    has "日志有带版本与来源的启动行" "^.{19} 启动 版本=${VERSION//./\\.} 查询脚本=.*/glm_usage_all\\.py 命令覆盖=否" "${NEWLOG}"
    has "最小环境启动：日志记代理变量=无" '代理变量=无' "${NEWLOG}"
    if all_succeeded; then
      ok "日志有查询成功行，全部订阅成功"
    else
      bad "日志里没有全部订阅成功的查询行: $(grep -E '查询(成功|失败)' <<< "${NEWLOG}" | tr '\n' ';' | cut -c1-160)"
    fi
    lacks "默认命令不是覆盖" '命令覆盖=是' "${NEWLOG}"
  else
    bad "日志里没有查询结果行: ${NEWLOG}"
  fi
  [ -s "${CACHE}" ] && ok "磁盘缓存已写入（$(wc -c < "${CACHE}" | tr -d ' ') 字节）" || bad "磁盘缓存没有写入"
}

# S6：折叠状态记忆；折叠时数据照常更新
t_collapsed() {
  echo "== collapsed：折叠记忆（S6）"
  quit
  defaults write "${DOMAIN}" collapsed -bool true
  start_widget || { bad "窗口出现"; return; }
  check_geo "记忆了折叠：启动即 58 高" "$(field "${BOUNDS}" h)" "58"
  if wait_log '查询(成功|失败)' 40; then ok "折叠时查询照常进行"; else bad "折叠时没有查询"; fi
  sleep 1
  check_geo "查询结果不改变折叠高度" "$(field "$(bounds_of "${PID}")" h)" "58"
  quit
  defaults write "${DOMAIN}" collapsed -bool false
  start_widget || { bad "窗口出现"; return; }
  sleep 1.5
  check_gt "改回展开后重启：带着缓存展开" "$(field "${BOUNDS}" h)" "300"
  if wait_log ' 启动 ' 3; then has "带缓存启动：日志记缓存=命中" '缓存=命中' "${NEWLOG}"; fi
}

# S6：位置记忆（左上角锚点）
t_recall() {
  echo "== recall：位置记忆与左上角锚点（S6）"
  quit
  # AppKit 坐标（原点在左下）：x=400、上边缘离屏幕底部 180。
  # 换算成屏幕坐标（原点在左上）：上边缘 = 顶部留白 + 180
  local want_y=$(( TOP_INSET + 180 ))
  defaults write "${DOMAIN}" winX -float 400
  defaults write "${DOMAIN}" winY -float $(( SCREEN_H - want_y ))
  start_widget || { bad "窗口出现"; return; }
  check_geo "按记忆位置摆放：x" "$(field "${BOUNDS}" x)" "400"
  check_geo "按记忆位置摆放：上边缘" "$(field "${BOUNDS}" y)" "${want_y}"
  quit
  defaults write "${DOMAIN}" collapsed -bool true
  start_widget || { bad "窗口出现"; return; }
  sleep 1
  check_geo "折叠后仍在同一位置：x" "$(field "${BOUNDS}" x)" "400"
  check_geo "折叠后左上角不动：上边缘" "$(field "${BOUNDS}" y)" "${want_y}"
  quit
  defaults delete "${DOMAIN}" collapsed 2>/dev/null
  defaults delete "${DOMAIN}" winX 2>/dev/null
  defaults delete "${DOMAIN}" winY 2>/dev/null
}

# S6：记忆位置在屏幕外 → 召回主屏右上角
t_offscreen() {
  echo "== offscreen：记忆位置在屏幕外时召回右上角（S6）"
  quit
  defaults write "${DOMAIN}" winX -float -5000
  defaults write "${DOMAIN}" winY -float 900
  start_widget || { bad "窗口出现"; return; }
  sleep 1
  check_geo "召回：x = 可见区右边缘 − 330 − 16" "$(field "${BOUNDS}" x)" "$(default_x 330)"
  check_geo "召回：上边缘 = 菜单栏下 16" "$(field "${BOUNDS}" y)" "$(default_top)"
  defaults read "${DOMAIN}" 2>/dev/null | grep -q 'winX = -5000' && bad "召回后的新位置没有存回" || ok "召回后的新位置已存回"
  quit
  defaults delete "${DOMAIN}" winX 2>/dev/null
  defaults delete "${DOMAIN}" winY 2>/dev/null
}

# S5 / 待核实 ⑧：覆盖命令起不来
t_badcmd() {
  echo "== badcmd：覆盖命令指向不存在的解释器（S5、待核实 ⑧）"
  quit
  defaults write "${DOMAIN}" queryCommand -string "/no/such/python3 /no/such/glm_usage_all.py --json"
  start_widget || { bad "窗口出现"; return; }
  if wait_log '查询失败' 20; then
    has "日志记为失败并带系统原因" '查询失败 耗时=[0-9]+\.[0-9]s 原因=查询失败: 空响应 .*No such file' "${NEWLOG}"
    has "日志记使用了覆盖" '命令覆盖=是' "${NEWLOG}"
  else
    bad "20s 内日志没有失败行"
  fi
  sleep 1
  check_gt "有缓存：失败后仍保留数据卡片" "$(field "$(bounds_of "${PID}")" h)" "300"
  quit
  defaults delete "${DOMAIN}" queryCommand 2>/dev/null
}

# 待核实 / 设计稿 §7.1：.app 被挪出仓库 → 找不到脚本，不发起查询
t_noscript() {
  echo "== noscript：.app 被挪出仓库后找不到查询脚本（设计稿 §7.1）"
  local standalone="${WORK}/standalone/$(basename "${TARGET_APP}")" h
  quit
  rm -rf "${WORK}/standalone"
  mkdir -p "${WORK}/standalone"
  cp -R "${TARGET_APP}" "${standalone}"
  # 不带任何记忆（位置、覆盖命令），只留一份缓存用于观察"有缓存"的表现
  defaults delete "${DOMAIN}" queryCommand 2>/dev/null
  defaults write "${DOMAIN}" winX -float 400
  defaults write "${DOMAIN}" winY -float 900
  launch open "${standalone}" || { bad "独立副本的窗口出现"; return; }
  if wait_log ' 启动 ' 5; then
    has "启动行记查询脚本=未找到" '查询脚本=未找到 命令覆盖=否' "${NEWLOG}"
    has "独立副本也带缓存启动" '缓存=命中' "${NEWLOG}"
  fi
  sleep 6
  NEWLOG="$(tail -n +"$(( LOGBASE + 1 ))" "${LOG}")"
  lacks "找不到脚本时不发起查询（6s 内没有查询行）" '查询(成功|失败)' "${NEWLOG}"
  h="$(field "${BOUNDS}" h)"
  # 找不到脚本且有缓存时不画橙字横幅，原因在红字提示的第一行（见 glmu_widget.swift 的渲染函数）；这里只看数据卡片还在不在
  check_gt "有缓存：数据卡片仍在（带缓存小标与红字提示）" "${h}" "300"
  quit
  rm -rf "${WORK}/standalone"
  defaults delete "${DOMAIN}" winX 2>/dev/null
  defaults delete "${DOMAIN}" winY 2>/dev/null
}

# S5：超时 25s 强杀，保留启动时载入的缓存
t_timeout() {
  echo "== timeout：查询卡住 25s 被强杀，保留缓存（S5）"
  quit
  defaults write "${DOMAIN}" queryCommand -string "sleep 30"
  start_widget || { bad "窗口出现"; return; }
  local h0 t0 t1
  sleep 1.5
  h0="$(field "$(bounds_of "${PID}")" h)"
  check_gt "启动即带缓存展开" "${h0}" "300"
  t0="$(date +%s)"
  if wait_log '查询失败' 40; then
    t1=$(( $(date +%s) - t0 ))
    has "日志记超时" '查询失败 耗时=2[5-9]\.[0-9]s 原因=查询失败: 查询超时' "${NEWLOG}"
    check_ge "等到超时行（约 24s 后）" "${t1}" "21"
  else
    bad "40s 内日志没有失败行: $(tail -n 3 "${LOG}")"
  fi
  sleep 1
  check_gt "超时后仍保留缓存数据（多出顶部橙字）" "$(field "$(bounds_of "${PID}")" h)" "300"
  quit
  defaults delete "${DOMAIN}" queryCommand 2>/dev/null
}

# S7：单实例
t_single() {
  echo "== single：重复启动时新进程退出、旧窗口提到前面（S7）"
  quit
  start_widget || { bad "窗口出现"; return; }
  local old="${PID}"
  sleep 1
  launch_app open "${TARGET_APP}" -n
  sleep 2.5
  check "再次启动后进程数仍为 1" "$(count_of)" "1"
  check "留下的是原来的那个进程" "$(pid_of)" "${old}"
  [ -n "$(bounds_of "${PID}")" ] && ok "原窗口仍在屏上" || bad "原窗口不见了"
  quit
}

# 自动刷新：默认 60 秒一次，定时器在首条查询行之后约 60 秒补一查。
# 发起查询的入口只有三个（启动、定时器、点标题行），而日志里分不出手动还是自动：用户在场时点一下
# 标题行，也会多出一条查询行。所以同时每半秒采一次键鼠空闲时长——空闲时长变小 = 这期间有真实输入。
# 结论由 lib.sh 的 judge_timed、judge_early 给出（纯函数，selftest.sh 用合成数据验证过）
t_auto() {
  echo "== auto：60 秒自动刷新"
  quit
  start_widget || { bad "窗口出现"; return; }
  if wait_log '查询(成功|失败)' 40; then
    ok "首个查询完成: $(grep -E '查询(成功|失败)' <<< "${NEWLOG}" | head -1 | sed -E 's/^[^ ]+ [^ ]+ //')"
  else
    bad "40s 内没有首个查询"; return
  fi
  local a="" times="" start end prev_idle now_idle reached
  local inputs=()
  start="$(date +%s)"; prev_idle="$(idle_sec)"
  while :; do
    sleep 0.5
    now_idle="$(idle_sec)"
    if [ -n "${now_idle}" ] && [ -n "${prev_idle}" ] && awk -v x="${now_idle}" -v y="${prev_idle}" 'BEGIN { exit !(x < y - 0.05) }'; then
      inputs+=("$(date '+%H%M%S')")
    fi
    prev_idle="${now_idle}"
    NEWLOG="$(tail -n +"$(( LOGBASE + 1 ))" "${LOG}" 2>/dev/null)"
    times="$(query_times | tr '\n' ' ')"
    [ -z "${a}" ] && a="${times%% *}"
    # 首条之后满 58 秒出现了查询行就够了；首条之后 75 秒还没有，也算等到了头
    reached=""
    if [ -n "${a}" ]; then
      [ "$(sec_diff "${a}" "$(date '+%H%M%S')")" -ge 75 ] && reached=1
      [ -n "$(first_timed "${a}" ${times})" ] && reached=1
    fi
    end=$(( $(date +%s) - start ))
    [ -n "${reached}" ] && break
    [ "${end}" -ge 95 ] && break
  done
  NEWLOG="$(tail -n +"$(( LOGBASE + 1 ))" "${LOG}" 2>/dev/null)"
  times="$(query_times | tr '\n' ' ')"
  [ -z "${a}" ] && a="${times%% *}"
  report "$(judge_timed "${a}" "$(first_timed "${a}" ${times})")"
  report "$(judge_early "${a}" "${times}" "${inputs[*]:-}")"
  check_gt "自动刷新后窗口仍是展开的数据高度" "$(field "$(bounds_of "${PID}")" h)" "300"
  quit
}

# 在途跳过：刷新间隔 5s、每次查询卡 40s（25s 超时），一分钟内只应有 2 条超时行，不会叠查询
t_inflight() {
  echo "== inflight：上一轮在途则跳过本轮"
  quit
  defaults write "${DOMAIN}" autoRefreshSec -int 5
  defaults write "${DOMAIN}" queryCommand -string "sleep 40"
  start_widget || { bad "窗口出现"; return; }
  sleep 62
  NEWLOG="$(tail -n +"$(( LOGBASE + 1 ))" "${LOG}" 2>/dev/null)"
  local n
  n="$(grep -cE '查询失败 耗时=2[5-9]\.[0-9]s 原因=查询失败: 查询超时' <<< "${NEWLOG}")"
  check "62s 内只有 2 条超时行（没有叠查询）" "${n}" "2"
  has "启动行记刷新间隔=5s" '刷新间隔=5s' "${NEWLOG}"
  quit
  defaults delete "${DOMAIN}" queryCommand 2>/dev/null
  defaults delete "${DOMAIN}" autoRefreshSec 2>/dev/null
}

# 全部订阅失败：照常显示失败卡片，但不覆盖磁盘缓存（设计稿 §6）
t_allfail() {
  echo "== allfail：全部订阅失败时照常显示、但不覆盖缓存"
  quit
  local sum0 sum1 h
  sum0="$(shasum -a 256 "${CACHE}" | cut -d' ' -f1)"
  defaults write "${DOMAIN}" queryCommand -string "echo '{\"queried_at\":\"2026-01-01 00:00:00\",\"pattern\":\"x\",\"results\":[{\"name\":\"01-x\",\"ok\":false,\"level\":\"\",\"rows\":[],\"error\":\"模拟失败\"}]}'"
  start_widget || { bad "窗口出现"; return; }
  if wait_log '查询成功 耗时=[0-9]+\.[0-9]s 订阅=0/1' 15; then ok "日志记订阅=0/1"; else bad "日志里没有 0/1 的查询行: ${NEWLOG}"; fi
  sleep 1
  sum1="$(shasum -a 256 "${CACHE}" | cut -d' ' -f1)"
  check "全部失败不覆盖磁盘缓存" "${sum1:0:16}" "${sum0:0:16}"
  h="$(field "$(bounds_of "${PID}")" h)"
  if [ "${h}" -gt 58 ] && [ "${h}" -lt 300 ]; then ok "界面换成这次的结果：一张失败卡片（高度 ${h}）"; else bad "高度异常: ${h}"; fi
  quit
  defaults delete "${DOMAIN}" queryCommand 2>/dev/null
  start_widget || { bad "窗口出现"; return; }
  sleep 1.5
  check_gt "重启后从缓存恢复数据" "$(field "${BOUNDS}" h)" "300"
  quit
}

# 没有缓存时整体失败：不产生缓存文件，窗口不缩成药丸
t_nocache_fail() {
  echo "== nocache_fail：没有缓存时整体失败"
  quit
  local moved=0 h
  if [ -f "${CACHE}" ]; then mv "${CACHE}" "${CACHE}.keep"; moved=1; fi
  defaults write "${DOMAIN}" queryCommand -string "/no/such/python3 x"
  start_widget || { bad "窗口出现"; mv -f "${CACHE}.keep" "${CACHE}" 2>/dev/null; return; }
  if wait_log '查询失败 耗时=[0-9]+\.[0-9]s 原因=查询失败: 空响应 .*No such file' 15; then ok "日志记失败原因"; else bad "15s 内没有失败行: ${NEWLOG}"; fi
  sleep 1
  h="$(field "$(bounds_of "${PID}")" h)"
  check_geo "没有数据时保持最小内容区，不缩成药丸" "${h}" "128"
  if [ -e "${CACHE}" ]; then bad "失败却写了缓存"; else ok "失败不产生缓存文件"; fi
  quit
  defaults delete "${DOMAIN}" queryCommand 2>/dev/null
  if [ "${moved}" = "1" ]; then mv -f "${CACHE}.keep" "${CACHE}"; fi
}

# ---------- 分派 ----------
names=("$@")
[ ${#names[@]} -eq 0 ] && names=(data collapsed recall offscreen badcmd noscript timeout single auto inflight allfail nocache_fail)
for name in "${names[@]}"; do
  fail_before="${FAIL}"
  case "${name}" in
    data) t_data;; collapsed) t_collapsed;; recall) t_recall;; offscreen) t_offscreen;;
    badcmd) t_badcmd;; noscript) t_noscript;; timeout) t_timeout;; single) t_single;;
    auto) t_auto;; inflight) t_inflight;; allfail) t_allfail;; nocache_fail) t_nocache_fail;;
    *) bad "未知用例: ${name}（可选 data collapsed recall offscreen badcmd noscript timeout single auto inflight allfail nocache_fail）";;
  esac
  # 用例中途小组件没了：这一用例的失败算中断（比如在场的人点了 × 或 Esc），不算产品缺陷，但必须重跑。
  # 若不是人为关闭，要查 ~/Library/Logs/DiagnosticReports 里有没有小组件的崩溃报告
  if [ -e "${INTERRUPT_MARK}" ] && [ "${FAIL}" -gt "${fail_before}" ]; then
    INTERRUPTED_CASES=$(( INTERRUPTED_CASES + 1 ))
    echo "  中断  用例 ${name} 期间小组件进程不在了，本用例的 $(( FAIL - fail_before )) 条失败改记为中断，需重跑"
    FAIL="${fail_before}"
  fi
done
# 收尾（鼠标归位、关小组件、还原用户状态、原先在运行就重新打开、打印汇总）由 trap 里的 finish_smoke 做
exit 0

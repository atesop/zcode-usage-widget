# Design

> 本文是 `docs/plans/2026-12-09-macos-balance-display-design.md` 的派生摘要。行号、实测数据与否决记录都在那份文档里；不一致时以它为准。

## Context

动机见 proposal.md。与做法有关的现状：

- macOS 小组件分两个源文件：`glmu_model.swift` 决定显示什么（不依赖 AppKit，可做断言），`glmu_widget.swift` 只负责画。`macos/build.sh`、`macos/tests/run.sh`、`macos/tests/run_integration.sh` 显式列出这两个文件
- `UsagePayload` 只解码 `queried_at / pattern / results`；查询成功不看退出码
- `ChipView` 与 `ChipInfo` 已经是"上行文字、下行文字、身份色、悬停文案"的通用结构
- 窗口宽 330pt，标题行两侧各缩进 14pt、实宽 302pt；规则是"放不下的 chip 不画"，逐枚判断
- 测试工具 `check_s4.py` 按 Windows 版的规则，用 Python 独立复算"界面应有哪些文字"，目前只认 `results`

## Goals / Non-Goals

**Goals:**

- 余额的显示规则全部落在模型层，可脱离界面做断言
- 与 Windows 版的余额 chip、卡片文字逐条一致
- 旧数据（没有 `balances`）的行为不变

**Non-Goals:**

- 不新增源文件，不拆分 `glmu_widget.swift`
- 不改数据层、日志行格式、版本号
- 不处理 Windows 侧标题行在 5 枚 chip 时的表现

## Decisions

| 决策 | 选择 | 备选与否决理由 |
|---|---|---|
| 余额规则放哪 | 模型层新增 `BalanceEntry`、`balanceChipInfo`、`balanceLines` 等；界面层只把文字与色调画出来 | 把余额并入订阅模型：卡片结构与取色规则都不同，否决 |
| 余额卡片 | 给 `CardView` 加"指定强调色与各行"的构造器，新增 `CardView.balance` 工厂；强调色固定为标题色 | 单独写一个卡片类：外壳的绘制与排版要再抄一份，不采用 |
| `balances` 解码 | 用 `try?`：缺失、`null`、不是数组都按 `[]`；条目内字段宽松解码 | 与 `results` 同样的逐条隔离：余额字段全是宽松解码，单条不会抛错，用不上；非对象元素让整个数组按 `[]`，契约里不会出现 |
| 金额 | 卡片与悬停按 JSON 原文；chip 用 `%.2f`，不是数字按 0 | 卡片也统一两位小数：终端与 Windows 都按原文，不采用 |
| 标题行容量 | 一律用紧凑间距（内边距 4、间距 3、标题后 6、× 前 2） | 维持现状：带"缓存"小标时少一枚余额 chip；加宽到 360：卡片跟着变宽；按需切换两档：间距会随数据跳变。均否决 |
| 核对脚本 | `check_s4.py` 的期望值按同一规则用 Python 复算；放不下的 chip 由离屏渲染工具按真实排版算出清单交给它（`snapshot --hidden`），清单之外保持严格 | 不改的话，冒烟 B 的显示核对遇到真实数据必红。把缺失的 chip 一律降为存疑：转储里分不出"按规则没画"与"该画没画"，不采用 |

## Risks / Trade-offs

- [标题行间距比 Windows 紧 2–4pt] → 先看离屏渲染的排版，真机观感由用户确认，不合适再调
- [录制样例随布局变化] → 重录 `fixtures/sample_ax.txt`，`snapshot.sh` 里保留比对
- [金额两位小数的舍入，在二进制精确平局上可能与 Windows 差一分] → 推断，需核实；记在设计文档 §10
- [悬停文案里"余额查询失败"出现两遍] → 与 Windows 原文一致；要改应两端一起改
- [aicodewith 限流时余额 chip 间歇显示 ✗] → 数据层的行为，悬停可看原因
- [冒烟 B 入库后没在真机跑过] → 人不在电脑前时跑一次，再依赖它的结论
- [两个余额都过千、又带着"缓存"小标时，第二枚余额 chip 放不下、不画，没有提示] → 与规范的适用条件一致（"金额不足四位整数"）；要不要加溢出提示或再留余量，用户 2026-12-09 拍板：接受现状，不加提示、不另留余量（设计文档 §11、§12）

## Migration Plan

本机自建自用：`bash macos/build.sh` 重建后重启小组件即可。回滚时还原两个源文件与测试工具后重建。升级前写下的磁盘缓存没有 `balances`，旧版本照常读取。

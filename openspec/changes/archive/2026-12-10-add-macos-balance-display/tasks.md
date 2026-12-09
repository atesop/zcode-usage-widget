# Tasks

## 1. 数据契约与派生规则（模型层，先红后绿）

- [x] 1.1 `macos/tests/test_model.swift` 新增解码断言：`balances` 缺失、为 `null`、不是数组时得 `[]` 且订阅数据照常；条目字段缺失与为 `null`；金额不是字符串。跑 `bash macos/tests/run.sh`，确认因符号不存在而编译失败（红）
- [x] 1.2 `macos/glmu_model.swift` 新增 `BalanceEntry`，`UsagePayload` 增加 `balances`（用 `try?` 解码，构造函数默认 `[]`）。跑 `bash macos/tests/run.sh`，解码断言通过，原有 236 条不变
- [x] 1.3 `test_model.swift` 新增文案断言：`currencySymbol`、`balanceValueText`、`balanceAmountText`（两位小数；不是数字、带空白、`nan` 按 0）。跑 `run.sh`，红
- [x] 1.4 模型层实现这三个函数，加正文色常量 `HEX_TEXT`。跑 `run.sh`，绿
- [x] 1.5 `test_model.swift` 新增标题行断言：`balanceChipInfo` 的成功、失败、占位（得 `nil`）、名称不足两个字符；`UsagePayload.chips` 的顺序；`statusTooltip` 追加余额行并跳过占位条目；`DisplayState.chips` 在就绪态与带快照的失败态都带余额 chip；`titleTooltip` 含余额行。身份色的期望值在测试里按同一算法复算。跑 `run.sh`，红
- [x] 1.6 模型层实现 `balanceChipInfo`、`UsagePayload.chips`，改 `statusTooltip` 与 `DisplayState.chips`。跑 `run.sh`，绿
- [x] 1.7 `test_model.swift` 新增 `balanceLines`（成功、占位、失败三种文字与色调）与带 `balances` 的缓存断言（存取不丢；全部订阅失败而余额成功时不覆盖缓存）；跑 `run.sh` 红，实现 `balanceLines` 后绿
- [x] 1.8 见过红：把 `balanceChipInfo` 的上行改成取三个字符，跑 `run.sh`，对应断言 FAIL；改回后 PASS

## 2. 界面：余额卡片与标题行

- [x] 2.1 `macos/tests/test_widget.swift` 新增"余额"场景（样例是 2 个订阅，加成功、失败、占位各一个余额条目）：断言数据块数 3、余额卡片的标题与各行文字及颜色、可见 chip 4 枚与顺序、余额 chip 的悬停文案、整体悬停含余额行、折叠后余额 chip 仍在。给主场景加"不画余额卡片"。跑 `bash macos/tests/run_integration.sh`，新断言因卡片不在而 FAIL（红）。（实际：模型层先实现，chip 相关断言在改界面之前已经通过，红的是卡片相关的 12 条）
- [x] 2.2 `macos/glmu_widget.swift`：`CardView` 拆出指定构造器 `init(accentHex:rows:)`，原 `init(_ profile:)` 改为便捷构造器；新增 `CardView.balance(_:)`；`WidgetController.dataBlocks(for:)` 在订阅卡片之后追加余额卡片；`Palette.text` 改用 `HEX_TEXT`。跑 `run_integration.sh`，卡片与 chip 的断言通过，原有 49 项不变。（另加：模型层补标题色常量 `HEX_ACCENT`，余额卡片的强调色与 `Palette.accent` 都用它）
- [x] 2.3 `test_widget.swift` 新增标题行容量场景：2 个订阅（百分比 100%）加 2 个余额，带"缓存"小标时 4 枚全可见；只画放得下的；可见的 chip 都不压到 × 上。跑 `run_integration.sh`，改间距之前"4 枚全可见"FAIL（红）。（实际：放不下的样例用 4 个订阅加 2 个余额。原定的 3 个订阅加 2 个余额在紧凑间距下不带小标时只差 3pt，拿来断言会擦边；4 个订阅时第 5 枚余 16pt、第 6 枚差 27pt）
- [x] 2.4 `glmu_widget.swift` 标题行改为紧凑间距：`ChipView.paddingX` 4、`chipSpacing` 3、`statusGap` 6、新增 `closeGap` 2（替换 `layout` 里的 `closeX - 6`），注释写明与 ps1 的差异和原因。跑 `run_integration.sh`，全部通过

## 3. 测试工具

- [x] 3.1 `macos/tests/tools/check_s4.py`：期望值补上余额（占位条目不出 chip、chip 文字、卡片标题与各行、金额两位小数），带类型注解与中文注释。用 `fixtures/sample.json` 与 `fixtures/sample_ax.txt` 跑一次，仍退出码 0。（实际排在 3.2 之后做：先有带余额的转储，核对脚本对它退出码 1，补上规则后退出码 0）
- [x] 3.2 新增 `macos/tests/tools/fixtures/balances.json`（2 个订阅，加成功、失败、占位三个余额条目）；`snapshot.swift` 接受可选的第三个参数，在第 12 种状态渲染它并转储 `ax_balances.txt`；`snapshot.sh` 把状态数改为 12 并核对第 12 张
- [x] 3.3 跑 `bash macos/tests/tools/snapshot.sh`：第 12 张的核对通过。逐行看过 `ax_balances.txt` 与 `ax_primary.txt` 后，分别录制为 `fixtures/balances_ax.txt` 与重录的 `fixtures/sample_ax.txt`；再跑一次 `snapshot.sh`，全部 PASS
- [x] 3.4 `macos/tests/tools/selftest.sh`：用新样例跑核对脚本，加四种改坏（少一枚余额 chip、金额改了、占位条目多出一枚 chip、余额卡片少一行）。跑 `bash macos/tests/tools/selftest.sh`，新断言 PASS，没有 FAIL

## 4. 文档

- [x] 4.1 `README.md` 的 macOS 章节：补余额 chip、余额卡片、悬停文案、金额显示规则、标题行间距的说明，把"逐条对齐"的表述改成与事实一致
- [x] 4.2 `docs/macos-floating-widget-guide.md` §1.2："要改的"条目补上余额相关的类型与函数
- [x] 4.3 `macos/tests/tools/README.md`：状态数、样例说明、基线数字

## 5. 整体核对

- [x] 5.1 四套离线验证在同一份代码上重跑并记下数字：`bash macos/tests/run.sh`、`bash macos/tests/run_integration.sh`、`bash macos/tests/tools/selftest.sh`、`bash macos/tests/tools/snapshot.sh`。（2026-12-09 22:12：断言 314 条，集成测试 103 项，脱机自测 148 条，离屏渲染 6 项，全部失败 0。代码评审后修了一轮，23:03 在定稿的代码上重跑：断言 319 条，集成测试 112 项，脱机自测 167 条，离屏渲染 12 项，全部失败 0）
- [x] 5.2 备份现有的 `macos/dist/glmu-widget.app` 后跑 `bash macos/build.sh` 重建；重启小组件，看日志有新的"查询成功"行，用 `probe text` 读可访问文本：标题行有余额 chip、展开区有"API 余额"卡片；用 `check_s4.py` 对真实的 `last.json` 与可访问文本核对，退出码 0。（实际：动手时小组件已经不在运行——21:11:42 正常退出，走的是它自己的关闭流程，即有人点了 × 或按了 Esc；所以是启动新构建而不是重启。启动后查询成功，24 条文本核对一致，之后每分钟自动刷新正常。评审修复后又重建并重启了一次（22:54，窗口位置不变），带清单的核对 24 条文本吻合）
- [x] 5.3 `openspec validate add-macos-balance-display --strict --no-interactive` 通过；对照 `specs/glmu/spec.md` 的增量逐条核对实现。（10 个场景都对上了实现与测试；实现中发现增量有两处措辞与实际不符，已订正，见设计稿修订历史）

## 6. 代码评审后的修复

- [x] 6.1 `TitleRowView.stringForToolTip` 只看画出来的 chip（原先隐藏的 chip 留着 `(0,0)` 起的旧位置，宽的那枚会在 chip 之间的空隙上抢答）。集成测试先加"跳过"场景——3 个订阅加 3 个余额，宽的第 5 枚被跳过、窄的第 6 枚照常画出，并在前两枚 chip 之间的空隙上问悬停提示——跑 `run_integration.sh`，该断言 FAIL（红）；加上条件后通过
- [x] 6.2 占位判定不分大小写，同 ps1 的 `-eq`。纯逻辑断言先红后绿；`check_s4.py` 的 `is_placeholder` 同步
- [x] 6.3 核对脚本认得"按规则未显示"的 chip。`snapshot --hidden <JSON> <清单>` 把标题行单独排版，算出不带、带"缓存"小标时各藏起哪些 chip；`check_s4.py` 多一个可选的清单参数，清单之外保持严格，清单与 JSON 对不上时退出码 2，"缓存"小标不再算多出的文本。`snapshot.sh` 的四份核对都带清单，九个订阅那份清单非空，测的是非空清单；离屏渲染工具内自检"单独排版与真实面板一致"。`smoke_b.sh` 的显示核对先算清单。`selftest.sh` 加一组断言，并对核对脚本做四处改坏检查，都有断言变红
- [x] 6.4 集成测试：三行只打印余量的断言改为不计入通过数的信息行；加两条有确定依据的间距断言（第一枚 chip 与小标或标题之间 6pt）；chip 颜色断言改取实际画的富文本，为此 `ChipView` 的两行富文本不设私有。颜色断言做过一处改坏检查，变红
- [x] 6.5 文档：提案里"放不下时尾部不画"改为"逐枚判断"；README 补上"两个余额都过千时带小标会少画一枚余额 chip"；设计稿升到 v3（修订历史记了改动）；测试工具的说明同步

## Workflow follow-up

- 提交方式（用户 2026-12-09 拍板）：先把存量基线（移植前的 11-28 产物）提交到 `main`，再开分支提交本次移植
- 提交之后归档本变更：delta 合并进 `openspec/specs/glmu/spec.md`，同步 `openspec/specs/glmu/design.md`
- 人不在电脑前时跑 `smoke_a.sh` 与 `smoke_b.sh`，结果记入设计文档 §10。冒烟 B 的显示核对多了一步"先算放不下的 chip 清单"，这两步已在真实小组件上手动跑过，整个脚本仍待跑
- 已定（用户 2026-12-09 拍板，接受现状）：两个余额都过千、又带着"缓存"小标时，第二枚余额 chip 放不下、不画，界面上没有提示。不加溢出提示，也不再留余量（设计稿 §11、§12）
- 挂账，不在本次范围：
  - 金额解析在 6 种非常规形态上 Mac 与核对脚本的结果不同（尾部换行、`1_000`、十六进制、全角数字等），数据层不会产生；要收严就两端同时改成只认普通十进制
  - `balances` 数组里混入不是对象的元素时整组丢弃，没有改成逐条隔离（评审提过，维持设计时的取舍，见变更内 `design.md`）
  - 两个源文件、`check_s4.py`、`Palette.name` 等处存量注释里的 ps1 行号在 ps1 改动后整体漂移（第 9 行之后 +1，`Add-BalanceBlock` 之后 +66）
  - `docs/macos-floating-widget-guide.md` §1 与 §1.1 的行数、测试条数是 2026-11-28 的数，这次只按任务改了 §1.2，没有更新
  - Windows 版标题行在 chip 更多时怎么表现，没有对照（本机没有 pwsh）
  - 悬停文案里"余额查询失败"出现两遍，是 ps1 的原文，要改应两端一起改

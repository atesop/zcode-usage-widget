# Proposal

## Why

`glm_usage_all.py --json` 自 2026-12-09 起带 `balances` 数组，Windows 小组件已据此显示状态栏余额 chip 与"API 余额"卡片。macOS 小组件忽略这个字段，两版行为不再对齐。本次把同样的余额展示移植到 macOS 小组件，规则逐条对齐 `windows/glmu_widget.ps1`，数据层不动。

## What Changes

- macOS 小组件解码 `balances`。这是增量字段：缺失、为 `null`、不是数组时按没有处理，不影响订阅数据
- 标题行在订阅 chip 之后追加余额 chip。成功条目上行是服务商名的前两个字符，下行是 `{币种符号}{总额}`（两位小数）；真实请求失败的条目下行是红 `✗`；占位条目（`kind=placeholder`，仅旧数据有）与没有 `balances` 的旧 JSON 不追加
- 展开区在订阅卡片之后追加"API 余额"卡片：成功行写余额值，占位行暗色，失败行红字；没有条目时不画
- chip 的悬停文案与标题行的整体悬停文案追加余额行
- macOS 标题行间距压缩：chip 内边距 6→4、间距 5→3、标题后间距 10→6、× 前留白 6→2。压缩后 2 订阅 + 2 余额在带"缓存"小标时也能同屏；"放不下的 chip 不画"保留为兜底
- 测试与工具同步：纯逻辑断言、进程内集成测试、核对脚本 `check_s4.py` 的期望值补余额并认得"按规则未显示"的 chip（清单由离屏渲染工具按真实排版算出）、离屏渲染加一种状态并重录样例
- README 的 macOS 章节与制作指南同步

不做：Python 与 Windows 侧、日志行格式、拆分 `glmu_widget.swift`、版本号。

## Capabilities

### New Capabilities

无。

### Modified Capabilities

- `glmu`
  - "悬浮小组件展示余额"与"状态栏余额摘要"两条要求的适用范围，由 Windows 小组件扩为 Windows 与 macOS 小组件，场景补上 macOS 版的同一行为
  - 新增要求"macOS 标题行容量"：常见组合下订阅 chip 与余额 chip 同屏可见，放不下的 chip 不画出来（逐枚判断），且不压到关闭按钮

## Impact

- 代码：`macos/glmu_model.swift`（数据契约、派生规则、标题行 chip 与悬停文案）、`macos/glmu_widget.swift`（余额卡片、标题行间距、内容区装配）
- 测试与工具：`macos/tests/test_model.swift`、`macos/tests/test_widget.swift`、`macos/tests/tools/check_s4.py`、`snapshot.swift`、`snapshot.sh`、`selftest.sh`、`smoke_b.sh`、`fixtures/`
- 文档：`README.md`、`docs/macos-floating-widget-guide.md`、`macos/tests/tools/README.md`
- 不变：`--json` 契约、Python 脚本、Windows 小组件、`macos/build.sh`、`macos/Info.plist`
- 兼容性：没有 `balances` 的旧 JSON 与升级前写下的磁盘缓存照常显示，只是不出现余额 chip 与卡片
- 设计文档：`docs/plans/2026-12-09-macos-balance-display-design.md`（本变更从它派生，不一致时以它为准）

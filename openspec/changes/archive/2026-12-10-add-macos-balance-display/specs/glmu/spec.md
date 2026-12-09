# Spec Delta: glmu

## MODIFIED Requirements

### Requirement: 悬浮小组件展示余额
悬浮小组件（Windows 与 macOS，均消费 `--json`）SHALL 在用量内容之后渲染余额分区，并对缺省字段安全降级；`balances` 字段异常 SHALL NOT 影响用量区的渲染。

#### Scenario: widget 渲染余额条目
- **WHEN** `--json` payload 含 `balances` 数组
- **THEN** widget 在用量区之后展示"API 余额"标题与逐条目（余额值、占位文案或失败文案），两个平台的文字相同

#### Scenario: widget 兼容旧 JSON
- **WHEN** `--json` payload 不含 `balances` 字段
- **THEN** widget 正常渲染用量区，不报错、不显示空余额区

#### Scenario: balances 字段异常
- **WHEN** `balances` 为 `null` 或不是数组
- **THEN** widget 当作没有余额数据，用量区照常渲染

#### Scenario: macOS 小组件渲染余额分区
- **WHEN** macOS 小组件收到带 `balances` 的 payload
- **THEN** 展开区在订阅卡片之后出现"API 余额"卡片，卡片用标题的强调色；成功条目为 `{名称}  {币种符号}{总额}（充值 {充值额} · 赠送 {赠送额}）`（金额按 JSON 原文，正文色），占位条目以暗色展示原因，失败条目以红字展示原因

### Requirement: 状态栏余额摘要
悬浮小组件（Windows 与 macOS）的顶部状态栏 SHALL 在订阅用量 chip 之后追加余额 chip，使收起态可见各 API 账户余额。

#### Scenario: 成功条目 chip
- **WHEN** `--json` payload 的 `balances` 含 `ok=true` 条目
- **THEN** 状态栏为每条追加一枚 chip：上行服务商名前两字符（防止 chip 过宽，完整名入悬停提示，身份色规则同订阅 chip），下行 `{币种符号}{总额}`（两位小数），悬停提示展示完整余额（含充值 / 赠送）

#### Scenario: 失败条目 chip
- **WHEN** `balances` 含真实请求失败的条目（`ok=false` 且非 placeholder）
- **THEN** 状态栏为该条追加 chip，下行以红色 `✗` 标示，悬停提示展示失败原因

#### Scenario: 占位与旧 JSON 降级
- **WHEN** `balances` 含 `kind=placeholder` 条目或 payload 不含 `balances` 字段
- **THEN** 不为其追加状态栏 chip，其余渲染不受影响（展开区行为沿用既有要求）

#### Scenario: 标题行整体悬停提示
- **WHEN** 悬停在 macOS 小组件标题行状态区里 chip 之外的空隙上
- **THEN** 提示的首行是更新时间与订阅成功数（不含余额），其后是每个订阅 chip 的提示，最后是每个余额 chip 的提示

## ADDED Requirements

### Requirement: macOS 标题行容量
macOS 小组件的标题行在"2 个订阅 + 2 个余额账户（金额不足四位整数）"的常见组合下，SHALL 让订阅 chip 与余额 chip 同屏可见，带"缓存"小标时也一样。放不下的 chip SHALL NOT 画出来（逐枚判断），任何 chip SHALL NOT 压到关闭按钮上。

#### Scenario: 常见组合全部可见
- **WHEN** macOS 小组件显示 2 个订阅与 2 个余额条目（金额不足四位整数），订阅的百分比不超过 4 个字符
- **THEN** 无论是否带"缓存"小标，4 枚 chip 全部可见，互不重叠，都不压到关闭按钮上

#### Scenario: 放不下时不画
- **WHEN** 标题行放不下全部 chip（例如 4 个订阅加 2 个余额）
- **THEN** 放不下的 chip 不画出来；画出来的 chip 不重叠、不压到关闭按钮；标题行的整体悬停提示仍列出全部条目

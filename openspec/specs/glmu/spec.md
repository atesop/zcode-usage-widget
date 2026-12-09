# glmu Specification

## Purpose

glmu 是本机多订阅用量与余额的一站式总览入口：在 GLM Coding Plan 订阅用量之外，
按 profile 的 base_url 域名自动识别按量计费 API 服务商，同账户去重后查询账户级余额
并同屏展示，免去分别登录各服务商网页查询；余额查询经本地缓存降频，适配服务商限流
（如 aicodewith 官方每 key 10 秒 1 次及触发后的惩罚窗口），小组件分钟级轮询不触发 429。

## Requirements

### Requirement: API 余额分区
glmu 总览 SHALL 在 GLM 订阅用量之外，独立展示按量计费 API 服务商的账户余额分区，标题为"API 余额"。

#### Scenario: DeepSeek 余额查询成功
- **WHEN** profiles 目录存在 `ANTHROPIC_BASE_URL` 指向 `api.deepseek.com` 且带有效 token 的 profile
- **THEN** 余额分区展示该账户余额行：币种、总额、充值额、赠送额，格式为 `¥{总额}（充值 {充值} · 赠送 {赠送}）`（币种为 USD 时以 `$` 前缀展示）

#### Scenario: 同账户多 profile 去重
- **WHEN** 同一服务商下多个 profile 携带相同 token（sha256 指纹一致）
- **THEN** 该账户只查询并展示一次，不按 profile 逐条展示

#### Scenario: 服务商识别规则
- **WHEN** 解析 profile 的服务商归属
- **THEN** 以 `env.ANTHROPIC_BASE_URL` 域名映射 provider 注册表判定（`api.deepseek.com`→deepseek、`*.aicodewith.ai`→aicodewith），文件名仅作展示；无 base_url 或域名未注册的 profile 不进入余额分区

### Requirement: aicodewith 余额查询
glmu SHALL 调用 aicodewith 平台查询接口（`GET https://aicodewith.ai/api/v1/balance`，Bearer 认证）真实查询余额，不再使用占位条目。

#### Scenario: 查询成功
- **WHEN** profiles 存在 `ANTHROPIC_BASE_URL` 指向 aicodewith 域名且带 token 的 profile
- **THEN** 以该 token 请求 `GET https://aicodewith.ai/api/v1/balance`，按响应映射 `total=balance`、`granted=bonus_balance`、`topped_up=balance-bonus_balance`（十进制推导，负值兜 0）、`currency` 透传，余额分区展示格式与 DeepSeek 条目一致

#### Scenario: 查询失败
- **WHEN** 该请求失败（HTTP 错误 / 超时 / 网络错误 / 响应畸形）
- **THEN** 展示 `余额查询失败：{原因}` 条目，并计入退出码 1（真实请求失败语义，与 DeepSeek 一致）

### Requirement: 余额查询降频缓存
glmu SHALL 对余额查询结果做本地缓存降频（默认缓存文件 `~/.cache/glmu/balance-cache.json`，权限 600、不含 token），适配服务商限流——官方口径每 key 10 秒 1 次，且实测触发 429 后存在约 15 分钟的惩罚窗口（`x-ratelimit-limit: 1`，`x-ratelimit-reset` 指向重置点），悬浮小组件默认 60 秒轮询必须由缓存挡住。

#### Scenario: 成功结果 TTL 内复用
- **WHEN** 缓存窗口内（默认 960 秒）对同一账户再次查询（widget 每分钟轮询）
- **THEN** 仅窗口内首次发起真实请求，其余轮次复用缓存条目，输出形态不变

#### Scenario: 失败冷却
- **WHEN** 某账户查询失败（如 429 限流）
- **THEN** 冷却期内（默认 300 秒）不重试，直接复用失败条目展示，避免轮询持续撞击限流

#### Scenario: 缓存损坏与禁用
- **WHEN** 缓存文件缺失 / 损坏（非法 JSON）或调用方禁用缓存
- **THEN** 忽略缓存正常发起真实请求，查询行为不受影响

### Requirement: 余额查询失败隔离
单个服务商的余额查询失败 SHALL NOT 影响其余服务商与 GLM 用量的查询和展示。

#### Scenario: 单服务商失败
- **WHEN** 某服务商余额请求超时或鉴权失败
- **THEN** 其余服务商余额与全部 GLM 用量照常展示，该服务商展示 `余额查询失败：{原因}` 条目

### Requirement: JSON 契约增量
`--json` 输出 SHALL 在 payload 中增加 `balances` 数组，且保持既有字段不变。

#### Scenario: balances 数组结构
- **WHEN** 以 `--json` 运行且查询完成
- **THEN** payload 增加 `balances: [{name, ok, kind, currency, total, granted, topped_up, error}]`，其中 `kind` 当前仅产生 `balance`（真查询）；`placeholder` 为历史占位取值、仅旧数据中出现，消费方应容忍；无可用余额数据的条目相应字段为 null

#### Scenario: 旧消费者兼容
- **WHEN** 消费方不识别 `balances` 字段
- **THEN** 其对既有字段的解析与渲染不受影响（纯增量字段）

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

### Requirement: macOS 标题行容量
macOS 小组件的标题行在"2 个订阅 + 2 个余额账户（金额不足四位整数）"的常见组合下，SHALL 让订阅 chip 与余额 chip 同屏可见，带"缓存"小标时也一样。放不下的 chip SHALL NOT 画出来（逐枚判断），任何 chip SHALL NOT 压到关闭按钮上。

#### Scenario: 常见组合全部可见
- **WHEN** macOS 小组件显示 2 个订阅与 2 个余额条目（金额不足四位整数），订阅的百分比不超过 4 个字符
- **THEN** 无论是否带"缓存"小标，4 枚 chip 全部可见，互不重叠，都不压到关闭按钮上

#### Scenario: 放不下时不画
- **WHEN** 标题行放不下全部 chip（例如 4 个订阅加 2 个余额）
- **THEN** 放不下的 chip 不画出来；画出来的 chip 不重叠、不压到关闭按钮；标题行的整体悬停提示仍列出全部条目

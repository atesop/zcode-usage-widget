# Spec Delta: glmu

## REMOVED Requirements

### Requirement: aicodewith 余额占位

## ADDED Requirements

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

### Requirement: 状态栏余额摘要
Windows 悬浮小组件的顶部状态栏 SHALL 在订阅用量 chip 之后追加余额 chip，使收起态可见各 API 账户余额。

#### Scenario: 成功条目 chip
- **WHEN** `--json` payload 的 `balances` 含 `ok=true` 条目
- **THEN** 状态栏为每条追加一枚 chip：上行服务商名前两字母（防止 chip 过宽，完整名入 ToolTip，身份色规则同订阅 chip），下行 `{币种符号}{总额}`（两位小数），悬停 ToolTip 展示完整余额（含充值 / 赠送）

#### Scenario: 失败条目 chip
- **WHEN** `balances` 含真实请求失败的条目（`ok=false` 且非 placeholder）
- **THEN** 状态栏为该条追加 chip，下行以红色 `✗` 标示，ToolTip 展示失败原因

#### Scenario: 占位与旧 JSON 降级
- **WHEN** `balances` 含 `kind=placeholder` 条目或 payload 不含 `balances` 字段
- **THEN** 不为其追加状态栏 chip，其余渲染不受影响（展开区行为沿用既有要求）

## MODIFIED Requirements

### Requirement: JSON 契约增量
`--json` 输出 SHALL 在 payload 中增加 `balances` 数组，且保持既有字段不变。

#### Scenario: balances 数组结构
- **WHEN** 以 `--json` 运行且查询完成
- **THEN** payload 增加 `balances: [{name, ok, kind, currency, total, granted, topped_up, error}]`，其中 `kind` 当前仅产生 `balance`（真查询）；`placeholder` 为历史占位取值、仅旧数据中出现，消费方应容忍；无可用余额数据的条目相应字段为 null

#### Scenario: 旧消费者兼容
- **WHEN** 消费方不识别 `balances` 字段
- **THEN** 其对既有字段的解析与渲染不受影响（纯增量字段）

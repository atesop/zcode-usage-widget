# glmu Specification

## Purpose

glmu 是本机多订阅用量与余额的一站式总览入口：在 GLM Coding Plan 订阅用量之外，
按 profile 的 base_url 域名自动识别按量计费 API 服务商，同账户去重后查询账户级余额
并同屏展示，免去分别登录各服务商网页查询；对暂无余额接口的服务商（aicodewith）
以占位提示如实降级，不误报查询失败。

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

### Requirement: aicodewith 余额占位
当服务商网关不提供可用余额接口（aicodewith 实测 `/dashboard/billing/*`、`/user/balance` 均为空壳）时，glmu SHALL 展示占位条目且不发起网络请求。

#### Scenario: aicodewith 占位展示
- **WHEN** profiles 存在 base_url 指向 aicodewith 域名的 profile
- **THEN** 余额分区展示占位行：`余额需网页查询（sk- token 无余额接口）`，不发任何网络请求

#### Scenario: 占位不计入退出码失败
- **WHEN** 计算命令退出码
- **THEN** `kind=placeholder` 的条目不计入失败；仅真实余额请求失败（超时/鉴权失败/解析失败）计入退出码 1

### Requirement: 余额查询失败隔离
单个服务商的余额查询失败 SHALL NOT 影响其余服务商与 GLM 用量的查询和展示。

#### Scenario: 单服务商失败
- **WHEN** 某服务商余额请求超时或鉴权失败
- **THEN** 其余服务商余额与全部 GLM 用量照常展示，该服务商展示 `余额查询失败：{原因}` 条目

### Requirement: JSON 契约增量
`--json` 输出 SHALL 在 payload 中增加 `balances` 数组，且保持既有字段不变。

#### Scenario: balances 数组结构
- **WHEN** 以 `--json` 运行且查询完成
- **THEN** payload 增加 `balances: [{name, ok, kind, currency, total, granted, topped_up, error}]`，其中 `kind` 取值 `balance`（真查询）或 `placeholder`（占位）；无可用余额数据的条目相应字段为 null

#### Scenario: 旧消费者兼容
- **WHEN** 消费方不识别 `balances` 字段
- **THEN** 其对既有字段的解析与渲染不受影响（纯增量字段）

### Requirement: 悬浮小组件展示余额
Windows 悬浮小组件（消费 `--json`）SHALL 在用量内容之后渲染余额分区，并对缺省字段安全降级。

#### Scenario: widget 渲染余额条目
- **WHEN** `--json` payload 含 `balances` 数组
- **THEN** widget 在用量区之后展示"API 余额"标题与逐条目（余额值、占位文案或失败文案）

#### Scenario: widget 兼容旧 JSON
- **WHEN** `--json` payload 不含 `balances` 字段
- **THEN** widget 正常渲染用量区，不报错、不显示空余额区

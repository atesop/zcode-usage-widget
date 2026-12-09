# Proposal: add-aicodewith-balance-status-chip

## Why

官方文档（https://docs.aicodewith.ai/zh/docs/developer-platform-auth）证实 aicodewith 平台查询接口挂在主站域名，余额接口为 `GET https://aicodewith.ai/api/v1/balance`（Bearer 认证）。2026-12-09 只读探测已验证：HTTP 200，响应
`{"data":{"balance":"171.9014","bonus_balance":"0.0000","available_balance":"171.9014","currency":"CNY"}}`。
此前"网关无余额接口"的结论作废，占位条目应替换为真查询（上一变更设计文档 §5 预留的 v2 演进项）。

同时，widget 顶部状态栏（收起态唯一可见区）目前只有订阅用量 chip，余额需展开才能看到；状态栏应追加余额 chip，让收起态也能看到各 API 账户余额。

## What Changes

1. `balance_providers.query_aicodewith` 占位 → 真查询：Bearer GET `https://aicodewith.ai/api/v1/balance`，`kind` 产生 `balance`
2. 响应映射：`total=balance`、`granted=bonus_balance`、`topped_up=balance-bonus_balance`（`Decimal` 推导，负值兜 0）、`currency` 透传；金额保持字符串不做浮点转换（同 DeepSeek 口径）
3. `query_balances` 注入参数泛化：`deepseek_fetch` → `fetch`（deepseek / aicodewith 共用同一注入点）
4. 退出码判断简化：占位已不存在，`balance_fail` 条件去掉 `kind != "placeholder"` 排除
5. widget `Set-QuotaStatus`：订阅 chip 之后追加余额 chip——ok 条目上行服务商名（身份色规则同订阅 chip）下行 `{币种符号}{总额}`（两位小数）；真实请求失败条目下行红 `✗`；`placeholder`（旧数据）与缺 `balances` 字段（旧 JSON）不加 chip
6. README 与 spec 同步：aicodewith 实查、状态栏余额 chip、`kind` 语义更新

## 设计要点

- **解析健壮性**：`data.data` 必须为 dict、`currency`/`balance` 必填、金额必须可 `Decimal` 化，否则按畸形响应报"余额查询失败"（与 DeepSeek 解析同等强度）
- **异常口径**：与 `query_deepseek` 一致——HTTPError / URLError / TimeoutError / ValueError 统一进 `error` 字段不抛出，任何输出不含 token 明文
- **占位兼容**：`kind=placeholder` 取值在 JSON 契约中保留为历史取值（旧 payload 兼容，消费方应容忍），新查询不再产生；widget 的 placeholder 分支保留用于旧数据渲染
- **chip 空间**：状态栏 330px 宽，5 枚 chip（3 订阅 + 2 余额）按现有 6px 内边距 + 5px 间距可容纳；余额 chip 金额两位小数避免四位小数撑宽

## Impact

- 受影响文件：`balance_providers.py`、`tests/test_balance_providers.py`、`glm_usage_all.py`（退出码一行）、`windows/glmu_widget.ps1`、`README.md`、`openspec/specs/glmu/spec.md`（归档时经 delta 合并）
- 不变：profile 文件（共享配置不动）、`BalanceEntry` 契约字段集、渲染格式 `¥{总额}（充值 {充值} · 赠送 {赠送}）`

# Change: glmu 总览增加 API 余额分区

## Why
glmu 目前只展示 GLM Coding Plan 订阅用量；用户还需要在同一总览看到按量计费 API 服务（DeepSeek、aicodewith）的账户余额，免得分别开网页查。

## What Changes
- 新增 `balance_providers.py`：按 profile 的 `ANTHROPIC_BASE_URL` 域名识别服务商，DeepSeek 走官方 `/user/balance` 实查，aicodewith 因网关无余额端点（实测空壳）做占位展示
- `glm_usage_all.py`：GLM 阶段后并发查询余额，总览渲染追加独立"API 余额"分区，`--json` 增加 `balances` 数组（增量字段）
- 同账户（同 provider + 同 token 指纹）多 profile 只查询并展示一次；账户级余额不依赖单 profile
- `windows/glmu_widget.ps1`：同步渲染余额条目
- README 补充余额功能说明

## Impact
- Affected specs: `specs/glmu/spec.md`（新增 API 余额分区、JSON 契约、小组件展示等 Requirement）
- Affected code: `balance_providers.py`（新）、`glm_usage_all.py`、`tests/test_balance_providers.py`（新）、`windows/glmu_widget.ps1`、`README.md`
- 设计依据：`docs/plans/2026-12-09-glmu-api-balance-design.md`（已获批准）

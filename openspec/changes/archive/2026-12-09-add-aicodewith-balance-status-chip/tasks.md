# Tasks: add-aicodewith-balance-status-chip

## 1. RED：aicodewith 真查询测试先行

- [x] 1.1 `tests/test_balance_providers.py`：删占位测试类；新增 `parse_aicodewith_balance`（真实响应样例 / 缺 data / 缺 currency 或 balance / Decimal 推导 topped_up / 非法数字）与 `query_aicodewith`（注入 fetch 成功 / HTTPError / URLError / token 不泄漏）测试；`query_balances` 编排测试改 `fetch=` 注入并断言 aicodewith 条目 ok
- [x] 1.2 跑 `python3 -m unittest tests.test_balance_providers` 确认新测试失败（ImportError / 断言失败，非语法错误）

## 2. GREEN：balance_providers 实现真查询

- [x] 2.1 常量调整：新增 `ACW_BALANCE_URL = "https://aicodewith.ai/api/v1/balance"`；删 `ACW_PLACEHOLDER_TEXT`；模块 docstring 服务商现状更新
- [x] 2.2 `parse_aicodewith_balance(data)`：结构校验（`data.data` 为 dict、`currency`/`balance` 必填）、`bonus_balance` 缺省 `"0"`、`Decimal` 推导 `topped_up`（负值兜 0）、金额非法报畸形 reason
- [x] 2.3 `query_aicodewith(token, fetch=None)`：真查询 + 异常分支同 `query_deepseek`（HTTPError/URLError/TimeoutError/ValueError → `余额查询失败：{原因}`）
- [x] 2.4 `query_balances(profile_paths, fetch=None)`：`deepseek_fetch` 改名 `fetch`，deepseek/aicodewith 统一注入；全仓 grep `deepseek_fetch` 清残留
- [x] 2.5 跑 `python3 -m unittest discover tests` 全量确认绿

## 3. 退出码简化

- [x] 3.1 `glm_usage_all.py` 的 `balance_fail` 条件去掉 `kind != "placeholder"` 排除（新查询不再产生占位）；跑 `python3 -m unittest tests.test_glm_usage_all` 确认绿

## 4. widget 状态栏余额 chip

- [x] 4.1 `windows/glmu_widget.ps1` `Set-QuotaStatus`：订阅 chip 后追加余额 chip——ok 条目上行服务商名（`Get-AccentFor` 身份色）下行 `{币种符号}{总额}` 两位小数；ok=false 且非 placeholder 条目下行红 `✗`；placeholder 与缺 `balances` 字段不加 chip；整体 ToolTip 追加余额行；文件保持 UTF-8 BOM
- [x] 4.2 PS 验证脚本（内存渲染，真 JSON 样例 + 旧 JSON 样例两组）验证 chip 数量、上行/下行文本、失败红色、旧 JSON 不加 chip
- [x] 4.3 用户反馈修正：余额 chip 上行过长致重叠——截前两字母（`deepseek→de`/`aicodewith→ai`），完整名保留 ToolTip；验证断言同步 16/16 绿

## 5. 文档与收尾

- [x] 5.1 `README.md`：aicodewith 从占位改实查（接口/映射）、状态栏余额 chip 说明、`kind` 语义更新
- [x] 5.2 端到端（真实网络）：`python3 glm_usage_all.py --json` 验证 `balances` 两条 ok、退出码 0、输出不含 token
- [x] 5.3 `openspec validate add-aicodewith-balance-status-chip --strict --no-interactive` 通过

## 6. 429 限流修复（用户实测反馈：widget 60 秒轮询撞 aicodewith 限流）

- [x] 6.1 核实：探测响应头 `x-ratelimit-limit: 1`（窗口约 15 分钟）——60 秒轮询必然持续 429，非偶发故障
- [x] 6.1b 官方口径并入（用户提供）：限流为每 key 10 秒 1 次；与实测 429 持续十几分钟合并解释为"10s 基础限流 + 触发后惩罚窗口（推断，需核实）"，缓存参数按实测保持保守（960s/300s）
- [x] 6.2 RED：`TestQueryBalancesCache` 6 例（TTL 复用 / 禁用 / 过期重查 / 失败冷却 / 损坏容忍 / 600 权限）先失败
- [x] 6.3 GREEN：`balance_providers` 加本地缓存降频（`~/.cache/glmu/balance-cache.json`，成功 TTL 960s / 失败冷却 300s，`cache_path=None` 可禁用）
- [x] 6.4 端到端：三连跑 `fetched_at` 一致证明缓存期内零真实请求；缓存文件权限 `-rw-------`
- [x] 6.5 spec delta 补"余额查询降频缓存" requirement、README 同步；`openspec validate` 通过

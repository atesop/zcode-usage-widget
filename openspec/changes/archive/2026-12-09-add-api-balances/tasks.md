# Tasks: glmu 总览增加 API 余额分区

## 1. balance_providers.py（TDD：先测后码）

- [x] 1.1 写 `tests/test_balance_providers.py` 识别/去重用例（RED）：临时目录造 profile（deepseek×2 同 token、aicodewith、无 base_url 干扰项），断言 `group_balance_targets` 输出 provider 分组与同指纹去重。验证：`python3 -m unittest tests.test_balance_providers -v`（ImportError 即 RED）
- [x] 1.2 实现 `balance_providers.py`：`BalanceEntry` TypedDict、`PROVIDER_REGISTRY`（域名→标识）、`group_balance_targets(paths)`、`token_fingerprint(token)`。验证：1.1 转绿
- [x] 1.3 写 deepseek 解析用例（RED）：注入假响应 JSON（balance_infos 结构，含 granted/topped_up），断言 `parse_deepseek_balance` 输出 currency/total/granted/topped_up；畸形响应断言 error
- [x] 1.4 实现 `query_deepseek(token, fetch=None)`（fetch 参数化注入，默认 urllib 实现）+ 解析函数。验证：1.3 转绿
- [x] 1.5 写占位用例（RED）：`query_aicodewith` 返回 `kind=placeholder`、固定占位文案、不发请求（断言不产生网络调用即可）
- [x] 1.6 实现占位 provider + `query_balances(paths)` 并发编排（ThreadPoolExecutor，单条失败隔离）。验证：1.5 转绿 + 全模块单测绿

## 2. glm_usage_all.py 集成

- [x] 2.1 写渲染用例（RED，`tests/test_glm_usage_all.py` 追加）：构造含正常/占位/失败三类 BalanceEntry 的结果，断言 `render_balances` 输出分区标题、余额行、占位行、失败行格式
- [x] 2.2 实现 `render_balances(entries)` 并挂入 `render()` 尾部；`main()` 接入 `query_balances`（注意：传入含 EXCLUDE_PROFILES 的全量 profile 列表）。验证：2.1 转绿
- [x] 2.3 `--json` payload 增 `balances` 数组（字段见 design BalanceEntry）；退出码：placeholder 不计失败、真实失败计 1。验证：构造假数据跑 `python3 glm_usage_all.py --json` 结构核对（网络层用真数据在 4.1 验）
- [x] 2.4 全部单测回归：`python3 -m unittest discover tests -v`

## 3. Windows widget

- [x] 3.1 读 `windows/glmu_widget.ps1` 现状，在用量渲染后增加 balances 解析与渲染（标题"API 余额"，逐条目：余额值或占位/失败文案；字段缺失时安全跳过——兼容旧 JSON）
- [x] 3.2 用 2.3 产出的真实 JSON 手动核对 widget 渲染逻辑（PS 侧无测试基建，走数据契约对照）

## 4. 端到端验证与文档

- [x] 4.1 真跑 `python3 glm_usage_all.py`：deepseek 显示真实余额、aicodewith 显示占位、GLM 区不变；`--json` balances 字段与 widget 消费路径核对
- [x] 4.2 README.md 补余额功能说明（查询来源、占位说明、JSON 契约增量）

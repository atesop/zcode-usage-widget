# Design: glmu 总览增加 API 余额分区

> 完整设计与调查证据见 `docs/plans/2026-12-09-glmu-api-balance-design.md`，本文为派生的技术决策摘要，不一致时以设计文档为准。

## 方案选型

| 方案 | 结论 |
|------|------|
| 1. 独立 provider 模块（`balance_providers.py`，适配函数可注入假响应） | ✅ 选定：可测、可扩展 |
| 2. 全塞 `glm_usage_all.py` | 否决：单文件膨胀至 500+ 行，网络 mock 困难，职责失控 |
| 3. 独立 CLI 再合并输出 | 否决：YAGNI，widget 需合并两份输出 |

## 关键决策

- **服务商识别**：按 `env.ANTHROPIC_BASE_URL` 域名映射（`api.deepseek.com`→deepseek、`*.aicodewith.ai`→aicodewith），不按文件名前缀——文件名只是显示名，域名才是本质
- **去重**：同 provider + 同 token（sha256 指纹）只查一次，账户级展示
- **占位语义**：aicodewith 条目 `ok=False, kind=placeholder`，不计入退出码失败；真实请求失败才计入退出码 1
- **排除项边界**：`EXCLUDE_PROFILES` 摘掉的 profile 仍参与余额归组（余额是账户属性）
- **错误隔离**：单 provider 失败不炸全局，沿用 GLM 阶段既有模式；超时 15s

## 用户可见文案

> 本项目为个人 Python/PowerShell CLI 工具，不接多语平台，文案以源码中文硬编码，无词条化/冻结流向。

| 文案原文（完整句） | 出现位置 | 流向 | R* 自检 |
|---|---|---|---|
| API 余额 | 总览分区标题 / widget 区标题 | 源码硬编码 | 不适用（非多语链路） |
| ¥{总额}（充值 {充值} · 赠送 {赠送}） | deepseek 余额行 | 源码硬编码 | 不适用 |
| 余额需网页查询（sk- token 无余额接口） | aicodewith 占位行 | 源码硬编码 | 不适用 |
| 余额查询失败：{原因} | 余额区失败条目 | 源码硬编码 | 不适用 |

## 规范符合性清单

| 类别 | 变更内容 | 对照规范 |
|---|---|---|
| Python | 新模块/新测试/类型注解 | `rules/python.md`：函数签名类型注解、中文注释、tests/ 目录、>200 行分段写入 |
| SQL | 无 | — |
| 接口 | 无对外接口变更；`--json` 仅增量字段（旧消费者忽略不炸） | — |
| 安全 | token 只从 profile 读取，输出不回显明文 | 全局 CLAUDE.md P-0、既有脚本安全约定 |

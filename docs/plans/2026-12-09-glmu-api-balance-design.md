# glmu 增加 API 余额分区 —— 整体设计

> 载体说明：本文为 brainstorming 产出、方案批准 gate 呈报对象的留档。
> openspec change `add-api-balances` 从本文派生。

## 修订史

| 日期 | 修订 |
|------|------|
| 2026-12-09 | 初版。蓝图于会话中呈报并获用户批准（批准先于本文落盘，本文为已批准内容的忠实转录） |

## 1. 问题定义

glmu（`glm_usage_all.py`）目前只展示 GLM Coding Plan 订阅用量。用户还需要在同一总览里看到"API 按量计费"形式的服务余额：

- **DeepSeek**：官方余额接口，已实测可用
- **aicodewith**：API 网关不提供余额数据，占位展示

## 2. 调查结论（2026-12-09 实测）

全部为只读探测，真跑命令 + 真实响应：

| 项 | 结论 | 证据 |
|---|---|---|
| DeepSeek 余额接口 | `GET https://api.deepseek.com/user/balance`，Bearer 认证，返回 `balance_infos[]`（currency/total_balance/granted_balance/topped_up_balance） | 官方文档 + 实测 200，余额 ¥168.92 |
| DeepSeek 账户数 | `04-deepseek-flash` / `04-deepseek-v4` 同一 token（sha256 指纹一致）→ 同一账户，查一次 | 指纹比对 |
| aicodewith 余额 | **sk- token 查不到**：`/dashboard/billing/subscription`、`/usage`、`/user/balance` 均空壳（200 `{}`，无 token 同样）；`/api/user/self`、`/api/balance` 404 | 三轮探测 |
| aicodewith token 有效性 | `/v1/models` 正常返回模型列表 → token 有效，仅无余额端点 | 实测 |
| aicodewith 域名 | 两 profile 同 token；`.com` DNS 解析异常（IPv6 落 Facebook 段）且本机不可达；`.ai` 可达 | getent + 实测 |
| widget 依赖 | `windows/glmu_widget.ps1` 消费 `--json`，对 profile 名无硬编码（动态取简写） | 读码 |

用户决策（会话中拍板）：
1. aicodewith **占位处理**，先接 DeepSeek；官方出余额 API 再补
2. Windows 悬浮小组件**同步更新**展示余额

## 3. 方案对比与否决记录

| | 方案 1：独立 provider 模块（✅ 选定） | 方案 2：全塞 glm_usage_all.py | 方案 3：独立 CLI 再合并 |
|---|---|---|---|
| 结构 | 新建 `balance_providers.py`，每服务一个适配函数；glmu 主流程加余额阶段 | 单文件膨胀至 500+ 行 | 两个命令，widget 要合并两份输出 |
| 可测性 | provider 纯函数可注入假响应 | 网络 mock 困难 | 同方案 1 |
| 扩展性 | 新服务商 = 加一个函数 | 持续膨胀 | 过度设计 |
| 结论 | 选定 | 否决：文件职责失控 | 否决：YAGNI |

## 4. 选定方案设计

### 4.1 架构与组件

```
balance_providers.py（新模块）
├── PROVIDER_REGISTRY：base_url 域名 → provider 标识
│     api.deepseek.com → deepseek；*.aicodewith.ai → aicodewith
├── group_balance_targets(profile_paths) → 去重后的查询目标列表
│     按 base_url 域名分组；同 provider + 同 token 指纹只保留一个
├── query_deepseek(token) → BalanceEntry   （fetch 参数化注入，可测）
├── query_aicodewith(token) → BalanceEntry （固定占位，不发请求）
└── query_balances(profile_paths) → list[BalanceEntry]  （并发编排入口）

glm_usage_all.py（改动）
├── main()：GLM 阶段后调用 query_balances（含被排除 profile？——含，见 4.4）
├── render()：追加独立"API 余额"分区
└── --json：payload 增 balances 数组

windows/glmu_widget.ps1（改动）
└── 解析 balances 并渲染余额条目
```

BalanceEntry 结构（TypedDict，字段名英文）：
`{name, ok, kind, currency, total, granted, topped_up, error}`
- `kind`: `balance`（真查询）| `placeholder`（占位，不计失败）
- 占位条目 `ok=False` 且 `kind=placeholder`，error 存说明文案

### 4.2 数据流与契约

- `--json` payload 增量字段 `balances: BalanceEntry[]`，旧消费者忽略不炸
- 展示形态（文本总览尾部追加独立分区）：

```
API 余额
◆ deepseek     ¥168.92（充值 168.92 · 赠送 0.00）
◆ aicodewith   余额需网页查询（sk- token 无余额接口）
```

- token 从 profile 读取，任何输出不回显明文（沿用现有安全约定）

### 4.3 错误处理

- 单 provider 失败不炸全局：error 进条目，其余照常（沿用现有 GLM 阶段模式）
- 请求超时 15s；无 token / 域名未注册 provider 的 profile 静默跳过（不进余额区）
- **退出码语义**：占位条目不计入失败；余额真实请求失败计入退出码 1（避免占位导致 cron/widget 永远非零退出）

### 4.4 语义边界

- 余额按**账户级**展示（同 token 去重），不挂在单个 profile 名下
- 被 `EXCLUDE_PROFILES` 摘掉的 profile（如 03-api-glm-flash）**参与**余额归组——余额是账户属性，与总览条目展示无关（当前排除项是 GLM 订阅 profile，不受影响；此边界显式记录防歧义）

### 4.5 测试策略（TDD）

- DeepSeek 响应解析：注入假 JSON，不发真网络
- 域名识别与 token 指纹去重：临时 profile 文件
- 余额分区渲染：纯函数断言
- 收尾端到端：真跑一次（DeepSeek 真实余额 + aicodewith 占位 + `--json` 字段核对）
- widget：数据契约核对（ps1 侧无测试基建，靠端到端 JSON 对照）

## 5. 分期演进

- **v1（本次）**：DeepSeek 实查 + aicodewith 占位
- **v2（远期，无排期）**：aicodewith 官方提供余额 API 后，将其 `query_aicodewith` 占位替换为真查询；预留 provider 注册表即为此扩展点

## 6. 影响面

| 文件 | 变更 |
|------|------|
| `balance_providers.py` | 新增（~120 行） |
| `glm_usage_all.py` | main/render/json 增余额阶段 |
| `tests/test_balance_providers.py` | 新增单测 |
| `windows/glmu_widget.ps1` | 渲染余额区 |
| `README.md` | 补余额功能说明 |
| `openspec/` | 本次初始化 + change `add-api-balances` |

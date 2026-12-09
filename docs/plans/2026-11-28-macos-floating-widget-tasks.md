# GLM 用量 Mac 悬浮小组件实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> 执行状态（2026-11-28）：Task 1–9 全部完成。纯逻辑断言 236 条全绿；进程内集成测试 49 项通过；不依赖输入的冒烟（A）49 项通过；需要真实输入的冒烟（B）39 项通过。冒烟中发现并修掉 8 个问题，最后一个修完后四套测试都在最终构建上重跑通过。详见文末“执行记录”。
>
> 本计划的执行方式（2026-11-28 用户 /goal 指令）：**当前会话内联执行 + TDD**，不派 subagent、不设中途检查点，拿不准处对齐 Windows 版（`windows/glmu_widget.ps1`）。按用户约定**不含 commit 步骤**，产出留在工作区待审。

**Goal:** 在 Mac 上交付与 Windows 版对等的 GLM 用量置顶悬浮小组件，并完成单测与冒烟。

**Architecture:** 单进程原生 AppKit 小应用（swiftc 编成 `.app`），数据仍由子进程调用 `glm_usage_all.py --json` 获取；源码拆成纯逻辑（可断言单测）与界面调度两个文件。

**Tech Stack:** Swift 6.4（CLT 27.2，Swift 5 语言模式）、AppKit、bash；零第三方依赖。

**Spec:** `docs/plans/2026-11-28-macos-floating-widget-design.md`（下称“设计稿”）

## 全局约束（摘自设计稿，每个任务隐含遵守）

- 部署目标 macOS 13.0；Bundle ID `com.glmu.widget`；`LSUIElement=true`；窗口宽 330pt。
- 自动刷新 60s（0 关闭）；查询超时 25s；拖动判定为曼哈顿位移 >3pt；首次位置边距 16pt；召回阈值重叠宽 60pt 且高 40pt。
- 缓存 `~/Library/Caches/glmu-widget/last.json`；日志 `~/Library/Logs/glmu-widget.log`（超 256 KB 清空）。
- 解释器固定 `/usr/bin/python3`；数据层 `glm_usage_*.py` 与 `windows/` 不动。
- 代码注释、日志消息用中文；标识符用英文；非平凡 shell 脚本化（`#!/bin/bash` + `set -euo pipefail`）。
- 不重开设计稿 §12 的否决/降级方案；实现第一步之后用骨架冒烟核实设计稿 §10 的 9 项。

## 文件结构

| 文件 | 职责 |
|---|---|
| `macos/glmu_model.swift` | 纯逻辑（仅 Foundation）：JSON 解码、输出校验、派生规则、状态、缓存、脚本定位、几何规则、日志、环境自检 |
| `macos/glmu_widget.swift` | AppKit 界面 + 查询调度 + 应用入口 |
| `macos/Info.plist` | 包标识、`LSUIElement`、最低系统版本 |
| `macos/build.sh` | 编译、组包、ad-hoc 签名、自检 |
| `macos/tests/test_model.swift` | 纯逻辑断言（`@main` 入口，纯断言，退出码即结果） |
| `macos/tests/run.sh` | 把 `glmu_model.swift` 与断言文件编成临时可执行文件并运行 |
| `macos/tests/test_widget.swift` | 进程内集成测试：给面板投递 `NSEvent`，验证命中、拖动、点击、折叠、关闭（实现中新增） |
| `macos/tests/run_integration.sh` | 把界面源码（去掉入口标记的副本）与集成测试编成临时可执行文件并运行（实现中新增） |
| `README.md`、`.gitignore` | 文档与忽略 `macos/dist/` |
| `docs/macos-floating-widget-guide.md` | 复刻指南：流程、可照搬的做法、踩过的坑（实现与测试完成后沉淀，不入任何任务） |
| `macos/tests/tools/` | 真启动的冒烟脚本与测试工具（测试完成后由一次性脚本整理而来，不入任何任务）：`smoke_a.sh`、`smoke_b.sh`、`selftest.sh`、`snapshot.sh`、`focus_check.sh`、共用库 `lib.sh` 与四个小工具，说明见该目录的 `README.md` |

---

### Task 1: 数据契约与输出校验（TDD）

**Files:** Create `macos/tests/run.sh`、`macos/tests/test_model.swift`、`macos/glmu_model.swift`

**Interfaces（Produces）:**

```swift
struct QuotaRow { var name: String; var pct: Double; var extra: String; var reset: String; var details: String }
struct ProfileResult { var name: String; var ok: Bool; var level: String; var rows: [QuotaRow]; var error: String }
struct UsagePayload { var queriedAt: String; var pattern: String; var results: [ProfileResult] }
enum QueryFailure: Error, Equatable { case empty(stderrTail:); notJson(head:); parseFailed(String); timeout; launchFailed(String); scriptNotFound(String) }
func classifyOutput(stdout: String, stderr: String) -> Result<UsagePayload, QueryFailure>
func tailLine(_ text: String, maxChars: Int = 200) -> String
func headSnippet(_ text: String, maxChars: Int = 120) -> String
```

- [x] Step 1: 写失败断言：合法三订阅 JSON → `.success`；stdout 为空 → `.failure(.empty)` 且带 stderr 末行；前导空白后 `{` → `.success`；不以 `{` 开头 → `.failure(.notJson)` 且 head ≤120 字符；坏 JSON → `.failure(.parseFailed)`；`pct` 为 4.5 / "12" / null / 缺失 → 4.5 / 12 / 0 / 0；`level`/`error`/`details` 缺失 → ""；某订阅 `rows` 非数组 → 该订阅 `ok=false` 且 `error` 含“解析失败”，其余订阅不受影响。
- [x] Step 2: `bash macos/tests/run.sh` → 编译失败或断言失败（未实现）。
- [x] Step 3: 实现三个 Decodable 结构与 `classifyOutput`（`results` 逐个解码，失败降级）。
- [x] Step 4: `bash macos/tests/run.sh` → 退出码 0。

### Task 2: 派生规则（TDD）

**Files:** Modify `macos/glmu_model.swift`、`macos/tests/test_model.swift`

**Interfaces（Produces）:**

```swift
struct ChipInfo { var short: String; var accentHex: String; var valueText: String?; var valueHex: String; var tooltip: String }
let ACCENT_PALETTE: [String]   // 依次 #89B4FA #A6E3A1 #F5C2E7 #FAB387 #CBA6F7 #94E2D5
func shortLabel(_ name: String) -> String
func accentHex(_ name: String) -> String
func pctColorHex(_ pct: Double) -> String
func formatPct(_ pct: Double) -> String
func formatReset(_ ts: String) -> String
func windowRow(_ profile: ProfileResult) -> QuotaRow?
func chipInfo(_ profile: ProfileResult) -> ChipInfo
func statusTooltip(_ payload: UsagePayload) -> String
```

- [x] Step 1: 写失败断言：简写 `01-wanghao-glm-flash-bigmodel`→`01-w`、`03-api-glm-flash`→`03-a`、`foo`→`foo`、`123-abc`→全名；身份色三订阅依次 `#94E2D5` `#A6E3A1` `#F5C2E7` 且同名稳定；配色 59.9 绿、60 黄、84.9 黄、85 红；`formatPct` 11.9→`11%`、22.7→`22%`；`formatReset` 去年份、`未知`/空→`未知`；chip：有小时窗口行→`valueText="11%"`，无→`valueText=nil`，失败→`✗` 红且 tooltip 含原因；`statusTooltip` 首行为 `更新于 <时间> · 2/3`。
- [x] Step 2: 跑断言 → 失败。
- [x] Step 3: 实现（算法逐条对齐 ps1:104-134、298-367）。
- [x] Step 4: 跑断言 → 退出码 0。

### Task 3: 状态、缓存、脚本定位、几何、日志、环境自检（TDD）

**Files:** Modify `macos/glmu_model.swift`、`macos/tests/test_model.swift`

**Interfaces（Produces）:**

```swift
struct WidgetState { var winX: Double?; var winY: Double?; var collapsed: Bool; var autoRefreshSec: Int; var queryCommand: String? }
protocol KeyValueStore: AnyObject { func object(forKey key: String) -> Any?; func set(_ value: Any?, forKey key: String) }
final class MemoryStore: KeyValueStore   // 实际放在 test_model.swift：测试替身不属于生产代码
func loadState(from store: KeyValueStore) -> WidgetState
func saveState(_ state: WidgetState, to store: KeyValueStore)
func shouldOverwriteCache(_ payload: UsagePayload) -> Bool
func loadCache(at url: URL) -> UsagePayload?
func saveCache(raw: String, at url: URL) throws
func locateQueryScript(from bundleDir: URL, maxLevels: Int = 3, fileManager: FileManager = .default) -> URL?
func frameKeepingTopLeft(_ frame: CGRect, newHeight: CGFloat) -> CGRect
struct WindowAnchor: Equatable { var x: Double; var y: Double }   // 左上角锚点，实现中新增
func anchorOf(_ frame: CGRect) -> WindowAnchor; func frameForAnchor(_ anchor: WindowAnchor, size: CGSize) -> CGRect
func hasUsableOverlap(_ frame: CGRect, visibleFrames: [CGRect]) -> Bool
func defaultOrigin(visibleFrame: CGRect, size: CGSize, margin: CGFloat = 16) -> CGPoint
final class WidgetLog { init(url: URL, maxBytes: Int = 262_144); func rotateIfNeeded(); func append(_ message: String) }
func hasProxyVariables(_ env: [String: String]) -> Bool
```

- [x] Step 1: 写失败断言：状态往返；类型错乱回默认；`autoRefreshSec` 为负→60；全部失败不覆盖缓存、部分成功覆盖；缓存保存/读取往返、损坏返回 nil；脚本定位在仓库根命中、超出层数返回 nil；左上角钉住改高；重叠阈值边界；默认位置；日志带时间戳、超限清空；代理变量只看有无。
- [x] Step 2: 跑断言 → 失败。
- [x] Step 3: 实现。
- [x] Step 4: 跑断言 → 退出码 0。

### Task 4: 构建脚本与空面板骨架 + 冒烟

**Files:** Create `macos/Info.plist`、`macos/build.sh`、`macos/glmu_widget.swift`（骨架）

- [x] Step 1: 写 `Info.plist` 与 `build.sh`（清 `dist/` → swiftc `-O -parse-as-library` → 组包 → `codesign --force --sign -` → `plutil -lint`、`codesign -dv`）。
- [x] Step 2: 写骨架：`NSPanel`（`.borderless` + `.nonactivatingPanel`、`.floating`、三项 collectionBehavior）+ 毛玻璃外壳 + 标题行（自绘拖动、点击、`×`、`Esc`、悬停提示）。
- [x] Step 3: `bash macos/build.sh` → 产出 `macos/dist/glmu-widget.app`。
- [x] Step 4: 骨架冒烟，逐项核实设计稿 §10（结论记在设计稿 §10 的核实结果）：②④⑤ 在屏幕解锁后用真实输入核实通过；①⑦⑧⑨ 的结论与“能否合成输入”见执行记录；③⑥ 留给用户。

### Task 5: 查询调度与数据渲染

**Files:** Modify `macos/glmu_widget.swift`

- [x] Step 1: `QueryRunner`：后台队列起子进程、25s 超时强杀、结果回主线程；查询入口去重（在途跳过）。
- [x] Step 2: 渲染：chip、订阅卡片（进度条、剩余/重置、分模型明细）、折叠/展开（高度实算、左上角钉住）。
- [x] Step 3: 交互接线：点标题行手动刷新（黄字“查询中…”）、点内容区折叠、自动刷新原地更新。
- [x] Step 4: 冒烟 S4：经辅助功能接口读小组件的显示文本，与 `glm_usage_all.py --json` 输出逐项核对（冒烟 B，25 条全对）。颜色规则由纯逻辑断言覆盖，真实屏幕上的着色留给用户。

### Task 6: 错误处理与运行日志

**Files:** Modify `macos/glmu_widget.swift`

- [x] Step 1: 整体失败的四种显示：有旧快照→保留数据 + 橙色“缓存”小标 + 顶部橙字原因；无旧快照→状态行红字。
- [x] Step 2: 启动载入磁盘缓存先渲染；成功且至少一个订阅 ok 才覆盖缓存。
- [x] Step 3: 找不到脚本的窗口内提示（附 `queryCommand` 写法）。
- [x] Step 4: 运行日志接入（启动行、每次查询行、启动超 256 KB 清空）。
- [x] Step 5: 冒烟 S5：`queryCommand` 指向不存在的路径；`sleep 30` 验超时。

### Task 7: 状态记忆、召回、单实例

**Files:** Modify `macos/glmu_widget.swift`

- [x] Step 1: 位置/折叠/间隔读写；拖动结束、折叠切换、关闭时保存。
- [x] Step 2: 首次位置主屏右上角；启动与屏幕参数变化时越界召回。
- [x] Step 3: 单实例：已有实例时把它弹到前台、新进程退出。
- [x] Step 4: 冒烟 S6、S7（S7 与 S6 里直接写偏好的部分在锁屏期通过；S6 里经拖动、点击产生的记忆与重启保持，解锁后在冒烟 B 里通过）。

### Task 8: 文档

**Files:** Modify `README.md`、`.gitignore`

- [x] Step 1: README 增 Mac 悬浮小组件章节、目录结构、已知差异（终端调试直连 vs GUI 启动走系统代理）。
- [x] Step 2: `.gitignore` 增 `macos/dist/`；`git status` 确认产物未入库。

### Task 9: 全量验证与呈报

- [x] Step 1: `bash macos/tests/run.sh` 全绿；`bash macos/build.sh` 干净重建。
- [x] Step 2: 冒烟 S1–S8：不依赖输入的冒烟 A 49 项、需要真实输入的冒烟 B 39 项，均在最终构建上通过（明细见执行记录）。留给用户手验的是访达里真双击、盖在全屏应用之上、观感。
- [x] Step 3: 全仓 grep 旧标识符与残留（已做：无残留、无占位符；构建产物已被忽略）；呈报文件清单、测试结果、待用户手验项。

## 执行记录（2026-11-28）

### 与计划的出入

| 处 | 计划 | 实际 | 原因 |
|---|---|---|---|
| Task 1 | `classifyOutput` 返回 `QueryOutput` 枚举 | 返回 `Result<UsagePayload, QueryFailure>` | 进程层面的失败（超时、无法启动）要和输出校验的失败走同一条路，用标准 `Result` 少一套平行类型 |
| Task 3 | `MemoryStore` 放在模型文件 | 放在 `test_model.swift` | 测试替身不属于生产代码 |
| Task 3 | 位置记忆存窗口原点 | 存左上角锚点（`WindowAnchor`） | AppKit 坐标原点在左下。按原点记忆时，在右上角折叠后退出、再启动会向上长出屏幕顶 |
| Task 4 | 骨架只用于冒烟 | 骨架的标题行、chip、面板外壳直接作为正式实现的基础 | 这些视图在骨架阶段已能显示，在其上补齐 |
| Task 5 | 查询调度全写在界面文件 | 子进程读取（`drainPipes`）与限时等待（`waitUntil`）进了模型 | 两个管道先后读会互相堵死；进了模型才能断言 |
| Task 6 | — | 新增 `QuerySetup`、`Notice`、日志行拼装、`initialDisplayState` | 命令解析、提示取舍、日志格式都是纯逻辑 |
| Task 7 | 单实例用 `runningApplicationsWithBundleIdentifier` | 以文件锁（`flock`）为准，按包标识找旧实例只为把它弹到前面 | 两个实例同时启动时按包标识查有竞态；文件锁在持有者崩溃时由内核释放，不留死锁 |
| 测试 | 纯逻辑断言 + 真启动冒烟 | 增加一层进程内集成测试（`macos/tests/test_widget.swift`、`run_integration.sh`） | 锁屏期间做不了真启动的交互冒烟。把界面源码编进测试程序、在进程内投递 `NSEvent`，不经过窗口服务器也能验证交互逻辑。它当场抓到一个缺陷，见下文第 5 条 |
| 实现第一版 | 关闭按钮用系统 `NSButton` | 自绘的 `CloseButton`，自己处理按下与松开 | 系统按钮的按下跟踪依赖窗口的 key 状态，进程内测试驱动不了；自绘控件和标题行走同一套鼠标事件，可以验证。读屏语义保留（按钮角色、标签“关闭”、按压动作） |
| 实现第一版 | 标题行拖动读“当前鼠标位置” | 用事件自带的位置换算到屏幕坐标 | 事件是排队处理的，读当前位置会让窗口跑在事件流前面 |
| 设计稿 §7.1 | 整体失败且无旧快照：只在状态行写原因 | 内容区再把原因写全 | 状态行是单行、到 `×` 之前尾部省略，较长的原因（如系统错误信息）在标题行读不全；展开时内容区本来是空的（最小 70pt），正好放下。折叠时只剩标题行，全文在悬停提示里 |
| 设计稿 §7.1 | 找不到查询脚本：窗口内红字提示 | 同上，不另画橙字横幅 | 初版在有缓存时既画橙字横幅（带查找目录）又画红字提示，同一句话连着两遍。改为查找目录并进红字提示的第一行，横幅不画 |
| Task 5 | — | 算总高度与摆位置共用 `laidOutBlocks(width:)` | 初版两处各写一份间距，首块与标题行之间的 8pt 漏算，窗口偏矮，最后一张卡片的下边框被裁掉 |
| 设计稿 S2、§10 ④ | 只要求 `Esc` 能关，没规定面板何时成为 key 窗口 | 面板不自动成为 key 窗口（`becomesKeyOnlyIfNeeded`）；点标题行（松开且判定为点击时）或内容区才成为 key，拖动不成为 key | `NSPanel` 默认一露面就自动成为 key 窗口，初版又在鼠标按下时就成为 key：后台启动和拖动都会把用户正在别处打的字抢走。见“冒烟中发现并修掉的问题”第 8 条 |
| 测试 | 冒烟脚本与辅助工具是一次性的，放在 `/tmp` 下，不入库 | 测试完成后整理进 `macos/tests/tools/` | 用户要求入库，方便以后复刻。去掉了写死的屏幕尺寸、进程名和临时目录路径，改成运行时读取或从 `Info.plist` 推导；两套冒烟增加“用户状态的备份与还原”；一次性用的调查探针没有入库。见下文“冒烟脚本与测试工具入库” |

### 实现中新增的纯逻辑（均有断言，合计 236 条）

`QueryCommand` / `QuerySetup` / `resolveQuerySetup`、`Notice` / `NoticeLine` / `contentNotice` / `scriptMissingHint`、
`bannerText(state:setup:)`、`beginInitialQuery`、`initialDisplayState`、`startupLogMessage` / `queryLogMessage`、
`DragTracker` / `DragOutcome`、`PipeOutput` / `drainPipes`、`waitUntil`、`acquireSingleInstanceLock`、
`WindowAnchor` / `anchorOf` / `frameForAnchor`。

### 冒烟结果

执行期间屏幕处于锁定状态（`CGSSessionScreenIsLocked=1`）。锁屏时系统不向普通程序派发合成输入，
辅助功能查询与 AppleEvent 也被屏蔽，所以冒烟分两批。

**第一批：不依赖输入，依据是窗口几何、运行日志与偏好域。49 项通过，0 失败。**

| 用例 | 覆盖 | 结果 |
|---|---|---|
| data | S1；S8 的最小环境启动（`env -i … open`，日志记代理变量=无） | 10/10 |
| collapsed | S6：折叠记忆、折叠时照常刷新 | 5/5 |
| recall、offscreen | S6：位置记忆与左上角锚点、屏幕外召回并存回 | 7/7 |
| badcmd | S5；设计稿 §10 ⑧（命令起不来，原因进日志与界面） | 3/3 |
| noscript | 设计稿 §7.1（`.app` 挪出仓库：提示、不发查询、保留缓存） | 4/4 |
| timeout | S5：卡 25 秒被强杀，保留缓存 | 4/4 |
| single | S7：再次启动后进程数仍为 1 | 3/3 |
| auto、inflight | 60 秒自动刷新（实测间隔 60 秒）；在途跳过 | 6/6 |
| allfail、nocache_fail | 全部订阅失败不覆盖缓存（比对缓存文件校验和）；没有缓存时整体失败、不产生缓存文件 | 7/7 |

解锁后在最终构建上重跑，49 项通过，0 失败、0 存疑、0 中断。重跑途中出过两次假失败，都查明是在场的人点了小组件，
不是产品缺陷；脚本相应加固两处：

- `auto` 用例原先把“第二条查询行”当作定时器那一条。有人点一下标题行（手动刷新）就会多出一条，被判成“提前刷新”
  （实测到一次间隔 32 秒）。改为：首条之后 58~63 秒必须有定时器那一条；58 秒之前的查询行，前后 2 秒内有键鼠输入的
  记为存疑（不算通过），没有的判为定时器提前。裁定逻辑抽成只做算术的纯函数，用合成数据脱机自测 22 条通过。
- 用例进行中小组件进程不在了（被点了 `×` 或 `Esc`）：该用例的失败改记为中断，必须重跑。若不是人为关闭，要查有没有崩溃报告。

**其它核实（均为实跑观察）**

| 事项 | 结果 |
|---|---|
| S8 的“终端直接运行” | 直接执行 `.app` 里的可执行文件：日志记 `代理变量=有`，3/3 出数据，不往终端写任何字节 |
| 空闲开销 | 最终构建上：启动 20 秒后不碰它，之后 60 秒只消耗 CPU 4 毫秒；常驻内存约 78 MB，4 个线程 |
| 看画面（截屏的替代） | 宿主没有屏幕录制权限，改为把 11 种状态下的面板内容离屏渲染成图逐张看过：就绪、首次查询中、折叠、手动刷新瞬间、带缓存的失败、无缓存的失败、找不到脚本（有/无缓存）、部分订阅失败、超长文本、9 个订阅。排版与配色符合设计稿 §5；看出并修掉两个问题，见下文第 6、7 条。毛玻璃底、阴影和真实屏幕上的清晰度不在这项检查里 |
| 分发（设计稿 §11 的风险） | 产物上没有隔离属性；`spctl --assess --type execute` 的评估是 rejected。本机 `open` 启动多次均不被拦；拷到别的 Mac 会带上隔离属性而被拦，需在目标机上重新构建 |
| 键盘焦点 | 判据是“带输入框的对照窗口还在不在收按键”（每次发一下 Shift，对任何程序无害）。三种启动方式（后台 `open -g`、前台 `open`、直接运行可执行文件）下，对照窗口都照常收到按键、面板不是 key 窗口；拖动后同样；点标题行后面板成为 key 窗口并收到按键。修复前后台启动一次就把按键抢走（对照窗口 0 条、小组件 2 条） |

**第二批：需要真实输入（冒烟 B）。屏幕解锁后执行，最终构建上 39 项通过，0 失败，0 未验。**

做法：向系统注入真实的鼠标、键盘事件，后台启动（`open -g`；登录项没有实际添加，推断同为后台方式启动）。每一步都有自检——注入前确认目标位置属于小组件，
`Esc` 只在面板持有键盘焦点的证据成立时才发，结束时鼠标归位、清掉测试留下的偏好与缓存。
期望值由 Python 脚本按 ps1 的规则从 JSON 独立复算。

| 场景 | 覆盖 | 结果 |
|---|---|---|
| S4 | 辅助功能接口读到的卡片与 chip 文本和 JSON 逐项一致（25 条）；标题文字、关闭按钮（读屏标签“关闭”）在 | 3/3 |
| S2 | 首启位置在主屏右上角；点标题文字落在小组件上（不穿透）；后台启动后最前面的程序不变、面板不是 key 窗口；拖动 −300/+100，高度不变、整个在屏幕内、位置已存；拖动后最前面的程序不变、面板不是 key 窗口 | 12/12 |
| S3 交互 | 点标题行发起查询、不挪窗口、最前面的程序不变、面板成为 key 窗口；停在 chip 上出现提示窗口、移开后消失；点内容区折叠为 58 高、左上角不动、内容不可读、chip 仍在、状态已存；折叠态点标题行展开并发起查询、状态已存 | 17/17 |
| S3 Esc | 点过小组件后面板持有键盘焦点，发真实的 `Esc` 后进程退出 | 2/2 |
| S6 | 重启后位置与展开状态和关闭前一致；重启（后台启动）后面板不是 key 窗口 | 4/4 |
| S3 × | 点 `×` 后进程退出 | 1/1 |

键盘焦点的 4 条断言是修第 8 个问题时新加的。为确认它们会红，把修复前的行为编成一个临时产物
（拷贝源码，在副本上撤掉两处修复，仓库文件不动）再跑一遍冒烟 B：启动后、拖动后、重启后 3 条“不该成为 key”全部变红，其余 36 条通过。

锁屏期间试过一条替代路径，结论是走不通：把鼠标、键盘事件按进程号直接投给小组件（`CGEventPostToPid`），
不经过系统的事件路由。事件确实发出（坐标正确），小组件对点击、拖动、悬停、Esc 全无反应。
所以“锁屏时系统不向普通程序派发合成输入”这条结论，对直投到进程的事件同样成立。

**第二批的替身：进程内集成测试，49 项通过，0 失败、0 跳过。** `bash macos/tests/run_integration.sh`

把界面源码编进测试程序，在进程内给面板投递真实的 `NSEvent`，走 AppKit 自己的事件路由，不经过窗口服务器。
偏好用内存版存储，缓存和日志落在临时目录，不在用户的偏好、缓存、日志目录里留任何文件。
它替代不了第二批，但把交互逻辑里能出问题的地方先验证了一遍：

| 覆盖 | 结果 |
|---|---|
| 命中测试：标题文字、卡片、内容区空白处、× 各自命中该命中的视图，不穿透出面板 | 4/4 |
| 拖动：窗口跟手（右 200 下 100）、不改高度、结束时存下左上角锚点、不算点击 | 6/6 |
| 点标题行：立即显示“查询中…”、发起新查询、完成后恢复 chip、窗口不动 | 4/4 |
| 悬停提示的文字映射：悬停在某枚 chip 上得到该订阅的提示，悬停在标题文字上得到“更新于 … · 2/3” | 3/3 |
| 点内容区：折叠为 58 高、左上角不动、数据块隐藏、标题行仍在、状态已存 | 5/5 |
| 折叠态点标题行：展开、左上角不动、同时发起新查询、数据块恢复、状态已存 | 5/5 |
| 点 ×：面板关闭、请求退出、关闭时存位置 | 3/3 |
| 键盘焦点：启动后面板不是 key 窗口、面板设为不自动成为 key、拖动标题行后不是 key、点标题行后是 key | 4/4 |
| Esc：真实的按键事件送到面板 → 面板关闭、请求退出（面板拿不到 key 状态时，脚本改测 `cancelOperation:` 命令派发这后半段） | 2/2 |
| 查询在途时点标题行：不改显示、不重复发起（对照条件：点下去时首个查询确实没回来） | 3/3 |
| 排版（样例数据）：最后一块的底边加下内边距等于内容高度、各块实排间距与卡片内边距符合声明、换行的文字不被自己的框裁掉 | 4/4 |
| 排版（长文本：超长订阅名、明细、维度名）：同上，并确认订阅名确实换成了多行 | 5/5 |

锁屏期间跑这个脚本时面板拿不到 key 状态，真实 Esc 按键那一条跳过，脚本改测命令派发；解锁后再跑，面板点过标题行后
拿得到 key 状态，测的就是真实按键。上面的 49 项是解锁后的结果。

**S4 的进程内替身**：外部进程经辅助功能接口读到的文字，就是各视图辅助功能方法的返回值。
在进程内直接调这些方法，把结果按同样的格式转储，交给独立实现的核对脚本
（Python，按 ps1 的规则从 JSON 复算每条应显示的文字，不调用小组件的代码）：真实数据 25 条、含失败订阅的样例 13 条，逐条吻合。
“外部进程经辅助功能接口能读到这棵树”这一段，已在冒烟 B 里验到。

**断言的灵敏度（变异检查）**：新增的断言里有几条是对现有行为的回归保护，一写就绿。
为了确认它们能红，逐个把生产代码改坏一处再跑集成测试，每次改完从备份逐字节恢复：

| 改坏的地方 | 结果 |
|---|---|
| 悬停提示不再区分 chip（恒答整体提示） | 抓到，2 项变红 |
| 查询在途时不再跳过 | 抓到，2 项变红（显示变了；日志多出一条查询） |
| 标签高度少算 6pt | 抓到，列出每个被裁的标签及“需要多少、实有多少” |
| 按 1.5 倍宽度算换行高度（少算行数） | 抓到，2 项变红 |
| 算高度与摆位置一致地漏掉首块间距 | 抓到（表现为“间距 0 ≠ 8”） |
| 冒烟 B 换成修复前的构建（面板自动成为 key、按下即成为 key） | 抓到，3 项变红（启动后、拖动后、重启后面板成了 key 窗口） |

### 冒烟中发现并修掉的问题

1. 70pt 最小内容区把标题行也算了进去：首次启动高度是 92，应为 128。
2. 位置按左下角记忆会让“折叠后重启”长出屏幕顶，改为左上角锚点。
3. 启动时把窗口召回屏内后，没有把新位置存回。
4. 骨架阶段：铺满面板的毛玻璃视图吞掉了点击（它自己响应了命中测试），改为不参与命中。
5. 折叠态点标题行只刷新、不展开。ps1:641-644 是“先展开、再刷新”。由进程内集成测试发现。
6. 窗口偏矮 8pt，最后一张卡片的下边框和下内边距被裁掉：算总高度时不给首块加上间距，摆位置时却加了。
   由离屏渲染的图看出，由集成测试的排版断言定位并防回归；两边合并成同一个函数后修复。
7. 找不到查询脚本且有缓存时，橙字横幅和红字提示的第一行把同一句话连着写了两遍。
   由离屏渲染的图看出；改为查找目录并进红字提示的第一行，横幅不画。
8. 后台启动（登录项）时把键盘焦点从用户正在用的程序手里抢走，拖动时也抢。原因：`NSPanel` 默认一露面就自动成为 key 窗口，
   初版又是在鼠标按下时就成为 key。由“对照窗口谁在收按键”的探针发现；改为面板不自动成为 key 窗口，只在松开且判定为点击时
   才成为 key，三种启动方式与拖动、点击复测通过。早先“启动不抢焦点”的说法只对了一半：最前面的程序确实没变，但按键被抢走了。

### 冒烟脚本与测试工具入库

测试完成之后，按用户要求把 `/tmp` 下的一次性冒烟脚本与探针整理进 `macos/tests/tools/`。小组件本体的代码没有动。
怎么跑、会对机器做什么、怎么确认断言可信，见该目录的 `README.md`。

**整理时做了什么**

- 入库五个脚本（冒烟 A、冒烟 B、键盘焦点核对、脱机自测、离屏渲染）、共用库 `lib.sh`、四个小工具（`envcheck`、`probe`、`typist`、`snapshot`）
  和核对脚本 `check_s4.py`。一次性用的调查探针没有搬
- 去掉写死的值：屏幕尺寸、菜单栏高度开跑时由 `envcheck` 读；包标识、进程名、版本号从 `macos/Info.plist` 读；临时目录每次新建
- 用户状态先备份后还原。用户已经开始用这个小组件，测试不能再"跑完清理"：三个会动小组件的脚本开跑时备份偏好域、运行日志、磁盘缓存，
  结束时还原，原先在运行就重新打开。每一次真机验证之后，都把偏好域的导出与测试前逐字节比对过
- 冒烟 A 的十条几何断言在"显示器休眠并锁屏"的状态下一起变红，查出是窗口服务器把新建窗口的矩形缩小之后才报出来。
  加了开跑前的坐标标定与换算，这种状态下几何断言带 2 像素容差并写明"矩形是换算回来的"（指南坑 35）
- 对照窗口不再带输入框，只记修饰键与 Esc：测试期间有人误打进来的字既不显示也不进日志
- 新增脱机自测 `selftest.sh`：共用库里只做算术的裁定逻辑、窗口坐标换算、几何断言的容差、核对脚本、用户状态的备份与还原

**入库后的验证（2026-11-28）**

| 项 | 结果 |
|---|---|
| 脱机自测 `selftest.sh` | 138 条通过，0 失败 |
| 共用库的变异检查 | 把 `lib.sh` 逐处改坏（41 处），每一处都被自测报出。中间几轮各有活下来的，逐个读过：真缺断言的补了三条（一个订阅都没有不算成功；容差要两边都验；计数格式不对不算成功）；测试助手的毛病修了；两个改了也到不了或与别处重复的变异体换成了别的。最后那一处起初判成"等价"，细看并不等价 |
| 冒烟 A（锁屏、显示器休眠） | 三轮。第一轮 37 过 12 失败：十条几何断言因矩形被缩小而变红，另有一条正则、一条计数；加了标定与换算后第二轮 45 过 2 失败，都在 `data` 用例——查询只要零点几秒，脚本读到窗口时数据已经到了；把启动后的轮询从 0.25 秒加密到 0.05 秒、没观察到时改记存疑之后，第三轮 49 项通过，0 失败、0 存疑、0 中断。之后又动过三处（前置检查提到建临时目录之前、一条断言的措辞、注释），最终版上第四轮 49 项通过，0 失败、0 存疑、0 中断 |
| 存疑分支 | 让小组件带着缓存启动，`data` 用例记 1 条存疑，退出码 0 |
| 冒烟 A 的断言见过红 | 把默认位置的边距从 16 改成 32，召回的两条断言变红（x 是 1558，上边缘是 62），退出码 1。按 `README.md` 里写的命令原样跑过 |
| 离屏渲染 `snapshot.sh` | 4 项通过：11 张图、两份显示文本与 JSON 核对、一份与录下的样例逐字一致 |
| bash 3.2 的写法 | 静态检查 0 命中（检查器自身用四类故意写错的样本验过，四类都报） |
| 前置检查的拒绝路径 | 锁屏时冒烟 B 与键盘焦点核对各报"屏幕处于锁定状态"、退出码 3；把副本里的锁定检查去掉后，两者在显示器休眠时报"主显示器处于休眠状态"、退出码 3。四种拒绝都不建临时目录、不碰用户状态 |
| 调用的命令都有定义 | 五个脚本里命令位置上的词都是 bash 内建、系统命令、共用库或本脚本里的函数、`probe` 的子命令。检查器自带六处写错的样本，全部报出、没有误报 |
| 仿真环境里走通流程 | 把冒烟 B 与键盘焦点核对拷到临时目录，在共用库之后注入一批替身（假的窗口矩形、运行日志、偏好、对照窗口，`HOME` 换成临时目录），从第一段走到汇总行：39 项、28 项全部通过，输出里没有 shell 层面出错的迹象。这层仿真自己见过红：故意改坏三处（拖动的位移、期望的结论、一处调用打错名字），分别报出 1 条、3 条失败和一行 `command not found`。它只说明脚本与共用库、`probe` 约定之间的配合是通的，代替不了真机 |

**需要真实输入的三项没有在入库后的版本上真跑过**：冒烟 B、键盘焦点核对、冒烟 B 的断言见过红。它们要求解锁的屏幕，入库期间屏幕一直锁着、显示器休眠。
这三项只在入库前用 `/tmp` 下的一次性脚本跑通过（结果见上文"冒烟结果"）。入库时对它们做的改动——从 `Info.plist` 读进程名、
启动前做坐标标定、前置检查提前并新增"显示器休眠就拒绝"、对照窗口去掉输入框——经过的是上表最后三行：逐行复核、静态检查、拒绝路径与仿真流程的实跑。
解锁后各跑一次的命令（人不在电脑前时跑）：

```bash
bash macos/tests/tools/smoke_b.sh       # 期望 39 项通过
bash macos/tests/tools/focus_check.sh   # 期望 28 项通过
```

显示器亮着时（标定比例为 1、几何断言不带容差）的冒烟 A 同样没有在入库后的版本上跑过；入库前在同一状态下通过过。

### 留给用户手验

- 观感：毛玻璃底、阴影、真实屏幕上的清晰度。本会话宿主没有屏幕录制权限，截不了图；
  排版与配色已用离屏渲染的图看过（见“其它核实”），剩下的是离屏渲染里看不到的部分。
- 设计稿 S2 写的“点小组件后原 App 的光标不丢”，实测只对了一半：启动和拖动后原程序照常收到按键；点过标题行或内容区后，
  键盘焦点留在小组件上，直到点别处才回去（`Esc` 靠它才关得掉，Windows 版点了小组件之后也是这样）。
  如果不希望点一下刷新就把按键“吞掉”，可以改成“鼠标移出面板就交还键盘焦点”——属于行为变更，等你的意见。
- `macos/glmu_widget.swift` 已有 1150 多行，要不要拆（视图、查询调度、控制器各一个文件）。
- 能盖在全屏应用之上（设计稿 §10 ③）。
- Finder 里真双击启动（S8）。
- 两个平台共有的一处小瑕疵，要不要一起改：订阅查询失败时档位是空的，标题仍拼出一对空括号
  （`● 02-zhengtong-glm-flash  〔〕`）。ps1:198 无条件拼括号，Mac 版按对齐保持一致。
- 订阅多时窗口高过屏幕（见 README 的已知限制）：是否加“限高 + 滚动”或折叠单个卡片。
  Windows 版在这种情况下的表现本机没法核实，属于新增功能，不在本次范围内。

## 计划自审

- 设计稿覆盖：§4 架构 → Task 4；§5 组件 → Task 4/5/7；§6 数据流 → Task 5/6；§7 错误处理 → Task 6；§8 测试 → 各 Task 的断言 + Task 9；§9 影响面 → 文件结构一致；§10 待核实 → Task 4 Step 4 与 Task 9。
- 占位符：无。类型一致：`WidgetState`、`ChipInfo`、`QueryFailure` 的字段名在 Task 间一致（`QueryFailure` 取代了计划初稿里的 `QueryOutput`，见执行记录）。

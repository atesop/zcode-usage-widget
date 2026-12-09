# glmu — GLM Coding Plan 用量查询

一行命令查看智谱（bigmodel.cn）GLM Coding Plan 套餐用量，覆盖三个限额维度：

- 周额度
- 5 小时滚动窗口
- 订阅周期额度池（含分模型用量明细）

支持多 Profile 一键并发总览，并附带桌面悬浮小组件（Windows、macOS 各一版，行为对齐）。

自 v1.1 起，总览尾部追加**"API 余额"分区**：按量计费的 API 服务余额一并展示
（DeepSeek 与 aicodewith 均为实查；aicodewith 走主站平台查询接口）。

## 目录结构

```
├── glm_usage_query.py    # 单 Key 用量查询（纯文本 / Markdown 输出）
├── glm_usage_all.py      # 多 Profile 用量一键总览（终端排版 / JSON 输出）
├── balance_providers.py  # API 余额服务商适配层（识别 / 去重 / 查询）
├── tests/                # 单元测试（python3 -m unittest discover tests）
├── windows/
│   ├── glmu_widget.ps1   # Windows 悬浮小组件（WPF，置顶可拖动，可停靠屏幕角落）
│   └── glmu_widget.vbs   # 双击启动器（隐藏控制台窗口，等待 WSL 就绪）
└── macos/
    ├── glmu_model.swift   # 纯逻辑：JSON 解码、派生规则、展示状态机、状态与缓存、几何规则
    ├── glmu_widget.swift  # 界面与调度：悬浮面板、卡片与 chip、查询子进程、状态记忆
    ├── build.sh           # 编译 + 组包 + ad-hoc 签名，产出 dist/glmu-widget.app（不入库）
    ├── Info.plist         # 包标识、无 Dock 图标、最低系统版本
    └── tests/
        ├── test_model.swift      # 纯逻辑断言
        ├── run.sh                # 编译并运行断言
        ├── test_widget.swift     # 进程内集成测试：给面板投递鼠标事件，验证拖动、点击、折叠、关闭
        ├── run_integration.sh    # 编译并运行集成测试
        └── tools/                # 真启动的冒烟脚本与测试工具（说明见该目录的 README）
```

## 环境要求

- Python 3.8+，仅标准库，无需 `pip install` 任何依赖
- Windows 小组件需要 WSL2：小组件通过 `wsl.exe` 调用 WSL 内的 Python 脚本取数
- macOS 小组件需要命令行工具（提供 `swiftc`，`xcode-select --install`）与系统自带的 `/usr/bin/python3`

## 快速开始

### 1. 单 Key 查询

```bash
export ANTHROPIC_API_KEY=<你的智谱 API Key>   # GLM Coding Plan 订阅对应的 Key
python3 glm_usage_query.py                    # 纯文本输出
python3 glm_usage_query.py --markdown         # Markdown 表格输出
```

查询失败（Key 无效、非 Coding Plan 套餐、网络异常等）时向 stderr 输出错误并返回退出码 1。

### 2. 多 Profile 总览

```bash
python3 glm_usage_all.py               # 默认扫描 ~/.claude/profiles 下文件名含 glm-flash 的 *.json
python3 glm_usage_all.py -p glm        # 自定义文件名匹配关键字
python3 glm_usage_all.py -d <目录>     # 自定义 profile 目录
python3 glm_usage_all.py --json        # JSON 输出（供程序调用，如 Windows 小组件）
```

输出说明：

- 进度条与百分比按已用量配色：<60% 绿、60%~85% 黄、≥85% 红
- 存在已用 ≥80% 的维度时，末尾输出"接近限额"汇总提醒
- 非终端或设置 `NO_COLOR` 时自动关闭颜色
- 退出码：GLM 查询与余额查询全部成功为 0，任一失败为 1

### API 余额分区

总览在 GLM 各订阅之后展示独立"API 余额"分区：

```
API 余额
◆ aicodewith ¥171.90（充值 171.90 · 赠送 0.00）
◆ deepseek   ¥168.92（充值 168.92 · 赠送 0.00）
```

- **服务商识别**：按 profile 的 `ANTHROPIC_BASE_URL` 域名后缀匹配（`*.deepseek.com` /
  `*.aicodewith.ai` 等），文件名仅作展示；无 base_url 或域名未注册的 profile 不参与
- **账户去重**：同服务商 + 同 token（sha256 指纹）只查询并展示一次（账户级余额）
- **DeepSeek**：调用官方只读接口 `GET api.deepseek.com/user/balance`，展示币种、
  总额、充值额、赠送额（支持 CNY/USD 符号映射）
- **aicodewith**：调用主站平台查询接口 `GET aicodewith.ai/api/v1/balance`（Bearer，
  官方文档 docs.aicodewith.ai/zh/docs/developer-platform-auth）；充值额按
  `balance - bonus_balance` 十进制推导（负值兜 0），`kind` 产生 `balance`
- **查询降频缓存**：余额结果本地缓存于 `~/.cache/glmu/balance-cache.json`（权限 600、
  不含 token）——成功条目 16 分钟内复用、失败条目 5 分钟内不重试。背景：aicodewith
  官方限流口径为每 key 10 秒 1 次，且实测触发 429 后还有约 15 分钟的惩罚窗口
  （`x-ratelimit-reset` 指向重置点），小组件每分钟轮询必须由缓存挡住，否则持续 429；
  GLM 用量查询不受影响，仍按刷新周期实时查询
- `--json` 输出增加 `balances` 数组（`{name, ok, kind, currency, total, granted,
  topped_up, error}`，`kind` 当前仅产生 `balance`；`placeholder` 为历史占位取值、
  仅旧数据中出现，消费方应容忍），纯增量字段，旧消费方不受影响

### 3. Windows 悬浮小组件

```text
双击 windows/glmu_widget.vbs 即可启动（启动后自动执行首次查询）
```

- **开机自启**：`Win+R` → 输入 `shell:startup` → 回车，把 `glmu_widget.vbs` 的快捷方式放进去
  （登录时 WSL 可能尚未就绪，启动器最多等待约 60 秒）
- **角落停靠**：启动时带 `-Dock BottomLeft` 可把小组件贴死在屏幕左下角（另可选 `BottomRight` /
  `TopLeft` / `TopRight`）。按**小组件所在显示器**的工作区计算（启动即停靠时取记忆位置所在屏，
  即常用屏）——任务栏在该屏顶部时工作区底边即屏幕底边，停靠后与其他窗口互不遮挡。
  停靠选择会记忆，之后不带参数启动也自动恢复停靠；
  按住标题栏拖动即解除停靠，或显式传 `-Dock None` 恢复自由悬浮。vbs 启动器参数原样透传，
  快捷方式目标可写 `wscript.exe "...\windows\glmu_widget.vbs" -Dock BottomLeft`
- **自动刷新**：默认每 60 秒静默查询一次（启动即查首次；`-AutoRefreshSec <秒>` 可调，`0` 关闭），
  刷新期间不打扰状态栏显示
- **状态栏摘要**：标题栏右侧常驻显示各订阅 5 小时窗口已用百分比，每个订阅一枚**身份色圆角 chip**
  （底色与展开卡片同色系、按订阅名哈希稳定取色，三个订阅互不相同），chip 内**上下两行**：
  上行为简写 `01-w`/`02-z`（序号 + 首字母，统一蓝色），下行为百分比（按已用阈值绿/黄/红着色）；
  无该维度的订阅收起下行只显示简写，查询失败下行标 `✗`；悬停 chip 可看该订阅剩余额度与重置点，
  悬停整体可看更新时间
- **状态栏余额 chip**：订阅 chip 之后为每个 API 账户追加一枚余额 chip（身份色规则同订阅 chip）：
  上行服务商名**前两字母**（`de`/`ai`，防止 chip 过宽；完整名悬停可见），下行 `{币种符号}{总额}`
  两位小数（如 `¥168.92`）；余额查询失败下行标红 `✗`；悬停可看完整余额（含充值/赠送）。
  历史 `placeholder` 条目与旧版 JSON（无 `balances` 字段）不追加 chip
- **API 余额卡片**：展开区尾部展示"API 余额"卡片（deepseek / aicodewith 均实查余额）；
  旧版本 JSON（无 `balances` 字段）自动跳过，不报错
- **交互**：
  - 点击标题栏 → 手动刷新（折叠状态下点击 → 展开并刷新）
  - 点击内容区 → 折叠为标题药丸
  - 按住标题栏拖动 → 移动窗口（位移 >3 DIP 判定为拖动）；停靠态下拖动即解除停靠
  - `Esc` 或 `×` → 关闭
- 窗口置顶、无边框；位置、折叠状态与停靠选择记忆在 `%LOCALAPPDATA%\glmu_widget.json`
- 重复启动不会开出第二个窗口，而是把已有窗口弹到前台
- 停靠态下折叠/展开或每轮刷新导致高度变化时自动重贴角（停靠边钉死不留缝）；
  显示器插拔/切换主屏时停靠态重贴角、自由态窗口漂出可见区则召回工作区右上角

### 4. macOS 悬浮小组件

原生 AppKit 小应用：Swift 源码用系统自带的 `swiftc` 编译，无第三方依赖。显示内容、配色规则与文案和 Windows 版对齐：
标题行的身份色 chip 与余额 chip、订阅卡片与"API 余额"卡片、点击折叠、拖动、60 秒刷新、位置与折叠记忆。
排版尺寸大多取自 Windows 版；标题行的四个间距比它紧 2–4pt，原因见下面"余额"一条。
制作流程、可照搬的做法和踩过的坑记在 `docs/macos-floating-widget-guide.md`，换一种数据源可以照着复刻。

```bash
bash macos/build.sh                   # 编译并签名，产出 macos/dist/glmu-widget.app（不入库）
open macos/dist/glmu-widget.app       # 启动；也可以在 Finder 里双击
bash macos/tests/run.sh               # 纯逻辑断言，不需要界面
bash macos/tests/run_integration.sh   # 进程内集成测试：会短暂显示一个面板，不联网、不碰真实配置
bash macos/tests/tools/selftest.sh    # 冒烟脚本与工具自己的脱机自测，不启动小组件
bash macos/tests/tools/smoke_a.sh     # 真启动冒烟，不需输入、锁屏时也能跑：会反复关闭、重启小组件，3 到 4 分钟
bash macos/tests/tools/smoke_b.sh     # 真启动冒烟，注入鼠标键盘输入（需已解锁）：拖动、点击、Esc、显示文本核对
```

两套冒烟开跑前会备份小组件的偏好、日志、缓存，结束后还原；小组件原先在运行就重新打开。需要真实输入的那套以及
键盘焦点的端到端核对（`focus_check.sh`）还要求已解锁、终端有辅助功能权限，并且人不在电脑前：它们会移动鼠标、抢键盘焦点。
详见 `macos/tests/tools/README.md`。

- **开机自启**：系统设置 → 通用 → 登录项，把 `glmu-widget.app` 加进"打开时打开"
- **交互**：点标题行手动刷新（折叠状态下点击 → 展开并刷新）；点内容区折叠；按住标题行拖动；
  `Esc` 或 `×` 关闭；悬停 chip 看该订阅的剩余与重置时间，悬停余额 chip 看完整余额或失败原因，
  悬停标题行上 chip 之间的空隙看更新时间、订阅成功数和各 chip 的提示
- **余额**（与 Windows 版同一套规则）：
  - 标题行在订阅 chip 之后，为每个 API 账户追加一枚余额 chip，身份色按服务商名取。上行是服务商名的
    前两个字符（`de` / `ai`，完整名在悬停提示里），下行是两位小数的金额（如 `¥168.92`，不是数字按 `0.00`）；
    余额查询失败时下行是红色 `✗`
  - 展开区末尾多一张"API 余额"卡片：成功条目显示 `¥168.92（充值 168.92 · 赠送 0.00）`，金额按查询结果
    的原文；查询失败的条目红字显示原因；旧数据里的占位条目暗色显示原因，也不出 chip
  - 查询结果里没有 `balances`（旧版脚本、升级前写下的缓存）时，不出余额 chip、不画余额卡片，其余照常
  - 标题行放不下的 chip 不画，逐枚判断；没画出来的 chip，提示仍在整体悬停提示里，界面上没有别的提示。
    本机常见的"2 个订阅 + 2 个余额账户"带"缓存"小标时也放得下，为此标题行比 Windows 版紧一点：
    chip 左右内边距 6→4、chip 间距 5→3、标题后 10→6、关闭按钮前 6→2。
    例外是两个余额都过了 ¥1000：这时带"缓存"小标会少画最后一枚余额 chip（不带小标，或只有一个过千，都放得下）
- **键盘焦点**：启动和拖动都不抢，正在别的程序里打的字照常落在原处。
  点过标题行或内容区后键盘焦点在小组件上，`Esc` 因此可用（与 Windows 版一致）；点别处即回到原来的程序
- **自动刷新**：默认每 60 秒静默查询一次（启动即查首次），
  `defaults write com.glmu.widget autoRefreshSec -int 0` 关闭；单次查询超过 25 秒强制结束
- **失败处理**：查询失败时保留上一次成功的数据，标题旁标橙色"缓存"，内容区顶部写原因；
  首次启动就失败、没有数据可回退时，原因写在标题行和内容区；所有订阅都失败时不覆盖缓存。
  缓存在 `~/Library/Caches/glmu-widget/last.json`
- **查询脚本定位**：从 `glmu-widget.app` 所在目录向上最多找 3 层目录里的 `glm_usage_all.py`
  （留在仓库的 `macos/dist/` 下即可）。`.app` 被挪出仓库时显式指定完整命令，改后重启生效：

  ```bash
  defaults write com.glmu.widget queryCommand "/usr/bin/python3 /完整路径/glm_usage_all.py --json"
  defaults delete com.glmu.widget queryCommand      # 恢复默认
  ```

- **状态记忆**：窗口位置（以左上角为锚点）、折叠状态、刷新间隔、命令覆盖都存在偏好域
  `com.glmu.widget`（`defaults read com.glmu.widget` 可看）。窗口漂出所有屏幕的可见区时召回主屏右上角
- **运行日志**：`~/Library/Logs/glmu-widget.log`，每次启动一行、每次查询一行，超过 256 KB 清空。
  不记录覆盖命令的原文，代理变量只记有无
- **重复启动**不会开出第二个窗口，而是把已有窗口提到前面
- **与 SwiftBar 插件共存**：两者各自查询，互不影响

**已知差异：联网走不走代理取决于启动方式。** 小组件自己不发网络请求，查询脚本的子进程继承小组件的环境：

- 从 Finder 双击或由登录项启动：环境里没有代理变量，Python 按**系统代理设置**联网
- 从终端启动（`open macos/dist/glmu-widget.app`）：`open` 会把终端的环境变量传给小组件。
  若 `.zshrc` 里导出了 `http_proxy` / `https_proxy` / `no_proxy`，子进程会沿用它们

所以"终端里启动能出数据"不完全等价于双击启动。启动日志里的 `代理变量=有/无` 记录了当次的实际情况；
要按双击的效果验证，先清掉代理变量再启动：

```bash
env -u http_proxy -u https_proxy -u no_proxy -u HTTP_PROXY -u HTTPS_PROXY -u NO_PROXY \
  open macos/dist/glmu-widget.app
```

## 配置说明

密钥有两种提供方式，均不进入本仓库：

1. **环境变量**：`ANTHROPIC_API_KEY`（单 Key 查询 `glm_usage_query.py` 使用）
2. **Profile 文件**：`~/.claude/profiles/*.json`，文件内任意嵌套层级存在
   `ANTHROPIC_AUTH_TOKEN` 或 `ANTHROPIC_API_KEY` 字段即可被 `glm_usage_all.py` 识别

## 安全说明

- API Key / Token 仅从环境变量与本地 profile 文件读取，任何输出中都不会打印明文
- 用量查询调用智谱官方只读监控接口、余额查询调用 DeepSeek 官方只读接口与
  aicodewith 主站平台只读查询接口，均不产生扣费或配置变更

## 已知限制

- 小组件的查询命令默认从脚本自身位置（`\\wsl.localhost\<发行版>\...\windows`）自动推导，
  要求仓库位于 WSL 文件系统内；若把 `glmu_widget.ps1` 拷到 Windows 本地磁盘运行，
  需通过 `-WslCommand` 显式指定查询命令
- 停靠取"小组件所在显示器"的工作区（多显示器下贴到常用屏的角落）；
  自由态的漂出召回仍以主屏工作区为准
- `glmu_widget.ps1` 必须保存为 **UTF-8 with BOM**（PowerShell 5.1 中文兼容），
  修改本文件时注意保留 BOM
- macOS 小组件是本机构建、ad-hoc 签名的产物，系统对它的 Gatekeeper 评估是 rejected
  （`spctl --assess --type execute macos/dist/glmu-widget.app`）。本机构建的不带隔离属性、照常启动；
  拷到别的 Mac 上会被拦，换机器请在目标机上重新执行 `macos/build.sh`
- macOS 小组件没有角落停靠（Windows 侧该功能已停用，不先于 Windows 实现）；
  最低系统版本设为 macOS 13.0，只在 macOS 27.2 上实测过
- macOS 小组件的窗口高度随订阅数和维度数增长，不做滚动（三个订阅约 480pt；有余额时再加一张余额卡片，两个账户 68pt，每多一个账户多 17pt）；
  订阅更多时会高过屏幕，底部的订阅看不到

## 许可证

[MIT](LICENSE)

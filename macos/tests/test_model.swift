// glmu_model.swift 的纯逻辑断言
// 约定：不依赖测试框架，纯手写断言；全部通过退出码 0，任一失败退出码 1
// 运行：bash macos/tests/run.sh
import Foundation

@main
struct TestRunner {
    static var passed = 0
    static var failed = 0

    /// 断言相等：失败时打印期望值与实际值
    static func expect<T: Equatable>(_ name: String, _ got: T, _ want: T) {
        if got == want {
            passed += 1
        } else {
            failed += 1
            print("FAIL \(name)\n     期望: \(want)\n     实际: \(got)")
        }
    }

    /// 断言条件成立
    static func expectTrue(_ name: String, _ condition: Bool) {
        expect(name, condition, true)
    }

    static func main() {
        // 关闭 stdout 缓冲：进程意外崩溃时，已失败的条目也不会丢
        setvbuf(stdout, nil, _IONBF, 0)
        // ---- 数据契约与输出校验 ----
        testClassifyValidJson()
        testClassifyEmptyStdout()
        testClassifyLeadingWhitespaceBeforeBrace()
        testClassifyNotJsonHead()
        testClassifyParseFailed()
        testDecodeLenientPct()
        testDecodeMissingOptionals()
        testDecodeProfileFailureIsolated()
        testDecodeBalances()
        testTailLineAndHeadSnippet()
        // ---- 派生规则 ----
        testShortLabel()
        testAccentHex()
        testPctColorHex()
        testFormatPct()
        testFormatReset()
        testWindowRow()
        testChipInfo()
        testStatusTooltip()
        testBalanceTexts()
        testBalanceChipInfo()
        testBalanceChipsInTitleRow()
        testBalanceLines()
        // ---- 失败文案与展示状态机 ----
        testFailureText()
        testLoadInitialState()
        testBeginQuery()
        testApplyQuerySuccess()
        testApplyQueryFailure()
        testDisplayStarting()
        testDisplayQuerying()
        testDisplayFailure()
        testTitleTooltip()
        // ---- 状态、缓存、脚本定位 ----
        testStateRoundtrip()
        testStateCorruption()
        testCacheOverwriteRule()
        testCacheSaveLoad()
        testCacheWithBalances()
        testLocateQueryScript()
        // ---- 几何、日志、环境 ----
        testFrameKeepingTopLeft()
        testHasUsableOverlap()
        testDefaultOrigin()
        testWidgetLog()
        testHasProxyVariables()
        // ---- 查询命令、内容区提示、日志、拖动判定 ----
        testResolveQuerySetup()
        testContentNotice()
        testBannerText()
        testBeginInitialQuery()
        testLogMessages()
        testDragTracker()
        // ---- 子进程读取、限时等待、单实例、找不到脚本的初态 ----
        testDrainPipes()
        testWaitUntil()
        testSingleInstanceLock()
        testInitialStateScriptMissing()
        // ---- 位置记忆的锚点 ----
        testWindowAnchor()
        // 新增用例的调用登记在此行之上
        print("断言结果：通过 \(passed)，失败 \(failed)")
        exit(failed == 0 ? 0 : 1)
    }

    // MARK: - 数据契约与输出校验

    /// 字段齐全的样例：形态与 glm_usage_all.py --json 的真实输出一致，第二个订阅为失败态
    static let sampleJSON = """
    {
      "queried_at": "2026-11-28 00:30:32",
      "pattern": "glm-flash",
      "results": [
        {
          "name": "01-wanghao-glm-flash-bigmodel",
          "ok": true,
          "level": "max",
          "rows": [
            {"name": "订阅周期额度池", "pct": 4, "extra": "共 4000 · 剩 3803", "reset": "2026-12-01 15:05", "details": "glm-4.6=197"},
            {"name": "5 小时窗口", "pct": 11, "extra": "剩 89%", "reset": "2026-11-28 01:15", "details": ""}
          ],
          "error": ""
        },
        {
          "name": "02-zhengtong-glm-flash",
          "ok": false,
          "level": "",
          "rows": [],
          "error": "HTTP 401：token 无效"
        }
      ]
    }
    """

    /// 合法 JSON 应解出全部字段：抓键名映射写错、行丢失
    static func testClassifyValidJson() {
        guard case .success(let p) = classifyOutput(stdout: sampleJSON, stderr: "") else {
            expectTrue("合法 JSON 应判为 payload", false)
            return
        }
        expect("queried_at 映射", p.queriedAt, "2026-11-28 00:30:32")
        expect("pattern 映射", p.pattern, "glm-flash")
        expect("订阅数量", p.results.count, 2)
        let first = p.results[0]
        expect("订阅名", first.name, "01-wanghao-glm-flash-bigmodel")
        expect("订阅成功标记", first.ok, true)
        expect("档位", first.level, "max")
        expect("维度行数量", first.rows.count, 2)
        let win = first.rows[1]
        expect("维度名", win.name, "5 小时窗口")
        expect("已用百分比", win.pct, 11)
        expect("剩余文案", win.extra, "剩 89%")
        expect("重置时间", win.reset, "2026-11-28 01:15")
        expect("分模型明细为空串", win.details, "")
        expect("订阅周期额度池的明细", first.rows[0].details, "glm-4.6=197")
        let second = p.results[1]
        expect("失败订阅的标记", second.ok, false)
        expect("失败订阅的原因", second.error, "HTTP 401：token 无效")
        expect("失败订阅无维度行", second.rows.count, 0)
    }

    /// stdout 为空：应判空响应并带出 stderr 末行，抓"把空输出当成功"或"原因丢失"
    static func testClassifyEmptyStdout() {
        guard case .failure(.empty(let tail)) = classifyOutput(stdout: "  \n", stderr: "错误: 未找到 profile\n最后一行") else {
            expectTrue("空输出应判为 empty", false)
            return
        }
        expect("空响应附带的 stderr 末行", tail, "最后一行")
    }

    /// 输出前有空白再接 { 仍应判成功：抓"未先去首尾空白就判断开头"
    static func testClassifyLeadingWhitespaceBeforeBrace() {
        guard case .success = classifyOutput(stdout: "\n  " + sampleJSON, stderr: "") else {
            expectTrue("前导空白后的 JSON 应判为 payload", false)
            return
        }
        expectTrue("前导空白后的 JSON 应判为 payload", true)
    }

    /// 不以 { 开头：应判非 JSON 并给出折叠换行、截到 120 字符的开头
    static func testClassifyNotJsonHead() {
        let out = "Traceback (most recent call last):\n" + String(repeating: "x", count: 200)
        guard case .failure(.notJson(let head)) = classifyOutput(stdout: out, stderr: "") else {
            expectTrue("非 JSON 输出应判为 notJson", false)
            return
        }
        expect("非 JSON 输出的开头长度", head.count, 120)
        expectTrue("非 JSON 输出的开头不含换行", !head.contains("\n"))
        expectTrue("非 JSON 输出的开头保留原文", head.hasPrefix("Traceback (most recent call last): xx"))
    }

    /// 以 { 开头但不是合法 JSON：应判解析失败并给出原因
    static func testClassifyParseFailed() {
        guard case .failure(.parseFailed(let message)) = classifyOutput(stdout: "{", stderr: "") else {
            expectTrue("坏 JSON 应判为 parseFailed", false)
            return
        }
        expectTrue("解析失败应给出原因", !message.isEmpty)
    }

    /// 百分比是小数、数字字符串、null、缺失都应接受：抓"严格类型导致整体解码失败"
    static func testDecodeLenientPct() {
        let json = """
        {"queried_at":"t","pattern":"p","results":[{"name":"a","ok":true,"level":"lite","error":"","rows":[
          {"name":"r1","pct":4.5,"extra":"","reset":"","details":""},
          {"name":"r2","pct":"12","extra":"","reset":"","details":""},
          {"name":"r3","pct":null,"extra":"","reset":"","details":""},
          {"name":"r4","extra":"","reset":"","details":""}
        ]}]}
        """
        guard case .success(let p) = classifyOutput(stdout: json, stderr: ""), p.results.count == 1 else {
            expectTrue("宽松百分比应能解码", false)
            return
        }
        expect("小数百分比", p.results[0].rows[0].pct, 4.5)
        expect("数字字符串百分比", p.results[0].rows[1].pct, 12)
        expect("null 百分比按 0", p.results[0].rows[2].pct, 0)
        expect("缺失百分比按 0", p.results[0].rows[3].pct, 0)
        expect("宽松解码下订阅仍成功", p.results[0].ok, true)
    }

    /// 可选字段缺失应回空串而不是解码失败
    static func testDecodeMissingOptionals() {
        let json = """
        {"queried_at":"t","pattern":"p","results":[{"name":"a","ok":true,"rows":[{"name":"r1","pct":1}]}]}
        """
        guard case .success(let p) = classifyOutput(stdout: json, stderr: ""), p.results.count == 1 else {
            expectTrue("缺失可选字段应能解码", false)
            return
        }
        expect("缺失档位回空串", p.results[0].level, "")
        expect("缺失错误原因回空串", p.results[0].error, "")
        expect("缺失剩余文案回空串", p.results[0].rows[0].extra, "")
        expect("缺失重置时间回空串", p.results[0].rows[0].reset, "")
        expect("缺失分模型明细回空串", p.results[0].rows[0].details, "")
    }

    /// 某个订阅结构异常时应只把它降级成失败卡片，其余订阅照常
    static func testDecodeProfileFailureIsolated() {
        let json = """
        {"queried_at":"t","pattern":"p","results":[
          {"name":"good1","ok":true,"level":"max","rows":[{"name":"5 小时窗口","pct":3}],"error":""},
          {"name":"bad","ok":true,"level":"max","rows":"oops","error":""},
          {"name":"good2","ok":true,"level":"lite","rows":[{"name":"周额度","pct":8}],"error":""}
        ]}
        """
        guard case .success(let p) = classifyOutput(stdout: json, stderr: "") else {
            expectTrue("含异常订阅的输出应判为 payload", false)
            return
        }
        expect("订阅数量不变", p.results.count, 3)
        expect("异常订阅被降级为失败", p.results[1].ok, false)
        expectTrue("异常订阅的原因标明解析失败", p.results[1].error.hasPrefix("解析失败"))
        expect("异常订阅保留名称", p.results[1].name, "bad")
        expect("前一个订阅不受影响", p.results[0].ok, true)
        expect("后一个订阅不受影响", p.results[2].ok, true)
        expect("后一个订阅的数据完整", p.results[2].rows[0].pct, 8)
    }

    // MARK: - 余额条目（对齐 ps1:295-342、433-460；字段同 balance_providers.py 的 BalanceEntry）

    /// 带 balances 的查询结果：一个订阅，balances 原样嵌进去
    static func jsonWithBalances(_ balances: String) -> String {
        """
        {"queried_at":"t","pattern":"glm-flash","results":[
          {"name":"01-a","ok":true,"level":"max","rows":[{"name":"5 小时窗口","pct":5,"extra":"剩 95%","reset":"2026-12-10 08:00"}],"error":""}
        ],"balances":\(balances)}
        """
    }

    /// 三个余额条目：成功、真实请求失败、旧数据里的占位。形态同真实输出：金额是字符串，失败条目的金额字段为 null
    static let balancesJSON = """
    [
      {"name":"deepseek","ok":true,"kind":"balance","currency":"CNY","total":"168.92","granted":"0.00","topped_up":"168.92","error":""},
      {"name":"aicodewith","ok":false,"kind":"balance","currency":null,"total":null,"granted":null,"topped_up":null,"error":"余额查询失败：HTTP 429"},
      {"name":"legacy","ok":false,"kind":"placeholder","currency":null,"total":null,"granted":null,"topped_up":null,"error":"余额需网页查询（sk- token 无余额接口）"}
    ]
    """

    /// balances 的解码：抓"增量字段缺失或损坏时拖垮订阅数据""金额被转成数字丢了原文""占位条目被当成失败"
    static func testDecodeBalances() {
        // 没有 balances 字段（旧 JSON）：当没有，订阅数据照常
        let legacy = decode(sampleJSON)
        expect("旧 JSON 没有 balances 字段：当没有", legacy.balances.count, 0)
        expect("旧 JSON 的订阅数据照常", legacy.results.count, 2)

        let payload = decode(jsonWithBalances(balancesJSON))
        expect("余额条目数量", payload.balances.count, 3)
        // 取下标前判长度：条数不对时报断言失败而不是让进程越界崩溃
        guard payload.balances.count == 3 else { return }
        let good = payload.balances[0]
        expect("服务商名", good.name, "deepseek")
        expect("topped_up 映射", good.toppedUp, "168.92")
        expect("总额按原文", good.total, "168.92")
        expect("赠送额按原文", good.granted, "0.00")
        expect("币种", good.currency, "CNY")
        expect("种类", good.kind, "balance")
        expect("成功条目", good.ok, true)
        expect("成功条目没有原因", good.error, "")
        expect("成功条目不是占位", good.isPlaceholder, false)
        let failed = payload.balances[1]
        expect("失败条目", failed.ok, false)
        expect("失败条目金额为 null 回空串", failed.total, "")
        expect("失败条目的原因", failed.error, "余额查询失败：HTTP 429")
        expect("真实请求失败不是占位", failed.isPlaceholder, false)
        expect("旧数据里的占位条目", payload.balances[2].isPlaceholder, true)

        // 字段缺失、为 null、类型不符：回空串与假，不让解码失败
        let sparse = decode(jsonWithBalances(#"[{"name":"x"},{"name":null,"ok":1,"kind":2,"total":12.5}]"#))
        expect("缺字段的条目也能解码", sparse.balances.count, 2)
        guard sparse.balances.count == 2 else { return }
        expect("缺失的 ok 按失败", sparse.balances[0].ok, false)
        expect("为 null 的名称回空串", sparse.balances[1].name, "")
        expect("ok 是非零数字也算成功", sparse.balances[1].ok, true)
        expect("类型不符的文案回空串", sparse.balances[1].kind, "")
        expect("金额不是字符串回空串（契约里金额是字符串）", sparse.balances[1].total, "")

        // balances 为 null、空数组、不是数组：都当没有，订阅数据不受影响
        expect("balances 为 null", decode(jsonWithBalances("null")).balances.count, 0)
        expect("balances 是空数组", decode(jsonWithBalances("[]")).balances.count, 0)
        let notArray = decode(jsonWithBalances(#""oops""#))
        expect("balances 不是数组：当没有", notArray.balances.count, 0)
        expect("balances 不是数组：订阅数据照常", notArray.results.count, 1)
        // 数组里混进不是对象的元素：整组当没有（取舍见变更内 design.md"balances 解码"一行：契约里不会出现，
        // 不像 results 那样逐条隔离）。这条断言把这个选择钉住，要改成逐条隔离时要有意识地改这里
        let mixed = decode(jsonWithBalances(#"[{"name":"deepseek","ok":true,"total":"1"}, null]"#))
        expect("数组里有不是对象的元素：整组当没有", mixed.balances.count, 0)
        expect("数组里有不是对象的元素：订阅数据照常", mixed.results.count, 1)

        // 种类不分大小写：ps1 的 -eq 不分大小写（ps1:328、437）
        let mixedCase = decode(jsonWithBalances(#"[{"name":"legacy","ok":false,"kind":"Placeholder","error":"x"}]"#))
        expect("kind 不分大小写也算占位", mixedCase.balances.first?.isPlaceholder ?? false, true)
    }

    /// stderr 末行与输出开头的截取：抓"取到首行而非末行""超长不截断"
    static func testTailLineAndHeadSnippet() {
        expect("末行取最后一非空行", tailLine("a\nb\n\n"), "b")
        expect("空文本的末行", tailLine(""), "")
        expect("末行超长截断", tailLine(String(repeating: "x", count: 300), maxChars: 200).count, 200)
        expect("开头折叠换行", headSnippet("ab\ncd\r\nef"), "ab cd ef")
        expect("开头截到上限", headSnippet(String(repeating: "y", count: 150)).count, 120)
    }

    // MARK: - 派生规则（对齐 ps1:104-134、298-367）

    /// 测试工具：把样例 JSON 解成 payload，样例不合法时直接让断言进程崩溃
    static func decode(_ json: String) -> UsagePayload {
        guard case .success(let payload) = classifyOutput(stdout: json, stderr: "") else {
            fatalError("测试样例必须是合法 JSON")
        }
        return payload
    }

    /// 简写规则：抓"正则写宽或写窄""改了连接符""丢了原大小写"
    static func testShortLabel() {
        expect("序号 + 连字符 + 首字母", shortLabel("01-wanghao-glm-flash-bigmodel"), "01-w")
        expect("序号 + 下划线 + 首字母", shortLabel("03_api-glm-flash"), "03-a")
        expect("序号后无连接符", shortLabel("02zhengtong"), "02-z")
        expect("三位序号不匹配则用全名", shortLabel("123-abc"), "123-abc")
        expect("无序号用全名", shortLabel("foo"), "foo")
        expect("首字母保留原大小写", shortLabel("02-Zhengtong"), "02-Z")
    }

    /// 身份色规则：抓"哈希算法与 Windows 版不一致导致两端同订阅不同色"
    /// 期望值由 Python 按 ps1:104-111 的算法独立复算，不是用被测代码算出来的
    static func testAccentHex() {
        expect("01-w 的身份色", accentHex("01-wanghao-glm-flash-bigmodel"), "#94E2D5")
        expect("02-z 的身份色", accentHex("02-zhengtong-glm-flash"), "#A6E3A1")
        expect("03-a 的身份色", accentHex("03-api-glm-flash"), "#F5C2E7")
        expect("同名多次取色稳定", accentHex("02-zhengtong-glm-flash"), accentHex("02-zhengtong-glm-flash"))
        expectTrue("任何名称都落在调色板内", ["", "a", "zzz", "中文"].allSatisfy { ACCENT_PALETTE.contains(accentHex($0)) })
    }

    /// 阈值配色：抓"边界用了 > 而不是 ≥""先取整再比较"
    static func testPctColorHex() {
        expect("59.9 仍是绿", pctColorHex(59.9), "#A6E3A1")
        expect("60 转黄", pctColorHex(60), "#F9E2AF")
        expect("84.9 仍是黄", pctColorHex(84.9), "#F9E2AF")
        expect("85 转红", pctColorHex(85), "#F38BA8")
        expect("0 是绿", pctColorHex(0), "#A6E3A1")
    }

    /// 百分比显示用截断取整：抓"用了四舍五入"
    static func testFormatPct() {
        expect("11.9 显示 11%", formatPct(11.9), "11%")
        expect("22.7 显示 22%", formatPct(22.7), "22%")
        expect("0.9 显示 0%", formatPct(0.9), "0%")
        expect("整数值原样", formatPct(100), "100%")
    }

    /// 重置时间去年份：抓"把'未知'清成空串""误删非年份开头"
    static func testFormatReset() {
        expect("去掉年份前缀", formatReset("2026-12-01 15:05"), "12-01 15:05")
        expect("未知原样", formatReset("未知"), "未知")
        expect("空值回未知", formatReset(""), "未知")
        expect("非年份开头不动", formatReset("abc-12-01"), "abc-12-01")
    }

    /// chip 取名称含"小时窗口"的第一行：抓"取了周额度""取最后一行"
    static func testWindowRow() {
        let payload = decode(sampleJSON)
        expect("样例里的小时窗口行", windowRow(payload.results[0])?.name, "5 小时窗口")
        expect("无小时窗口维度的订阅返回 nil", windowRow(payload.results[1]), nil)
        let weekly = ProfileResult(name: "w", ok: true, level: "lite", rows: [
            QuotaRow(name: "周额度", pct: 50, extra: "", reset: "", details: ""),
        ], error: "")
        expect("只有周额度时不回退到周额度", windowRow(weekly), nil)
    }

    /// chip 内容三种形态：抓"失败订阅没标红叉""无小时窗口时没有收起下行""悬停文案缺项"
    static func testChipInfo() {
        let payload = decode(sampleJSON)
        let good = chipInfo(payload.results[0])
        expect("成功订阅的简写", good.short, "01-w")
        expect("成功订阅的身份色", good.accentHex, "#94E2D5")
        expect("成功订阅的下行是小时窗口百分比", good.valueText, "11%")
        expect("成功订阅的下行配色", good.valueHex, "#A6E3A1")
        expect("成功订阅的悬停文案", good.tooltip, "01-w 5 小时窗口 已用 11% · 剩 89% · 重置 11-28 01:15")

        let failed = chipInfo(payload.results[1])
        expect("失败订阅的下行是红叉", failed.valueText, "✗")
        expect("失败订阅的下行是红色", failed.valueHex, "#F38BA8")
        expect("失败订阅的悬停带原因", failed.tooltip, "02-z 查询失败: HTTP 401：token 无效")

        let lite = ProfileResult(name: "09-lite", ok: true, level: "lite", rows: [
            QuotaRow(name: "周额度", pct: 7, extra: "剩 93%", reset: "", details: ""),
        ], error: "")
        let noWindow = chipInfo(lite)
        expect("无小时窗口维度时收起下行", noWindow.valueText, nil)
        expect("无小时窗口维度的悬停说明", noWindow.tooltip, "09-l（lite）无小时窗口维度")
    }

    /// 标题行整体悬停：首行更新时间与成功数，其后每订阅一行
    static func testStatusTooltip() {
        let tooltip = statusTooltip(decode(sampleJSON))
        let lines = tooltip.components(separatedBy: "\n")
        // 取行前判长度：行数不对时报断言失败而不是让进程越界崩溃
        func line(_ index: Int) -> String { index < lines.count ? lines[index] : "<不足 \(index + 1) 行>" }
        expect("悬停共三行", lines.count, 3)
        expect("首行：更新时间与成功数", line(0), "更新于 2026-11-28 00:30:32 · 1/2")
        expect("第二行：成功订阅", line(1), "01-w 5 小时窗口 已用 11% · 剩 89% · 重置 11-28 01:15")
        expect("第三行：失败订阅", line(2), "02-z 查询失败: HTTP 401：token 无效")
    }

    // MARK: - 余额的派生规则（对齐 ps1:281-293、433-460）

    /// 余额的三段文案：抓"币种符号漏了未收录的币种""卡片里把金额格式化成两位小数、丢了原文""chip 的金额不是两位小数"
    static func testBalanceTexts() {
        expect("人民币", currencySymbol("CNY"), "¥")
        expect("美元", currencySymbol("USD"), "$")
        expect("小写也认（ps1 的 switch 不分大小写）", currencySymbol("cny"), "¥")
        expect("未收录的币种用代码本身", currencySymbol("EUR"), "EUR")
        expect("币种为空", currencySymbol(""), "")

        let good = BalanceEntry(name: "deepseek", ok: true, currency: "CNY", total: "168.92",
                                granted: "0.00", toppedUp: "168.92")
        expect("余额值文案按原文", balanceValueText(good), "¥168.92（充值 168.92 · 赠送 0.00）")
        expect("chip 金额两位小数", balanceAmountText(good), "¥168.92")
        let uneven = BalanceEntry(name: "aicodewith", ok: true, currency: "CNY", total: "171.9",
                                  granted: "0", toppedUp: "171.90")
        expect("余额值文案不补零", balanceValueText(uneven), "¥171.9（充值 171.90 · 赠送 0）")
        expect("chip 金额补足两位", balanceAmountText(uneven), "¥171.90")
        expect("美元 chip 金额舍到两位", balanceAmountText(BalanceEntry(name: "x", ok: true, currency: "USD", total: "12.346")), "$12.35")
        expect("负数金额", balanceAmountText(BalanceEntry(name: "x", ok: true, currency: "CNY", total: "-5.5")), "¥-5.50")
        expect("总额带空白", balanceAmountText(BalanceEntry(name: "x", ok: true, currency: "CNY", total: " 12 ")), "¥12.00")
        expect("总额为空按 0", balanceAmountText(BalanceEntry(name: "x", ok: true, currency: "CNY", total: "")), "¥0.00")
        expect("总额不是数字按 0", balanceAmountText(BalanceEntry(name: "x", ok: true, currency: "CNY", total: "abc")), "¥0.00")
        expect("总额是 nan 按 0", balanceAmountText(BalanceEntry(name: "x", ok: true, currency: "CNY", total: "nan")), "¥0.00")
        expect("总额是无穷按 0", balanceAmountText(BalanceEntry(name: "x", ok: true, currency: "CNY", total: "inf")), "¥0.00")
        expect("正文色（ps1:96）", HEX_TEXT, "#CDD6F4")
        expect("标题色，余额卡片的强调色固定用它（ps1:97、301）", HEX_ACCENT, "#89B4FA")
    }

    /// 余额 chip 的内容：抓"占位条目也占了 chip""上行没有截成两个字符""身份色按截短后的名字取、与订阅 chip 的算法不一致""失败的下行不是红叉"
    static func testBalanceChipInfo() {
        let balances = decode(jsonWithBalances(balancesJSON)).balances
        guard balances.count == 3 else {
            expectTrue("余额样例应解出三个条目", false)
            return
        }
        guard let good = balanceChipInfo(balances[0]) else {
            expectTrue("成功条目应有 chip", false)
            return
        }
        expect("成功条目的上行取前两个字符", good.short, "de")
        // 期望值由 Python 按 ps1:107-112 的算法独立复算
        expect("deepseek 的身份色", good.accentHex, "#CBA6F7")
        expect("身份色按服务商全名取，算法同订阅 chip", good.accentHex, accentHex("deepseek"))
        expect("成功条目的下行是金额", good.valueText, "¥168.92")
        expect("成功条目的下行是正文色", good.valueHex, HEX_TEXT)
        expect("成功条目的悬停文案", good.tooltip, "deepseek 余额 ¥168.92（充值 168.92 · 赠送 0.00）")

        guard let failed = balanceChipInfo(balances[1]) else {
            expectTrue("真实请求失败的条目应有 chip", false)
            return
        }
        expect("失败条目的上行", failed.short, "ai")
        expect("aicodewith 的身份色", failed.accentHex, "#A6E3A1")
        expect("失败条目的下行是红叉", failed.valueText, "✗")
        expect("失败条目的下行是红色", failed.valueHex, HEX_RED)
        expect("失败条目的悬停带原因（同 ps1:455 的原文）", failed.tooltip, "aicodewith 余额查询失败: 余额查询失败：HTTP 429")

        expect("占位条目不出 chip", balanceChipInfo(balances[2]) == nil, true)
        expect("名称不足两个字符时上行是整个名称",
               balanceChipInfo(BalanceEntry(name: "d", ok: true, currency: "USD", total: "3"))?.short, "d" as String?)
        expect("名称为空时上行为空", balanceChipInfo(BalanceEntry(name: "", ok: false))?.short, "" as String?)
        expect("成功条目不因 kind 被当成占位（ps1:437 两个条件都要满足）",
               balanceChipInfo(BalanceEntry(name: "x", ok: true, kind: "placeholder")) != nil, true)
        // ps1 的 -eq 不分大小写；数据脚本只产生小写，这里守住两端的语义一致
        expect("kind 不分大小写：占位条目不出 chip",
               balanceChipInfo(BalanceEntry(name: "x", ok: false, kind: "Placeholder", error: "x")) == nil, true)
    }

    /// 标题行里的余额 chip：抓"余额 chip 排在订阅前面""占位条目混进了悬停文案""首行的成功数把余额算进去""失败态的快照里丢了余额 chip"
    static func testBalanceChipsInTitleRow() {
        let payload = decode(jsonWithBalances(balancesJSON))
        let chips = payload.chips
        expect("订阅 chip 在前、余额 chip 在后", chips.map(\.short), ["01-a", "de", "ai"])

        let tooltip = statusTooltip(payload)
        expect("整体悬停：订阅各行之后追加余额行", tooltip,
               "更新于 t · 1/1\n01-a 5 小时窗口 已用 5% · 剩 95% · 重置 12-10 08:00\n"
               + "deepseek 余额 ¥168.92（充值 168.92 · 赠送 0.00）\naicodewith 余额查询失败: 余额查询失败：HTTP 429")
        expect("整体悬停共四行（占位条目不占行）", tooltip.components(separatedBy: "\n").count, 4)

        expect("就绪态的 chip 含余额", DisplayState.ready(payload: payload, stale: false).chips, chips as [ChipInfo]?)
        let stale = DisplayState.failure(text: "查询失败: 查询超时", snapshot: payload)
        expect("带快照的失败态：chip 含余额", stale.chips, chips as [ChipInfo]?)
        let staleLines = stale.titleTooltip.components(separatedBy: "\n")
        expect("缓存态悬停首行是失败原因", staleLines.first, "查询失败: 查询超时" as String?)
        expect("缓存态悬停含余额行", Array(staleLines.suffix(2)),
               ["deepseek 余额 ¥168.92（充值 168.92 · 赠送 0.00）", "aicodewith 余额查询失败: 余额查询失败：HTTP 429"])
        expect("查询中不显示 chip", DisplayState.querying(previous: payload).chips == nil, true)

        expect("旧 JSON 的 chip 只有订阅", sample.chips.map(\.short), ["01-w", "02-z"])
    }

    /// "API 余额"卡片的各行：抓"占位条目画成了红字""失败条目没用红字""成功条目的金额被改写成两位小数"
    static func testBalanceLines() {
        let lines = balanceLines(decode(jsonWithBalances(balancesJSON)).balances)
        expect("三个条目三行（占位条目在卡片里占一行，ps1:323-335）", lines.count, 3)
        guard lines.count == 3 else { return }
        expect("成功条目：正文色，名称后两个空格，金额按原文", lines[0],
               BalanceLine(text: "deepseek  ¥168.92（充值 168.92 · 赠送 0.00）", tone: .text))
        expect("失败条目：红字显示原因", lines[1],
               BalanceLine(text: "aicodewith  余额查询失败：HTTP 429", tone: .red))
        expect("占位条目：暗色显示原因", lines[2],
               BalanceLine(text: "legacy  余额需网页查询（sk- token 无余额接口）", tone: .dim))
        expect("kind 不分大小写：占位条目仍是暗色",
               balanceLines([BalanceEntry(name: "legacy", ok: false, kind: "Placeholder", error: "x")]),
               [BalanceLine(text: "legacy  x", tone: .dim)])
        expect("没有条目就没有行", balanceLines([]).count, 0)
    }

    // MARK: - 测试工具

    /// 内存版键值存储：代替 UserDefaults，断言不碰真实的用户配置
    static func makeMemoryStore() -> KeyValueStore { MemoryStore() }

    /// 每次新建一个独立的临时目录
    static func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("glmu-tests-" + UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 样例数据
    static var sample: UsagePayload { decode(sampleJSON) }

    // MARK: - 失败文案与展示状态机（设计稿 §6、§7.1）

    /// 失败文案要把原因带出来：抓"原因被吞掉只剩'查询失败'"
    static func testFailureText() {
        expectTrue("空响应附带 stderr 末行", failureText(.empty(stderrTail: "未找到 profile")).contains("未找到 profile"))
        expectTrue("空响应且无 stderr 时结尾不留分隔符", !failureText(.empty(stderrTail: "")).hasSuffix(" · "))
        expectTrue("非 JSON 输出附带开头", failureText(.notJson(head: "Traceback")).contains("Traceback"))
        expectTrue("解析失败附带原因", failureText(.parseFailed("rows 类型不符")).contains("rows 类型不符"))
        expectTrue("超时说明是超时", failureText(.timeout).contains("超时"))
        expectTrue("无法启动附带系统错误", failureText(.launchFailed("No such file")).contains("No such file"))
        expectTrue("找不到脚本附带排查提示", failureText(.scriptNotFound("defaults write …")).contains("defaults write …"))
    }

    /// 启动初态：有缓存先渲染并标"缓存"，没有缓存是"启动中…"。抓"缓存数据没标缓存被当成最新"
    static func testLoadInitialState() {
        expect("无缓存的初态", loadInitialState(cached: nil), DisplayState.starting)
        expect("有缓存的初态是待刷新的就绪态", loadInitialState(cached: sample), .ready(payload: sample, stale: true))
    }

    /// 自动刷新不改显示，手动刷新进入"查询中…"并记住旧数据。抓"自动刷新闪成查询中""手动刷新丢了旧数据"
    static func testBeginQuery() {
        let states: [DisplayState] = [
            .starting,
            .ready(payload: sample, stale: false),
            .ready(payload: sample, stale: true),
            .failure(text: "查询失败: x", snapshot: nil),
            .failure(text: "查询失败: x", snapshot: sample),
        ]
        for (index, state) in states.enumerated() {
            expect("自动刷新不改显示（第 \(index + 1) 种状态）", beginQuery(state, manual: false), state)
        }
        expect("无数据时手动刷新", beginQuery(.starting, manual: true), .querying(previous: nil))
        expect("有数据时手动刷新记住旧数据", beginQuery(.ready(payload: sample, stale: true), manual: true), .querying(previous: sample))
        expect("失败但有旧快照时手动刷新仍记住旧数据", beginQuery(.failure(text: "x", snapshot: sample), manual: true), .querying(previous: sample))
    }

    /// 查询成功：进入就绪态并清掉"缓存"标。抓"成功后缓存标没清"
    static func testApplyQuerySuccess() {
        expect("启动后首次成功", applyQueryResult(.starting, result: .success(sample)), .ready(payload: sample, stale: false))
        expect("缓存态刷新成功后不再标缓存", applyQueryResult(.ready(payload: sample, stale: true), result: .success(sample)), .ready(payload: sample, stale: false))
        expect("手动刷新成功", applyQueryResult(.querying(previous: sample), result: .success(sample)), .ready(payload: sample, stale: false))
    }

    /// 查询失败：有旧数据就保留为快照，没有旧数据快照为空。抓"失败后旧数据被清空""连续失败把好快照冲成空"
    static func testApplyQueryFailure() {
        guard case .failure(let bareText, let bareSnapshot) = applyQueryResult(.starting, result: .failure(.timeout)) else {
            expectTrue("无旧数据的失败应进入 failure", false)
            return
        }
        expectTrue("无旧数据的失败带出超时原因", bareText.contains("超时"))
        expect("无旧数据时快照为空", bareSnapshot, nil)

        guard case .failure(_, let keptSnapshot) = applyQueryResult(.ready(payload: sample, stale: false), result: .failure(.timeout)) else {
            expectTrue("有旧数据的失败应进入 failure", false)
            return
        }
        expect("有旧数据的失败保留快照", keptSnapshot, sample)

        guard case .failure(_, let manualSnapshot) = applyQueryResult(.querying(previous: sample), result: .failure(.empty(stderrTail: ""))) else {
            expectTrue("手动刷新失败应进入 failure", false)
            return
        }
        expect("手动刷新失败恢复旧数据", manualSnapshot, sample)

        guard case .failure(let nextText, let oldest) = applyQueryResult(.failure(text: "旧原因", snapshot: sample), result: .failure(.timeout)) else {
            expectTrue("连续失败应保持 failure", false)
            return
        }
        expect("连续失败不丢最早的好快照", oldest, sample)
        expectTrue("连续失败的原因换成最新一次", nextText.contains("超时"))
    }

    /// "启动中…"：没有数据、状态行灰字。抓"启动时误显示缓存标或红字"
    static func testDisplayStarting() {
        let state = DisplayState.starting
        expect("启动中无数据", state.payload, nil)
        expect("启动中的状态行文字", state.statusText, "启动中…")
        expect("启动中的状态行颜色", state.statusHex, "#9399B2")
        expect("启动中不显示 chip", state.chips, nil)
        expect("启动中不标缓存", state.isStale, false)
        expect("启动中无横幅", state.bannerText, nil)
    }

    /// "查询中…"：旧数据仍在、状态行黄字。抓"手动刷新时卡片被清空"
    static func testDisplayQuerying() {
        let state = DisplayState.querying(previous: sample)
        expect("查询中保留旧卡片", state.payload, sample)
        expect("查询中的状态行文字", state.statusText, "查询中…")
        expect("查询中的状态行颜色", state.statusHex, "#F9E2AF")
        expect("查询中不显示 chip", state.chips, nil)
        expect("查询中不标缓存", state.isStale, false)
        expect("查询中无横幅", state.bannerText, nil)
    }

    /// 失败的两种形态：无旧数据是红字状态行；有旧数据是 chip + 缓存标 + 顶部横幅。抓"有旧数据时 chip 被红字顶掉"
    static func testDisplayFailure() {
        let bare = DisplayState.failure(text: "查询失败: 查询超时", snapshot: nil)
        expect("无旧数据：状态行红字", bare.statusText, "查询失败: 查询超时")
        expect("无旧数据：红色", bare.statusHex, "#F38BA8")
        expect("无旧数据：无数据", bare.payload, nil)
        expect("无旧数据：不标缓存", bare.isStale, false)
        expect("无旧数据：无横幅", bare.bannerText, nil)

        let cached = DisplayState.failure(text: "查询失败: 查询超时", snapshot: sample)
        expect("有旧数据：chip 数量", cached.chips?.count, 2)
        expect("有旧数据：首个 chip 的简写", cached.chips?[0].short, "01-w")
        expect("有旧数据：状态行让位给 chip", cached.statusText, nil)
        expect("有旧数据：标缓存", cached.isStale, true)
        expect("有旧数据：顶部横幅写原因", cached.bannerText, "查询失败: 查询超时")
        expect("有旧数据：卡片保留", cached.payload, sample)
    }

    /// 标题行整体悬停：缓存态要把失败原因放在最前。抓"缓存态下悬停看不到为什么失败"
    static func testTitleTooltip() {
        let fresh = DisplayState.ready(payload: sample, stale: false)
        expect("就绪态的悬停文案", fresh.titleTooltip,
               "更新于 2026-11-28 00:30:32 · 1/2\n01-w 5 小时窗口 已用 11% · 剩 89% · 重置 11-28 01:15\n02-z 查询失败: HTTP 401：token 无效")
        let stale = DisplayState.failure(text: "查询失败: 查询超时", snapshot: sample)
        let lines = stale.titleTooltip.components(separatedBy: "\n")
        expect("缓存态悬停首行是失败原因", lines.first, "查询失败: 查询超时")
        expect("缓存态悬停其后照常带三行", lines.count, 4)
    }

    // MARK: - 状态、缓存、脚本定位

    /// 状态读写往返：抓"保存了没读回来""键名对不上"
    static func testStateRoundtrip() {
        let store = makeMemoryStore()
        let saved = WidgetState(winX: 1094, winY: 559, collapsed: true, autoRefreshSec: 120, queryCommand: "/bin/sh -c echo")
        saveState(saved, to: store)
        expect("状态往返", loadState(from: store), saved)
    }

    /// 空存储与损坏值都回默认；间隔 0 保留、负数回 60。抓"坏值让 App 起不来""0 被当成没设置"
    static func testStateCorruption() {
        let defaults = WidgetState(winX: nil, winY: nil, collapsed: false, autoRefreshSec: 60, queryCommand: nil)
        expect("空存储回默认", loadState(from: makeMemoryStore()), defaults)

        let corrupt = makeMemoryStore()
        corrupt.set("abc", forKey: "winX")
        corrupt.set(true, forKey: "winY")
        corrupt.set("yes", forKey: "collapsed")
        corrupt.set(-5, forKey: "autoRefreshSec")
        corrupt.set("   ", forKey: "queryCommand")
        expect("类型错乱的值回默认", loadState(from: corrupt), defaults)

        let zero = makeMemoryStore()
        zero.set(0, forKey: "autoRefreshSec")
        expect("间隔 0（关闭自动刷新）被保留", loadState(from: zero).autoRefreshSec, 0)
    }

    /// 覆盖缓存的条件：至少一个订阅成功。抓"全部失败时把好缓存冲掉"
    static func testCacheOverwriteRule() {
        expectTrue("部分成功可覆盖缓存", shouldOverwriteCache(sample))
        let allFailed = UsagePayload(queriedAt: "t", pattern: "p", results: [
            ProfileResult(name: "a", ok: false, level: "", rows: [], error: "x"),
        ])
        expectTrue("全部失败不覆盖缓存", !shouldOverwriteCache(allFailed))
    }

    /// 缓存读写：抓"写进去读不回""坏缓存让启动失败"
    static func testCacheSaveLoad() {
        let url = tempDir().appendingPathComponent("last.json")
        expect("缓存不存在时为 nil", loadCache(at: url), nil)
        try! saveCache(raw: sampleJSON, at: url)
        expect("写入后读回", loadCache(at: url), sample)
        try! "{ 坏数据".write(to: url, atomically: true, encoding: .utf8)
        expect("损坏的缓存当不存在", loadCache(at: url), nil)
    }

    /// 带余额的缓存：抓"存取之后余额丢了""订阅全挂、余额正常时把好缓存冲掉"
    static func testCacheWithBalances() {
        let url = tempDir().appendingPathComponent("last.json")
        try! saveCache(raw: jsonWithBalances(balancesJSON), at: url)
        let payload = decode(jsonWithBalances(balancesJSON))
        expect("带 balances 的缓存存取不丢", loadCache(at: url), payload)
        expect("读回的缓存里有三个余额条目", loadCache(at: url)?.balances.count, 3)
        expect("订阅成功、余额失败的查询可以覆盖缓存", shouldOverwriteCache(payload), true)

        // 订阅全部失败、余额成功：覆盖条件只看订阅（设计稿 §5.5：shouldOverwriteCache 不变）
        let balancesOnlyJSON = """
        {"queried_at":"t","pattern":"glm-flash","results":[
          {"name":"01-a","ok":false,"level":"","rows":[],"error":"HTTP 500"}
        ],"balances":[{"name":"deepseek","ok":true,"kind":"balance","currency":"CNY","total":"1","granted":"0","topped_up":"1","error":""}]}
        """
        let balancesOnly = decode(balancesOnlyJSON)
        guard balancesOnly.balances.first?.ok == true, !balancesOnly.results[0].ok else {
            expectTrue("样例应是一个成功的余额条目加一个失败的订阅", false)
            return
        }
        expectTrue("订阅全挂、余额成功时不覆盖缓存", !shouldOverwriteCache(balancesOnly))
    }

    /// 查询脚本定位：从 .app 所在目录向上找。抓"找错了层""层数没上限"
    static func testLocateQueryScript() {
        let root = tempDir()
        let fm = FileManager.default
        func mkdir(_ path: String) -> URL {
            let url = root.appendingPathComponent(path, isDirectory: true)
            try! fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func touch(_ path: String) -> URL {
            // 在已存在的目录下建一个空文件（父目录必须先由 mkdir 建好）
            let url = root.appendingPathComponent(path, isDirectory: false)
            try! "".write(to: url, atomically: true, encoding: .utf8)
            return url
        }

        let dist = mkdir("repo/macos/dist")
        expect("仓库根没有脚本时找不到", locateQueryScript(from: dist), nil)
        let script = touch("repo/glm_usage_all.py")
        expect("向上两层命中仓库根", locateQueryScript(from: dist), script)

        let from = mkdir("x/l1/l2/l3")
        let scriptX = touch("x/glm_usage_all.py")
        expect("隔三层、限三层：找不到", locateQueryScript(from: from, maxLevels: 3), nil)
        expect("隔三层、限四层：找到", locateQueryScript(from: from, maxLevels: 4), scriptX)
    }

    // MARK: - 几何、日志、环境

    /// 折叠时左上角钉住：AppKit 原点在左下，高度变小则 y 上移。抓"折叠后底边钉住导致标题行下移"
    static func testFrameKeepingTopLeft() {
        let frame = CGRect(x: 10, y: 100, width: 330, height: 300)
        expect("改高后左上角不动", frameKeepingTopLeft(frame, newHeight: 44), CGRect(x: 10, y: 356, width: 330, height: 44))
        expect("高度不变则原样", frameKeepingTopLeft(frame, newHeight: 300), frame)
    }

    /// 越界判定：与任一屏幕可见区的重叠要超过宽 60 高 40。抓"阈值边界用了 >=""只看了主屏"
    static func testHasUsableOverlap() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        func window(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: 330, height: 300) }
        expectTrue("完全在屏内", hasUsableOverlap(window(100, 100), visibleFrames: [screen]))
        expectTrue("只露出宽 61 高 41 也算可见", hasUsableOverlap(window(-269, 834), visibleFrames: [screen]))
        expectTrue("只露出宽 60 不算可见", !hasUsableOverlap(window(-270, 100), visibleFrames: [screen]))
        expectTrue("只露出高 40 不算可见", !hasUsableOverlap(window(100, 835), visibleFrames: [screen]))
        expectTrue("整块在屏外", !hasUsableOverlap(window(2000, 2000), visibleFrames: [screen]))
        let side = CGRect(x: 1440, y: 0, width: 1080, height: 1920)
        expectTrue("落在副屏也算可见", hasUsableOverlap(window(1500, 1500), visibleFrames: [screen, side]))
    }

    /// 首次位置：主屏可见区右上角留 16pt。抓"贴到了屏幕右边缘""算到了菜单栏底下"
    static func testDefaultOrigin() {
        let origin = defaultOrigin(visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                                   size: CGSize(width: 330, height: 300))
        expect("默认位置", origin, CGPoint(x: 1094, y: 559))
    }

    /// 运行日志：带时间戳、超限清空。抓"日志把磁盘写满""时间戳格式不对"
    static func testWidgetLog() {
        let url = tempDir().appendingPathComponent("Logs/glmu-widget.log")
        let log = WidgetLog(url: url, maxBytes: 200)
        log.append("启动")
        log.append("查询 成功")
        let text = (try! String(contentsOf: url, encoding: .utf8)).components(separatedBy: "\n").filter { !$0.isEmpty }
        expect("两次写入两行", text.count, 2)
        // 取行前判长度：行数不对时报断言失败而不是越界崩溃
        if text.count >= 2 {
            expectTrue("行首是 yyyy-MM-dd HH:mm:ss", text[0].prefix(19).allSatisfy { $0.isNumber || $0 == "-" || $0 == " " || $0 == ":" })
            expectTrue("行内带消息", text[1].hasSuffix(" 查询 成功"))
        }
        expectTrue("未调用清空时文件保留", FileManager.default.fileExists(atPath: url.path))
        log.append(String(repeating: "长", count: 300))
        log.rotateIfNeeded()
        expectTrue("超限后清空", !FileManager.default.fileExists(atPath: url.path))
        log.append("清空后还能继续写")
        let after = (try! String(contentsOf: url, encoding: .utf8)).components(separatedBy: "\n").filter { !$0.isEmpty }
        expect("清空后重新从一行写起", after.count, 1)
    }

    /// 代理变量检测：只看代理类变量是否存在。抓"把 no_proxy 也算成代理""大小写漏判"
    static func testHasProxyVariables() {
        expectTrue("空环境没有代理变量", !hasProxyVariables([:]))
        expectTrue("只有 no_proxy 不算", !hasProxyVariables(["no_proxy": "x", "NO_PROXY": "y"]))
        expectTrue("小写 https_proxy 算", hasProxyVariables(["https_proxy": "x"]))
        expectTrue("大写 HTTPS_PROXY 算", hasProxyVariables(["HTTPS_PROXY": "x"]))
    }

    // MARK: - 查询命令、内容区提示、日志、拖动判定

    /// 建出 <root>/macos/dist/glmu-widget.app 目录结构并按需在仓库根放入查询脚本，返回 .app 所在目录（dist）。
    /// 解析的入参是"开始查找的目录"，向上 3 层正好是 dist → macos → 仓库根
    static func makeBundle(in root: URL, withScript: Bool) -> URL {
        let distDir = root.appendingPathComponent("macos/dist", isDirectory: true)
        try! FileManager.default.createDirectory(at: distDir.appendingPathComponent("glmu-widget.app"),
                                                 withIntermediateDirectories: true)
        if withScript {
            try! "".write(to: root.appendingPathComponent("glm_usage_all.py"), atomically: true, encoding: .utf8)
        }
        return distDir
    }

    /// 查询命令解析：覆盖命令优先，其次由脚本路径拼默认命令，都没有则报找不到。
    /// 抓"默认命令经 shell 启动、超时杀不干净""覆盖命令里的引号被拆坏""找不到脚本还在发查询"
    static func testResolveQuerySetup() {
        let root = tempDir()
        let bundleDir = makeBundle(in: root, withScript: true)
        let script = root.appendingPathComponent("glm_usage_all.py").path
        let resolved = QuerySetup.resolved(
            command: QueryCommand(executable: "/usr/bin/python3", arguments: [script, "--json"]),
            scriptPath: script, usesOverride: false)
        expect("默认：直接起解释器，不经 shell", resolveQuerySetup(override: nil, bundleDir: bundleDir), resolved)

        let override = "/usr/bin/python3 '/path with space/glm_usage_all.py' --json"
        let viaOverride = resolveQuerySetup(override: override, bundleDir: bundleDir)
        expect("覆盖命令经 /bin/sh -c 原样执行", viaOverride,
               .resolved(command: QueryCommand(executable: "/bin/sh", arguments: ["-c", override]),
                         scriptPath: script, usesOverride: true))
        expect("只有空白的覆盖等同于没有", resolveQuerySetup(override: "  \n ", bundleDir: bundleDir), resolved)

        let bareRoot = tempDir()
        let bareBundle = makeBundle(in: bareRoot, withScript: false)
        expect("脚本不在附近且没有覆盖：报找不到", resolveQuerySetup(override: nil, bundleDir: bareBundle),
               .scriptMissing(searchedFrom: bareBundle.path))
        expect("脚本不在附近但有覆盖：照常可用", resolveQuerySetup(override: "echo {}", bundleDir: bareBundle),
               .resolved(command: QueryCommand(executable: "/bin/sh", arguments: ["-c", "echo {}"]),
                         scriptPath: nil, usesOverride: true))
    }

    /// 内容区提示的取舍：找不到脚本给排查写法；无缓存的失败把原因写全；有缓存的失败由顶部橙字负责。
    /// 抓"有缓存时内容区和橙字重复写原因""找不到脚本时窗口里没有任何说明"
    static func testContentNotice() {
        let setup = QuerySetup.resolved(
            command: QueryCommand(executable: "/usr/bin/python3", arguments: ["/r/glm_usage_all.py", "--json"]),
            scriptPath: "/r/glm_usage_all.py", usesOverride: false)
        let missing = QuerySetup.scriptMissing(searchedFrom: "/a/b/glmu-widget.app")
        expect("就绪态没有提示", contentNotice(state: .ready(payload: sample, stale: true), setup: setup), nil as Notice?)
        expect("有缓存的失败不进内容区", contentNotice(state: .failure(text: "x", snapshot: sample), setup: setup), nil as Notice?)
        expect("无缓存的失败在内容区写全原因",
               contentNotice(state: .failure(text: "查询失败: 查询超时", snapshot: nil), setup: setup),
               .failure("查询失败: 查询超时") as Notice?)
        expect("启动与查询中没有提示", contentNotice(state: .starting, setup: setup), nil as Notice?)
        expectTrue("找不到脚本时始终给排查写法（即使有缓存）", {
            if case .scriptMissing = contentNotice(state: .ready(payload: sample, stale: false), setup: missing) {
                return true
            }
            return false
        }())

        let lines = scriptMissingHint(searchedFrom: "/Users/me/Downloads").map(\.text).joined(separator: "\n")
        expectTrue("排查写法含覆盖命令的设置方法", lines.contains("defaults write com.glmu.widget queryCommand") && lines.contains("--json"))
        expectTrue("排查写法含恢复默认的方法", lines.contains("defaults delete com.glmu.widget queryCommand"))
        expectTrue("排查写法提到脚本名与查找层数", lines.contains("glm_usage_all.py") && lines.contains("3 层"))
        expectTrue("排查写法第一行写明从哪个目录找起",
                   scriptMissingHint(searchedFrom: "/Users/me/Downloads").first?.text.contains("/Users/me/Downloads") ?? false)
    }

    /// 橙字横幅与红字提示的分工：找不到脚本时原因由红字提示负责，不再另画横幅。
    /// 抓"找不到脚本且有缓存：橙字横幅和红字提示第一行把同一句话说两遍"
    static func testBannerText() {
        let resolved = QuerySetup.resolved(
            command: QueryCommand(executable: "/usr/bin/python3", arguments: ["/r/glm_usage_all.py", "--json"]),
            scriptPath: "/r/glm_usage_all.py", usesOverride: false)
        let missing = QuerySetup.scriptMissing(searchedFrom: "/r/macos/dist")
        expect("有缓存的失败：顶部橙字写原因",
               bannerText(state: .failure(text: "查询失败: 查询超时", snapshot: sample), setup: resolved),
               "查询失败: 查询超时" as String?)
        expect("无缓存的失败：原因在状态行和红字提示，不画横幅",
               bannerText(state: .failure(text: "查询失败: 查询超时", snapshot: nil), setup: resolved), nil as String?)
        expect("就绪态没有横幅", bannerText(state: .ready(payload: sample, stale: true), setup: resolved), nil as String?)
        let scriptMissing = initialDisplayState(cached: sample, setup: missing)
        expectTrue("找不到脚本、有缓存：展示状态本身仍带原因（悬停提示用）",
                   scriptMissing.bannerText?.hasPrefix("找不到查询脚本") ?? false)
        expect("找不到脚本、有缓存：不另画橙字横幅", bannerText(state: scriptMissing, setup: missing), nil as String?)
    }

    /// 启动时的首个查询：没有缓存显示"查询中…"，有缓存保持原样不闪。
    /// 抓"有缓存时启动也闪查询中""没有缓存时首个查询期间一直停在启动中"
    static func testBeginInitialQuery() {
        expect("无缓存：首个查询期间显示查询中", beginInitialQuery(.starting), .querying(previous: nil))
        let cached = DisplayState.ready(payload: sample, stale: true)
        expect("有缓存：首个查询不改显示", beginInitialQuery(cached), cached)
    }

    /// 日志行：启动行带来源与自检结论，查询行带耗时与原因。
    /// 抓"日志里出现覆盖命令原文（可能带密钥）""失败行没有原因""失败原因过长撑爆日志"
    static func testLogMessages() {
        let setup = QuerySetup.resolved(
            command: QueryCommand(executable: "/usr/bin/python3", arguments: ["/r/glm_usage_all.py", "--json"]),
            scriptPath: "/r/glm_usage_all.py", usesOverride: false)
        expect("启动行（默认命令、缓存命中）",
               startupLogMessage(version: "0.1.0", setup: setup, cacheHit: true, hasProxy: false, autoRefreshSec: 60, collapsed: false),
               "启动 版本=0.1.0 查询脚本=/r/glm_usage_all.py 命令覆盖=否 缓存=命中 代理变量=无 刷新间隔=60s 折叠=否")

        let overridden = QuerySetup.resolved(
            command: QueryCommand(executable: "/bin/sh", arguments: ["-c", "curl -H 'Authorization: Bearer SECRET' x"]),
            scriptPath: nil, usesOverride: true)
        let overrideLine = startupLogMessage(version: "0.1.0", setup: overridden, cacheHit: false, hasProxy: true,
                                             autoRefreshSec: 0, collapsed: true)
        expect("启动行（使用覆盖、关闭自动刷新）", overrideLine,
               "启动 版本=0.1.0 查询脚本=未找到 命令覆盖=是 缓存=未命中 代理变量=有 刷新间隔=0s 折叠=是")
        expectTrue("启动行不含覆盖命令原文", !overrideLine.contains("SECRET"))

        let missing = QuerySetup.scriptMissing(searchedFrom: "/a/b")
        expect("启动行（找不到脚本）",
               startupLogMessage(version: "0.1.0", setup: missing, cacheHit: false, hasProxy: false, autoRefreshSec: 60, collapsed: false),
               "启动 版本=0.1.0 查询脚本=未找到 命令覆盖=否 缓存=未命中 代理变量=无 刷新间隔=60s 折叠=否")

        expect("查询成功行（1/2 成功）", queryLogMessage(.success(sample), elapsed: 3.16), "查询成功 耗时=3.2s 订阅=1/2")
        expect("查询失败行（超时）", queryLogMessage(.failure(.timeout), elapsed: 25.02), "查询失败 耗时=25.0s 原因=查询失败: 查询超时")
        let longFailure = queryLogMessage(.failure(.empty(stderrTail: String(repeating: "长", count: 500))), elapsed: 1)
        expectTrue("过长的失败原因被截断", longFailure.count < 260 && longFailure.contains("查询失败 耗时=1.0s 原因=查询失败: 空响应"))
    }

    /// 标题行的拖动与点击判定（ps1:618-648）。抓"阈值写成 >=""拖回原位后被当成点击触发了刷新""上一轮手势的状态带进下一轮"
    static func testDragTracker() {
        var tracker = DragTracker()
        expect("没按下就松开：什么都不算", tracker.end(), .none)
        expect("没按下时的拖动事件被忽略", tracker.dragged(to: CGPoint(x: 50, y: 50)), nil as CGPoint?)

        tracker.begin(mouse: CGPoint(x: 100, y: 200), windowOrigin: CGPoint(x: 10, y: 20))
        expect("按下后处于跟踪中", tracker.isActive, true)
        expect("按下未动就松开算点击", tracker.end(), .click)
        expect("松开后复位", tracker.isActive, false)

        tracker.begin(mouse: CGPoint(x: 100, y: 200), windowOrigin: CGPoint(x: 10, y: 20))
        expect("位移 3pt 不算拖动", tracker.dragged(to: CGPoint(x: 103, y: 200)), nil as CGPoint?)
        expect("位移 3pt 后松开仍是点击", tracker.end(), .click)

        tracker.begin(mouse: CGPoint(x: 100, y: 200), windowOrigin: CGPoint(x: 10, y: 20))
        expect("位移 4pt 算拖动，窗口跟到新位置", tracker.dragged(to: CGPoint(x: 102, y: 202)), CGPoint(x: 12, y: 22) as CGPoint?)
        expect("拖回原位也还是拖动", tracker.dragged(to: CGPoint(x: 100, y: 200)), CGPoint(x: 10, y: 20) as CGPoint?)
        expect("拖动后松开算拖动", tracker.end(), .drag)

        tracker.begin(mouse: CGPoint(x: 0, y: 0), windowOrigin: CGPoint(x: 300, y: 400))
        expect("向左上拖：位移为负", tracker.dragged(to: CGPoint(x: -5, y: -7)), CGPoint(x: 295, y: 393) as CGPoint?)
        tracker.cancel()
        expect("取消后松开什么都不算", tracker.end(), .none)

        tracker.begin(mouse: CGPoint(x: 0, y: 0), windowOrigin: CGPoint(x: 0, y: 0))
        expect("上一轮的拖动标记不带进新一轮", tracker.isDragging, false)
    }

    // MARK: - 子进程读取、限时等待、单实例、找不到脚本的初态

    /// 带时限地读干两个管道。抓"两个管道先后读、互相堵死""写端迟迟不关时读端一直阻塞，超时结果报不出来"
    static func testDrainPipes() {
        let outPipe = Pipe()
        let errPipe = Pipe()
        let outData = Data("标准输出内容".utf8)
        let errData = Data("错误末行".utf8)
        try! outPipe.fileHandleForWriting.write(contentsOf: outData)
        try! errPipe.fileHandleForWriting.write(contentsOf: errData)

        // 写端先不关：读不到 EOF 也必须按截止时间返回，已到的数据不丢
        let started = Date()
        let partial = drainPipes(outPipe.fileHandleForReading, errPipe.fileHandleForReading, timeout: 0.3)
        expect("没读到 EOF 标记为不完整", partial.complete, false)
        expect("超时返回时 stdout 已读走", partial.stdout, outData)
        expect("超时返回时 stderr 已读走", partial.stderr, errData)
        expectTrue("等到截止时间才返回", Date().timeIntervalSince(started) >= 0.25)

        try! outPipe.fileHandleForWriting.close()
        try! errPipe.fileHandleForWriting.close()
        let done = drainPipes(outPipe.fileHandleForReading, errPipe.fileHandleForReading, timeout: 5)
        expect("写端关闭后读到 EOF：完整", done.complete, true)
        expect("EOF 之后没有新数据", done.stdout + done.stderr, Data())

        // 超过管道容量（64KB）很多的大输出：边写边读才能读干，不会死锁
        let bigPipe = Pipe()
        let closedPipe = Pipe()
        try! closedPipe.fileHandleForWriting.close()
        let big = Data(repeating: 0x7B, count: 300_000)
        DispatchQueue.global().async {
            bigPipe.fileHandleForWriting.write(big)
            bigPipe.fileHandleForWriting.closeFile()
        }
        let bigResult = drainPipes(bigPipe.fileHandleForReading, closedPipe.fileHandleForReading, timeout: 10)
        expect("大输出完整读到", bigResult.complete ? bigResult.stdout.count : -1, 300_000)
    }

    /// 限时等待条件成立。抓"条件一开始就成立却白等""到时不返回"
    static func testWaitUntil() {
        let atOnce = Date()
        expectTrue("条件已成立立即返回", waitUntil(timeout: 5) { true })
        expectTrue("没有白等", Date().timeIntervalSince(atOnce) < 1)
        let started = Date()
        expectTrue("条件一直不成立：到时返回 false", !waitUntil(timeout: 0.3) { false })
        expectTrue("确实等到了截止时间", Date().timeIntervalSince(started) >= 0.25)
        var polls = 0
        expectTrue("轮询中条件变为成立", waitUntil(timeout: 5) { polls += 1; return polls >= 3 })
    }

    /// 单实例锁：同一时刻只有一个持有者；持有者的文件描述关掉（进程退出）后自动释放。
    /// 抓"崩溃后留下死锁文件，再也起不来"
    static func testSingleInstanceLock() {
        let url = tempDir().appendingPathComponent("glmu-widget/instance.lock")
        guard let first = acquireSingleInstanceLock(at: url) else {
            expectTrue("第一次能拿到锁", false)
            return
        }
        expect("第二次拿不到锁", acquireSingleInstanceLock(at: url) == nil, true)
        close(first)
        guard let second = acquireSingleInstanceLock(at: url) else {
            expectTrue("释放后能重新拿到", false)
            return
        }
        close(second)
        expectTrue("锁文件已创建", FileManager.default.fileExists(atPath: url.path))
    }

    /// 找不到查询脚本时的初态：不发起查询，有缓存照常显示并标"缓存"，没有则状态行红字。
    /// 抓"找不到脚本却停在启动中""有缓存时不标缓存"
    static func testInitialStateScriptMissing() {
        let missing = QuerySetup.scriptMissing(searchedFrom: "/r/macos/dist")
        let resolved = QuerySetup.resolved(
            command: QueryCommand(executable: "/usr/bin/python3", arguments: ["/r/glm_usage_all.py", "--json"]),
            scriptPath: "/r/glm_usage_all.py", usesOverride: false)
        expect("能解析到命令：同普通的初态", initialDisplayState(cached: nil, setup: resolved), .starting)
        expect("能解析到命令：同普通的初态（有缓存）", initialDisplayState(cached: sample, setup: resolved),
               .ready(payload: sample, stale: true))
        let noCache = initialDisplayState(cached: nil, setup: missing)
        expect("找不到脚本、无缓存：状态行红字", noCache.statusText?.hasPrefix("找不到查询脚本: /r/macos/dist") ?? false, true)
        expect("找不到脚本、无缓存：没有可画的数据", noCache.payload, nil)
        let withCache = initialDisplayState(cached: sample, setup: missing)
        expect("找不到脚本、有缓存：数据照常显示", withCache.payload, sample)
        expect("找不到脚本、有缓存：标为缓存", withCache.isStale, true)
        expectTrue("找不到脚本、有缓存：状态里带查找目录（状态行与悬停提示用）",
                   withCache.statusText == nil && (withCache.bannerText?.hasPrefix("找不到查询脚本: /r/macos/dist") ?? false))
    }

    // MARK: - 位置记忆的锚点

    /// 位置记忆以左上角为锚点（同 ps1:564 存 Left/Top）：折叠、展开、内容变高都不挪动它。
    /// 抓"按左下角记忆：折叠后退出，再启动时向上长出屏幕顶""展开后标题行挪位"
    static func testWindowAnchor() {
        expect("锚点取左上角（y 是上边缘）", anchorOf(CGRect(x: 10, y: 100, width: 330, height: 300)),
               WindowAnchor(x: 10, y: 400))
        // 同一个锚点：展开 300 高与折叠 58 高，左上角都在同一处
        let expanded = frameForAnchor(WindowAnchor(x: 10, y: 400), size: CGSize(width: 330, height: 300))
        let collapsed = frameForAnchor(WindowAnchor(x: 10, y: 400), size: CGSize(width: 330, height: 58))
        expect("展开时还原", expanded, CGRect(x: 10, y: 100, width: 330, height: 300))
        expect("折叠时左上角不动", collapsed, CGRect(x: 10, y: 342, width: 330, height: 58))
        // 默认位置贴着屏幕顶：折叠后按锚点还原，仍在屏内
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 960)
        let topRight = defaultOrigin(visibleFrame: screen, size: CGSize(width: 330, height: 300))
        let anchor = anchorOf(CGRect(origin: topRight, size: CGSize(width: 330, height: 300)))
        expectTrue("默认位置折叠后还原仍在屏内",
                   hasUsableOverlap(frameForAnchor(anchor, size: CGSize(width: 330, height: 58)), visibleFrames: [screen]))
        expect("锚点与 frame 互逆", anchorOf(frameForAnchor(anchor, size: CGSize(width: 330, height: 58))), anchor)
    }
}

/// 内存版键值存储：代替 UserDefaults，让断言不碰真实的用户配置
final class MemoryStore: KeyValueStore {
    private var storage: [String: Any] = [:]
    func object(forKey key: String) -> Any? { storage[key] }
    func set(_ value: Any?, forKey key: String) { storage[key] = value }
}

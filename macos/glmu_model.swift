// =====================================================================
// GLM 用量悬浮小组件（macOS 侧）—— 纯逻辑
// 职责:   JSON 解码、输出校验、派生规则、状态、缓存、查询脚本定位、几何规则、日志
// 约定:   只依赖 Foundation 与 CoreGraphics，不碰 AppKit，可脱离界面做断言测试（macos/tests/）
// 对齐:   派生规则逐条对齐 windows/glmu_widget.ps1，注释里标注了对应的行号
// 设计稿: docs/plans/2026-11-28-macos-floating-widget-design.md
// =====================================================================
import CoreGraphics
import Foundation

// MARK: - 数据契约（glm_usage_all.py --json 的输出形态）

/// 单个限额维度（对应 glm_usage_all.py 的 parse_quota 输出行）
struct QuotaRow: Decodable, Equatable {
    var name: String
    var pct: Double
    var extra: String
    var reset: String
    var details: String

    init(name: String, pct: Double, extra: String, reset: String, details: String) {
        self.name = name
        self.pct = pct
        self.extra = extra
        self.reset = reset
        self.details = details
    }

    private enum CodingKeys: String, CodingKey { case name, pct, extra, reset, details }

    /// 宽松解码：百分比是数字、数字字符串、null 或缺失都接受（后两者按 0），文案字段缺失回空串
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        pct = loosePercent(c, .pct)
        extra = looseString(c, .extra)
        reset = looseString(c, .reset)
        details = looseString(c, .details)
    }
}

/// 单个订阅的查询结果
struct ProfileResult: Decodable, Equatable {
    var name: String
    var ok: Bool
    var level: String
    var rows: [QuotaRow]
    var error: String

    init(name: String, ok: Bool, level: String, rows: [QuotaRow], error: String) {
        self.name = name
        self.ok = ok
        self.level = level
        self.rows = rows
        self.error = error
    }

    private enum CodingKeys: String, CodingKey { case name, ok, level, rows, error }

    /// 宽松解码：档位、原因缺失回空串；rows 缺失回空数组，但类型不符要抛出，交给外层降级成失败订阅
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = looseString(c, .name)
        ok = looseBool(c, .ok)
        level = looseString(c, .level)
        rows = try c.decodeIfPresent([QuotaRow].self, forKey: .rows) ?? []
        error = looseString(c, .error)
    }
}

/// 一次查询的完整结果
struct UsagePayload: Decodable, Equatable {
    var queriedAt: String
    var pattern: String
    var results: [ProfileResult]
    /// API 余额条目；没有 balances 字段的旧 JSON 里是空数组
    var balances: [BalanceEntry]

    init(queriedAt: String, pattern: String, results: [ProfileResult], balances: [BalanceEntry] = []) {
        self.queriedAt = queriedAt
        self.pattern = pattern
        self.results = results
        self.balances = balances
    }

    private enum CodingKeys: String, CodingKey {
        case queriedAt = "queried_at"
        case pattern
        case results
        case balances
    }

    /// results 逐个解码：单个订阅结构异常时只把它降级成失败订阅，不拖垮整体
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        queriedAt = looseString(c, .queriedAt)
        pattern = looseString(c, .pattern)
        results = try c.decode([ProfileFallback].self, forKey: .results).map(\.value)
        // balances 是增量字段：缺失、为 null、不是数组都当没有，不让它拖垮订阅数据
        balances = (try? c.decodeIfPresent([BalanceEntry].self, forKey: .balances)) ?? []
    }
}

/// 单个 API 账户的余额条目（字段同 balance_providers.py 的 BalanceEntry）。
/// 金额在 JSON 里是字符串，按原文保存、不做浮点转换（同终端与 ps1:290-293）
struct BalanceEntry: Decodable, Equatable {
    var name: String
    var ok: Bool
    /// balance 是真查询，placeholder 是旧数据里的占位
    var kind: String
    var currency: String
    var total: String
    var granted: String
    var toppedUp: String
    /// 失败时的原因；成功时为空串
    var error: String

    private enum CodingKeys: String, CodingKey {
        case name, ok, kind, currency, total, granted, error
        case toppedUp = "topped_up"
    }

    /// 宽松解码：文案与金额缺失、为 null 或类型不符都回空串。
    /// 金额只认字符串——契约里就是字符串，转成数字再转回来会丢原文
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = looseString(c, .name)
        ok = looseBool(c, .ok)
        kind = looseString(c, .kind)
        currency = looseString(c, .currency)
        total = looseString(c, .total)
        granted = looseString(c, .granted)
        toppedUp = looseString(c, .toppedUp)
        error = looseString(c, .error)
    }

    init(name: String, ok: Bool, kind: String = "balance", currency: String = "", total: String = "",
         granted: String = "", toppedUp: String = "", error: String = "") {
        self.name = name
        self.ok = ok
        self.kind = kind
        self.currency = currency
        self.total = total
        self.granted = granted
        self.toppedUp = toppedUp
        self.error = error
    }

    /// 占位条目：查询失败且种类是 placeholder。它不是真失败，不占 chip（ps1:328、437）。
    /// 种类不分大小写：ps1 的 -eq 不分大小写
    var isPlaceholder: Bool { !ok && kind.lowercased() == "placeholder" }
}

/// 订阅解码的隔离壳：解码失败时降级为失败订阅，名称尽量保留
private struct ProfileFallback: Decodable {
    let value: ProfileResult

    private enum NameKey: String, CodingKey { case name }

    init(from decoder: Decoder) throws {
        do {
            value = try ProfileResult(from: decoder)
        } catch {
            let name = looseString(try decoder.container(keyedBy: NameKey.self), .name)
            value = ProfileResult(
                name: name.isEmpty ? "未知订阅" : name,
                ok: false, level: "", rows: [],
                error: "解析失败: " + decodeErrorBrief(error))
        }
    }
}

/// 宽松取字符串：缺失、null 或类型不符都回空串
private func looseString<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> String {
    (try? c.decodeIfPresent(String.self, forKey: key)) ?? ""
}

/// 宽松取百分比：数字直接用，数字字符串转一下，其余按 0
private func loosePercent<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Double {
    if let number = try? c.decodeIfPresent(Double.self, forKey: key) { return number }
    if let text = try? c.decodeIfPresent(String.self, forKey: key) { return Double(text) ?? 0 }
    return 0
}

/// 宽松取布尔：布尔直接用，非零数字也算真，其余为假
private func looseBool<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Bool {
    if let flag = try? c.decodeIfPresent(Bool.self, forKey: key) { return flag }
    if let number = try? c.decodeIfPresent(Double.self, forKey: key) { return number != 0 }
    return false
}

/// 把解码错误压成一句中文原因（带出出错字段），用于红字提示
private func decodeErrorBrief(_ error: Error) -> String {
    guard let decodingError = error as? DecodingError else { return error.localizedDescription }
    func field(_ context: DecodingError.Context) -> String {
        context.codingPath.last?.stringValue ?? "根节点"
    }
    switch decodingError {
    case .typeMismatch(_, let context):
        return field(context) + " 类型不符"
    case .valueNotFound(_, let context):
        return field(context) + " 为 null"
    case .keyNotFound(let key, _):
        return "缺少字段 " + key.stringValue
    case .dataCorrupted(let context):
        return context.debugDescription
    @unknown default:
        return "未知解码错误"
    }
}

// MARK: - 输出校验（ps1:155-165 的三道校验：非空 → 以 { 开头 → 解析 JSON）

/// 查询失败的原因分类：三道校验的失败 + 进程层面的失败
enum QueryFailure: Error, Equatable {
    /// stdout 为空，附 stderr 末行
    case empty(stderrTail: String)
    /// stdout 不以 { 开头，附输出开头
    case notJson(head: String)
    /// JSON 解析失败，附原因
    case parseFailed(String)
    /// 超过 25s 被强杀
    case timeout
    /// 解释器或脚本无法启动，附系统错误信息
    case launchFailed(String)
    /// 启动时定位不到查询脚本，附排查提示
    case scriptNotFound(String)
}

/// 把子进程的 stdout / stderr 按三道校验分类。成功时不看退出码：
/// 任一订阅失败脚本就返回 1，但 JSON 照常完整输出
func classifyOutput(stdout: String, stderr: String) -> Result<UsagePayload, QueryFailure> {
    let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
        return .failure(.empty(stderrTail: tailLine(stderr)))
    }
    if !trimmed.hasPrefix("{") {
        return .failure(.notJson(head: headSnippet(stdout)))
    }
    do {
        let payload = try JSONDecoder().decode(UsagePayload.self, from: Data(trimmed.utf8))
        return .success(payload)
    } catch {
        return .failure(.parseFailed(decodeErrorBrief(error)))
    }
}

/// 取最后一个非空行并截断，用于把 stderr 的原因带进红字提示
func tailLine(_ text: String, maxChars: Int = 200) -> String {
    let lines = text
        .split(whereSeparator: { $0.isNewline })
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    guard let last = lines.last else { return "" }
    return String(last.prefix(maxChars))
}

/// 去首尾空白、连续换行折叠成单个空格后截取开头（同 ps1:161-162）
func headSnippet(_ text: String, maxChars: Int = 120) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var collapsed = ""
    var pendingSpace = false
    // 用 isNewline 判断：CRLF 在 Swift 里是一个字符簇，逐字符比较 "\r"、"\n" 都不命中
    for ch in trimmed {
        if ch.isNewline {
            pendingSpace = true
            continue
        }
        if pendingSpace {
            collapsed.append(" ")
            pendingSpace = false
        }
        collapsed.append(ch)
    }
    return String(collapsed.prefix(maxChars))
}

// MARK: - 派生规则（逐条对齐 windows/glmu_widget.ps1）

/// 身份色调色板，顺序同 ps1:104
let ACCENT_PALETTE = ["#89B4FA", "#A6E3A1", "#F5C2E7", "#FAB387", "#CBA6F7", "#94E2D5"]
/// 已用 <60% 的绿（ps1:98）
let HEX_GREEN = "#A6E3A1"
/// 已用 60%~85% 的黄（ps1:99）
let HEX_YELLOW = "#F9E2AF"
/// 已用 >=85% 或出错的红（ps1:100）
let HEX_RED = "#F38BA8"

/// 状态栏 chip 的展示信息
struct ChipInfo: Equatable {
    /// 简写
    var short: String
    /// 身份色
    var accentHex: String
    /// 下行文字：小时窗口已用百分比；nil 表示收起下行
    var valueText: String?
    /// 下行颜色
    var valueHex: String
    /// 悬停文案
    var tooltip: String
}

/// 简写规则用的正则（ps1:299）
private let shortLabelRegex = try! NSRegularExpression(pattern: #"^(\d{1,2})[-_ ]*([A-Za-z])"#)

/// 简写："01-wanghao-glm-flash-bigmodel" -> "01-w"（序号 + 首字母）；不匹配则用全名（ps1:298-302）
func shortLabel(_ name: String) -> String {
    let text = name as NSString
    guard let match = shortLabelRegex.firstMatch(in: name, range: NSRange(location: 0, length: text.length)) else {
        return name
    }
    return text.substring(with: match.range(at: 1)) + "-" + text.substring(with: match.range(at: 2))
}

/// 身份色：名称各字符的 UTF-16 码元求和，对调色板长度取模，保证同名订阅取色稳定（ps1:106-111）
func accentHex(_ name: String) -> String {
    let sum = name.utf16.reduce(0) { $0 + Int($1) }
    return ACCENT_PALETTE[sum % ACCENT_PALETTE.count]
}

/// 阈值配色：按原始值比较，>=85 红、>=60 黄、其余绿（ps1:123-128）
func pctColorHex(_ pct: Double) -> String {
    if pct >= 85 { return HEX_RED }
    if pct >= 60 { return HEX_YELLOW }
    return HEX_GREEN
}

/// 百分比显示：截断取整（同 ps1 的 [int]，ps1:252、355）
func formatPct(_ pct: Double) -> String {
    let whole = pct.rounded(.towardZero)
    guard whole.isFinite, abs(whole) < 1e15 else { return "?%" }
    return "\(Int(whole))%"
}

/// 重置时间去掉年份前缀以节省宽度；空值与"未知"统一为"未知"（ps1:130-134）
func formatReset(_ ts: String) -> String {
    if ts.isEmpty || ts == "未知" { return "未知" }
    if ts.prefix(4).allSatisfy({ $0.isASCII && $0.isNumber }), ts.dropFirst(4).first == "-" {
        return String(ts.dropFirst(5))
    }
    return ts
}

/// chip 取名称含"小时窗口"的第一行；没有该维度返回 nil（ps1:347、358-361）
func windowRow(_ profile: ProfileResult) -> QuotaRow? {
    profile.rows.first { $0.name.contains("小时窗口") }
}

/// 单个订阅的 chip 内容与悬停文案（ps1:335-365）
func chipInfo(_ profile: ProfileResult) -> ChipInfo {
    let short = shortLabel(profile.name)
    let accent = accentHex(profile.name)
    guard profile.ok else {
        return ChipInfo(short: short, accentHex: accent, valueText: "✗", valueHex: HEX_RED,
                        tooltip: short + " 查询失败: " + profile.error)
    }
    if let win = windowRow(profile) {
        let shown = formatPct(win.pct)
        return ChipInfo(short: short, accentHex: accent, valueText: shown, valueHex: pctColorHex(win.pct),
                        tooltip: "\(short) \(win.name) 已用 \(shown) · \(win.extra) · 重置 \(formatReset(win.reset))")
    }
    return ChipInfo(short: short, accentHex: accent, valueText: nil, valueHex: HEX_GREEN,
                    tooltip: "\(short)（\(profile.level)）无小时窗口维度")
}

/// 标题行整体悬停：首行更新时间与订阅成功数（不含余额），其后每个订阅一行，最后是每个余额 chip 一行（ps1:332-366、454-457）
func statusTooltip(_ payload: UsagePayload) -> String {
    let okCount = payload.results.filter(\.ok).count
    var lines = ["更新于 \(payload.queriedAt) · \(okCount)/\(payload.results.count)"]
    lines += payload.results.map { chipInfo($0).tooltip }
    lines += payload.balances.compactMap { balanceChipInfo($0)?.tooltip }
    return lines.joined(separator: "\n")
}

// MARK: - 余额的派生规则（逐条对齐 ps1:281-293、433-460）

/// 正文色（ps1:96）
let HEX_TEXT = "#CDD6F4"
/// 标题与档位的蓝（ps1:97）；余额卡片的强调色固定用它（ps1:301）
let HEX_ACCENT = "#89B4FA"

/// 币种代码 → 展示符号，未收录的用代码本身。不分大小写，同 ps1:281-288 的 switch
func currencySymbol(_ code: String) -> String {
    switch code.uppercased() {
    case "CNY": return "¥"
    case "USD": return "$"
    default: return code
    }
}

/// 余额条目的值展示："¥168.92（充值 168.92 · 赠送 0.00）"。金额按 JSON 原文，不做浮点转换（ps1:290-293）
func balanceValueText(_ balance: BalanceEntry) -> String {
    "\(currencySymbol(balance.currency))\(balance.total)（充值 \(balance.toppedUp) · 赠送 \(balance.granted)）"
}

/// 余额 chip 下行的金额："¥168.92"，两位小数。总额缺失或不是数字按 0（ps1:446-449）；
/// 先去掉首尾空白，是为了容忍脚本输出里多出来的空白
func balanceAmountText(_ balance: BalanceEntry) -> String {
    let parsed = Double(balance.total.trimmingCharacters(in: .whitespaces)) ?? 0
    let amount = parsed.isFinite ? parsed : 0
    return currencySymbol(balance.currency) + String(format: "%.2f", amount)
}

/// 单个余额条目的 chip 内容与悬停文案（ps1:433-461）
func balanceChipInfo(_ balance: BalanceEntry) -> ChipInfo? {
    // 占位条目不是真失败，不占 chip（ps1:437）
    if balance.isPlaceholder { return nil }
    // 上行取前两个字符，防止 chip 过宽；按字符而不是码元截取，免得把一个字拆成半个（ps1:444）
    let short = String(balance.name.prefix(2))
    // 身份色按服务商全名取，完整名进悬停文案（ps1:439）
    let accent = accentHex(balance.name)
    guard balance.ok else {
        return ChipInfo(short: short, accentHex: accent, valueText: "✗", valueHex: HEX_RED,
                        tooltip: balance.name + " 余额查询失败: " + balance.error)
    }
    return ChipInfo(short: short, accentHex: accent, valueText: balanceAmountText(balance), valueHex: HEX_TEXT,
                    tooltip: balance.name + " 余额 " + balanceValueText(balance))
}

extension UsagePayload {
    /// 标题行的全部 chip：订阅在前，余额在后（同 ps1:435 起两个循环的先后）
    var chips: [ChipInfo] {
        results.map { chipInfo($0) } + balances.compactMap { balanceChipInfo($0) }
    }
}

/// 文字的色调：模型层只说"是哪一类"，界面层据此选颜色
enum TextTone: Equatable {
    /// 正文色
    case text
    /// 暗色（次要信息）
    case dim
    /// 红字（出错）
    case red
}

/// "API 余额"卡片里的一行
struct BalanceLine: Equatable {
    var text: String
    var tone: TextTone
}

/// "API 余额"卡片的各行，顺序同 JSON：成功是正文色加余额值文案，占位是暗色，其余失败是红字（ps1:323-335）
func balanceLines(_ balances: [BalanceEntry]) -> [BalanceLine] {
    balances.map { balance in
        if balance.ok {
            return BalanceLine(text: balance.name + "  " + balanceValueText(balance), tone: .text)
        }
        let tone: TextTone = balance.isPlaceholder ? .dim : .red
        return BalanceLine(text: balance.name + "  " + balance.error, tone: tone)
    }
}

// MARK: - 失败文案与展示状态机（设计稿 §6、§7.1）

/// 次要信息的灰（ps1:97）
let HEX_DIM = "#9399B2"

/// 把失败原因拼成一行提示文案
func failureText(_ failure: QueryFailure) -> String {
    switch failure {
    case .empty(let stderrTail):
        return stderrTail.isEmpty ? "查询失败: 空响应" : "查询失败: 空响应 · " + stderrTail
    case .notJson(let head):
        return "查询失败: 输出非 JSON: " + head
    case .parseFailed(let reason):
        return "查询失败: JSON 解析失败: " + reason
    case .timeout:
        return "查询失败: 查询超时"
    case .launchFailed(let reason):
        return "查询失败: " + reason
    case .scriptNotFound(let hint):
        return "找不到查询脚本: " + hint
    }
}

/// 界面展示状态：界面层只负责把它画出来，显示什么由这里决定
enum DisplayState: Equatable {
    /// 启动中，还没有任何数据
    case starting
    /// 手动刷新进行中：chip 位置显示"查询中…"，previous 是刷新前的数据
    case querying(previous: UsagePayload?)
    /// 整体查询失败：有旧数据时保留为 snapshot 并标"缓存"，没有则状态行红字
    case failure(text: String, snapshot: UsagePayload?)
    /// 查询成功或启动时载入的缓存；stale 为 true 表示是此前成功的结果、尚未刷新成功
    case ready(payload: UsagePayload, stale: Bool)
}

/// 启动初态：有缓存先渲染并标"缓存"，没有缓存为"启动中…"
func loadInitialState(cached: UsagePayload?) -> DisplayState {
    if let cached = cached {
        return .ready(payload: cached, stale: true)
    }
    return .starting
}

/// 发起查询前的新状态：自动刷新不改显示；手动刷新显示"查询中…"并记住旧数据
func beginQuery(_ state: DisplayState, manual: Bool) -> DisplayState {
    guard manual else { return state }
    return .querying(previous: state.payload)
}

/// 查询结束后的新状态：成功进入就绪态并清掉缓存标；失败保留旧数据为快照
func applyQueryResult(_ state: DisplayState, result: Result<UsagePayload, QueryFailure>) -> DisplayState {
    switch result {
    case .success(let payload):
        return .ready(payload: payload, stale: false)
    case .failure(let failure):
        return .failure(text: failureText(failure), snapshot: state.payload)
    }
}

extension DisplayState {
    /// 当前要画成卡片的数据；没有则 nil
    var payload: UsagePayload? {
        switch self {
        case .starting: return nil
        case .querying(let previous): return previous
        case .failure(_, let snapshot): return snapshot
        case .ready(let payload, _): return payload
        }
    }

    /// 标题行的 chip；nil 表示状态行显示文字
    var chips: [ChipInfo]? {
        switch self {
        case .starting, .querying: return nil
        case .failure(_, let snapshot): return snapshot?.chips
        case .ready(let payload, _): return payload.chips
        }
    }

    /// 状态行文字；nil 表示显示 chip
    var statusText: String? {
        switch self {
        case .starting: return "启动中…"
        case .querying: return "查询中…"
        case .failure(let text, let snapshot): return snapshot == nil ? text : nil
        case .ready: return nil
        }
    }

    /// 状态行颜色
    var statusHex: String {
        switch self {
        case .starting, .ready: return HEX_DIM
        case .querying: return HEX_YELLOW
        case .failure: return HEX_RED
        }
    }

    /// 是否处于"缓存"状态：显示的是此前成功的结果，最近一次查询未成功
    var isStale: Bool {
        switch self {
        case .starting, .querying: return false
        case .failure(_, let snapshot): return snapshot != nil
        case .ready(_, let stale): return stale
        }
    }

    /// 内容区顶部的橙字原因；没有则 nil
    var bannerText: String? {
        switch self {
        case .failure(let text, let snapshot): return snapshot == nil ? nil : text
        default: return nil
        }
    }

    /// 标题行整体悬停文案：缓存态把失败原因放在最前
    var titleTooltip: String {
        var lines: [String] = []
        if let banner = bannerText {
            lines.append(banner)
        }
        if let payload = payload {
            lines += statusTooltip(payload).components(separatedBy: "\n")
        }
        return lines.joined(separator: "\n")
    }
}
// MARK: - 状态记忆（设计稿 §5.4）

/// 小组件记忆的状态
struct WidgetState: Equatable {
    /// 窗口左上角的 x（锚点见 WindowAnchor）；nil 表示尚未记忆
    var winX: Double? = nil
    /// 窗口上边缘的 y（AppKit 坐标，原点在左下）；nil 表示尚未记忆
    var winY: Double? = nil
    /// 是否折叠
    var collapsed: Bool = false
    /// 自动刷新间隔（秒），0 关闭
    var autoRefreshSec: Int = 60
    /// 查询命令覆盖；nil 表示用默认推导
    var queryCommand: String? = nil
}

/// UserDefaults 键名（域 com.glmu.widget）
enum StateKey {
    static let winX = "winX"
    static let winY = "winY"
    static let collapsed = "collapsed"
    static let autoRefreshSec = "autoRefreshSec"
    static let queryCommand = "queryCommand"
}

/// 键值存储抽象：生产用 UserDefaults，断言用内存实现
protocol KeyValueStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: KeyValueStore {}

/// 严格取数：布尔桥接后也是数字，这里把布尔排除掉，避免 true 被当成坐标 1
private func strictDouble(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return number.doubleValue
}

/// 严格取布尔：只接受真正的布尔值
private func strictBool(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
}

/// 读状态：缺失或类型错乱的值一律回默认；刷新间隔为负也回默认
func loadState(from store: KeyValueStore) -> WidgetState {
    var state = WidgetState()
    state.winX = strictDouble(store.object(forKey: StateKey.winX))
    state.winY = strictDouble(store.object(forKey: StateKey.winY))
    state.collapsed = strictBool(store.object(forKey: StateKey.collapsed)) ?? false
    if let interval = strictDouble(store.object(forKey: StateKey.autoRefreshSec)), interval >= 0 {
        state.autoRefreshSec = Int(interval)
    }
    state.queryCommand = (store.object(forKey: StateKey.queryCommand) as? String)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if state.queryCommand?.isEmpty == true { state.queryCommand = nil }
    return state
}

/// 写状态：值为 nil 的键会被清掉
func saveState(_ state: WidgetState, to store: KeyValueStore) {
    store.set(state.winX, forKey: StateKey.winX)
    store.set(state.winY, forKey: StateKey.winY)
    store.set(state.collapsed, forKey: StateKey.collapsed)
    store.set(state.autoRefreshSec, forKey: StateKey.autoRefreshSec)
    store.set(state.queryCommand, forKey: StateKey.queryCommand)
}
// MARK: - 磁盘缓存（设计稿 §6）

/// 覆盖磁盘缓存的条件：JSON 合法且至少一个订阅成功
func shouldOverwriteCache(_ payload: UsagePayload) -> Bool {
    payload.results.contains { $0.ok }
}

/// 读缓存；不存在或损坏都当没有
func loadCache(at url: URL) -> UsagePayload? {
    guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
    if case .success(let payload) = classifyOutput(stdout: raw, stderr: "") {
        return payload
    }
    return nil
}

/// 写缓存，存查询输出的原文
func saveCache(raw: String, at url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try raw.write(to: url, atomically: true, encoding: .utf8)
}

// MARK: - 查询脚本定位（设计稿 §5.1；思路同 ps1:34-53 的自位置推导）

/// 从 .app 所在目录起逐层向上找 glm_usage_all.py，最多检查 maxLevels 层目录
func locateQueryScript(from bundleDir: URL, maxLevels: Int = 3, fileManager: FileManager = .default) -> URL? {
    var directory: URL? = bundleDir
    for _ in 0..<maxLevels {
        guard let current = directory else { return nil }
        let candidate = current.appendingPathComponent("glm_usage_all.py", isDirectory: false)
        if fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }
        directory = current.deletingLastPathComponent()
    }
    return nil
}
// MARK: - 几何规则（设计稿 §5.3、§5.4）

/// 左上角钉住地改高：AppKit 坐标原点在左下，高度变小则 y 上移
func frameKeepingTopLeft(_ frame: CGRect, newHeight: CGFloat) -> CGRect {
    CGRect(x: frame.minX, y: frame.maxY - newHeight, width: frame.width, height: newHeight)
}

/// 窗口与任一屏幕可见区的重叠是否达到"宽超过 60pt 且高超过 40pt"；达到即算可见（规则同 ps1:543）
func hasUsableOverlap(_ frame: CGRect, visibleFrames: [CGRect]) -> Bool {
    for visible in visibleFrames {
        let overlap = frame.intersection(visible)
        if !overlap.isNull && overlap.width > 60 && overlap.height > 40 {
            return true
        }
    }
    return false
}

/// 可见区右上角、边距 margin 的窗口原点
func defaultOrigin(visibleFrame: CGRect, size: CGSize, margin: CGFloat = 16) -> CGPoint {
    CGPoint(x: visibleFrame.maxX - size.width - margin, y: visibleFrame.maxY - size.height - margin)
}
// MARK: - 运行日志（设计稿 §7.2）

/// 追加写带时间戳的日志行；文件超过上限时清空重来
final class WidgetLog {
    /// 日志文件
    let url: URL
    /// 超过多少字节就清空
    let maxBytes: Int
    private let formatter: DateFormatter

    init(url: URL, maxBytes: Int = 262_144) {
        self.url = url
        self.maxBytes = maxBytes
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    }

    /// 文件超过上限时清空
    func rotateIfNeeded() {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue else { return }
        if size > maxBytes {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 追加一行
    func append(_ message: String) {
        let line = formatter.string(from: Date()) + " " + message + "\n"
        let parent = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if let handle = FileHandle(forWritingAtPath: url.path) {
            defer { try? handle.close() }
            _ = handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8) ?? Data())
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - 环境自检（设计稿 §7.2、§7.3）

/// 子进程环境里是否带代理类变量：只看有无，不看值
func hasProxyVariables(_ env: [String: String]) -> Bool {
    ["http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"]
        .contains { env[$0] != nil }
}

// MARK: - 查询命令解析（设计稿 §5.1）

/// 解释器固定用系统自带的 python3：Finder 启动没有 shell 的 PATH，SwiftBar 插件用的也是它
let PYTHON_INTERPRETER = "/usr/bin/python3"
/// 用户覆盖的命令交给它执行
let SYSTEM_SHELL = "/bin/sh"

/// 要启动的子进程：可执行文件与参数分开保存，不拼成字符串
struct QueryCommand: Equatable {
    var executable: String
    var arguments: [String]
}

/// 查询命令从哪来
enum QuerySetup: Equatable {
    /// 能发起查询。scriptPath 是定位到的脚本，没有则为 nil；usesOverride 为 true 表示用的是 queryCommand 覆盖
    case resolved(command: QueryCommand, scriptPath: String?, usesOverride: Bool)
    /// 既定位不到脚本、也没有覆盖：searchedFrom 是开始查找的目录
    case scriptMissing(searchedFrom: String)
}

/// 解析查询命令（思路同 ps1:34-53）。bundleDir 是 .app 所在目录，从它向上最多查 maxLevels 层。
/// 默认命令直接起解释器，不经 shell：超时强杀时杀的一定是 python 本身。
/// 覆盖命令原样交给 /bin/sh -c，引号、管道、环境变量前缀都按用户写的生效
func resolveQuerySetup(override: String?, bundleDir: URL, fileManager: FileManager = .default, maxLevels: Int = 3) -> QuerySetup {
    let scriptPath = locateQueryScript(from: bundleDir, maxLevels: maxLevels, fileManager: fileManager)?.path
    let trimmed = override?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !trimmed.isEmpty {
        return .resolved(command: QueryCommand(executable: SYSTEM_SHELL, arguments: ["-c", trimmed]),
                         scriptPath: scriptPath, usesOverride: true)
    }
    guard let scriptPath else {
        return .scriptMissing(searchedFrom: bundleDir.path)
    }
    return .resolved(command: QueryCommand(executable: PYTHON_INTERPRETER, arguments: [scriptPath, "--json"]),
                     scriptPath: scriptPath, usesOverride: false)
}

// MARK: - 内容区提示与启动显示（设计稿 §5.3、§7.1）

/// 内容区顶部的提示块
enum Notice: Equatable {
    /// 整体失败且没有旧数据：原因写全
    case failure(String)
    /// 找不到查询脚本：排查写法
    case scriptMissing(lines: [NoticeLine])
}

/// 提示块里的一行；isCommand 为 true 的行是要照着敲的命令，用等宽字体显示
struct NoticeLine: Equatable {
    var text: String
    var isCommand: Bool
}

/// 内容区该放什么提示。有缓存的失败由"缓存"小标和顶部橙字负责，这里不重复
func contentNotice(state: DisplayState, setup: QuerySetup) -> Notice? {
    if case .scriptMissing(let searchedFrom) = setup {
        return .scriptMissing(lines: scriptMissingHint(searchedFrom: searchedFrom))
    }
    if case .failure(let text, nil) = state {
        return .failure(text)
    }
    return nil
}

/// 内容区顶部要不要橙字原因。找不到脚本时原因由红字提示的第一行负责，不另画横幅——
/// 否则同一句话连着出现两遍
func bannerText(state: DisplayState, setup: QuerySetup) -> String? {
    if case .scriptMissing = setup { return nil }
    return state.bannerText
}

/// 找不到脚本的原因说明：从哪个目录找起、向上找了几层。状态行文字与红字提示的第一行共用
private func scriptMissingReason(_ searchedFrom: String) -> String {
    "\(searchedFrom) 及其上 3 层目录内没有 glm_usage_all.py"
}

/// 找不到查询脚本时窗口里的排查写法（对应 ps1:47-52 的弹窗，这里改为窗口内提示、不退出）
func scriptMissingHint(searchedFrom: String) -> [NoticeLine] {
    [
        NoticeLine(text: "在 \(scriptMissingReason(searchedFrom))，不会发起查询。", isCommand: false),
        NoticeLine(text: "把它放回仓库的 macos/dist/ 下，或者指定完整的查询命令后重新启动：", isCommand: false),
        NoticeLine(text: "defaults write com.glmu.widget queryCommand \"/usr/bin/python3 /完整路径/glm_usage_all.py --json\"", isCommand: true),
        NoticeLine(text: "恢复默认：", isCommand: false),
        NoticeLine(text: "defaults delete com.glmu.widget queryCommand", isCommand: true),
    ]
}

/// 启动时的首个查询：没有缓存就把"启动中…"换成"查询中…"，有缓存保持原样不闪（设计稿 §5.3）
func beginInitialQuery(_ state: DisplayState) -> DisplayState {
    guard state.payload == nil else { return state }
    return .querying(previous: nil)
}

// MARK: - 日志行（设计稿 §7.2）

private func yesNo(_ flag: Bool) -> String {
    flag ? "是" : "否"
}

/// 启动行：版本、查询脚本、是否用覆盖、缓存是否命中、子进程环境有没有代理变量、刷新间隔、折叠状态。
/// 不记覆盖命令的原文，代理变量只记有无
func startupLogMessage(version: String, setup: QuerySetup, cacheHit: Bool, hasProxy: Bool,
                       autoRefreshSec: Int, collapsed: Bool) -> String {
    var script = "未找到"
    var usesOverride = false
    if case .resolved(_, let scriptPath, let override) = setup {
        script = scriptPath ?? "未找到"
        usesOverride = override
    }
    let cache = cacheHit ? "命中" : "未命中"
    let proxy = hasProxy ? "有" : "无"
    return "启动 版本=\(version) 查询脚本=\(script) 命令覆盖=\(yesNo(usesOverride)) 缓存=\(cache) "
        + "代理变量=\(proxy) 刷新间隔=\(autoRefreshSec)s 折叠=\(yesNo(collapsed))"
}

/// 查询行：成败、耗时、订阅成功数或失败原因（原因过长时截断）
func queryLogMessage(_ result: Result<UsagePayload, QueryFailure>, elapsed: TimeInterval) -> String {
    let duration = String(format: "%.1f", elapsed)
    switch result {
    case .success(let payload):
        let okCount = payload.results.filter(\.ok).count
        return "查询成功 耗时=\(duration)s 订阅=\(okCount)/\(payload.results.count)"
    case .failure(let failure):
        return "查询失败 耗时=\(duration)s 原因=" + tailLine(failureText(failure), maxChars: 200)
    }
}

// MARK: - 标题行手势判定（ps1:618-648）

/// 一次标题行手势的结局
enum DragOutcome: Equatable {
    /// 没有按下，或手势被取消
    case none
    /// 按下后没拖动就松开：算点击
    case click
    /// 拖动过
    case drag
}

/// 标题行的拖动与点击判定。界面层只把全局鼠标位置喂进来，窗口原点和手势结局由这里算，
/// 不涉及坐标系换算
struct DragTracker {
    /// 曼哈顿位移超过它才算拖动（ps1:631）
    static let threshold: CGFloat = 3

    /// 是否按着
    private(set) var isActive = false
    /// 这次按住期间是否已经判定为拖动；一旦判定，拖回原位也仍是拖动
    private(set) var isDragging = false
    private var startMouse = CGPoint.zero
    private var startOrigin = CGPoint.zero

    /// 按下：记下鼠标位置与窗口原点
    mutating func begin(mouse: CGPoint, windowOrigin: CGPoint) {
        startMouse = mouse
        startOrigin = windowOrigin
        isActive = true
        isDragging = false
    }

    /// 鼠标移动。没按着、或还没超过阈值时返回 nil；拖动中返回窗口应移到的原点
    mutating func dragged(to mouse: CGPoint) -> CGPoint? {
        guard isActive else { return nil }
        let dx = mouse.x - startMouse.x
        let dy = mouse.y - startMouse.y
        if !isDragging, abs(dx) + abs(dy) > Self.threshold {
            isDragging = true
        }
        guard isDragging else { return nil }
        return CGPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
    }

    /// 松开：按手势结局归类，然后复位
    mutating func end() -> DragOutcome {
        defer { reset() }
        guard isActive else { return .none }
        return isDragging ? .drag : .click
    }

    /// 取消手势（比如鼠标事件序列被打断）：复位且什么都不触发
    mutating func cancel() {
        reset()
    }

    private mutating func reset() {
        isActive = false
        isDragging = false
    }
}

// MARK: - 子进程读取与限时等待（设计稿 §6、§7.1）

/// 两个管道读到的内容；complete 为 true 表示两边都读到了 EOF
struct PipeOutput {
    var stdout = Data()
    var stderr = Data()
    var complete = false
}

/// 在 timeout 之内把两个管道读干（两边同时等，谁有数据读谁）。到时还没读到 EOF 就带着已有数据返回，
/// complete 为 false。不用"先读完一个再读另一个"：后一个管道写满 64KB 时子进程会被堵住，两边互相等
func drainPipes(_ stdout: FileHandle, _ stderr: FileHandle, timeout: TimeInterval) -> PipeOutput {
    var output = PipeOutput()
    let deadline = Date().addingTimeInterval(timeout)
    // fds[0] 是标准输出、fds[1] 是标准错误；读到 EOF 后把 fd 置成 -1，poll 就不再等它
    var fds = [pollfd(fd: stdout.fileDescriptor, events: Int16(POLLIN), revents: 0),
               pollfd(fd: stderr.fileDescriptor, events: Int16(POLLIN), revents: 0)]
    var buffer = [UInt8](repeating: 0, count: 65_536)

    while fds.contains(where: { $0.fd >= 0 }) {
        let remaining = deadline.timeIntervalSinceNow
        if remaining <= 0 { return output }
        let ready = poll(&fds, nfds_t(fds.count), Int32((remaining * 1000).rounded(.up)))
        if ready < 0 {
            if errno == EINTR { continue }
            return output
        }
        for index in fds.indices where fds[index].fd >= 0 && fds[index].revents != 0 {
            let descriptor = fds[index].fd
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                if index == 0 {
                    output.stdout.append(buffer, count: count)
                } else {
                    output.stderr.append(buffer, count: count)
                }
            } else if count == 0 || errno != EINTR {
                // 读到 0 是 EOF；读出错且不是被信号打断，也当作这一路结束
                fds[index].fd = -1
            }
        }
    }
    output.complete = true
    return output
}

/// 限时轮询等条件成立：成立返回 true，到时仍不成立返回 false。先查一次再等，条件已成立时不空等
@discardableResult
func waitUntil(timeout: TimeInterval, pollInterval: TimeInterval = 0.02, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if condition() { return true }
        let remaining = deadline.timeIntervalSinceNow
        if remaining <= 0 { return false }
        usleep(useconds_t(min(remaining, pollInterval) * 1_000_000))
    }
}

// MARK: - 单实例（设计稿 §7.1）

/// 拿单实例锁：拿到了返回持有的文件描述（进程存活期间不要关），已被占用返回 nil。
/// 用文件锁而不是"锁文件存不存在"：持有者崩溃时内核自动释放，不会留下死锁
func acquireSingleInstanceLock(at url: URL) -> Int32? {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let descriptor = open(url.path, O_CREAT | O_RDWR, 0o600)
    guard descriptor >= 0 else { return nil }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        close(descriptor)
        return nil
    }
    return descriptor
}

// MARK: - 启动时的展示状态（设计稿 §6）

/// 启动时的展示状态：找不到查询脚本时不发起查询，有缓存照常显示并标"缓存"，没有则状态行红字
func initialDisplayState(cached: UsagePayload?, setup: QuerySetup) -> DisplayState {
    guard case .scriptMissing(let searchedFrom) = setup else {
        return loadInitialState(cached: cached)
    }
    return .failure(text: failureText(.scriptNotFound(scriptMissingReason(searchedFrom))), snapshot: cached)
}

// MARK: - 位置记忆的锚点（设计稿 §5.4）

/// 位置记忆的锚点：窗口左上角。AppKit 坐标原点在屏幕左下，所以 y 记的是上边缘。
/// 以左上角为锚点，折叠、展开、内容变高都不挪动标题行；同 ps1:564 存的 Left / Top。
/// 按左下角记忆的话，在右上角折叠后退出、再启动时窗口会向上长出屏幕顶
struct WindowAnchor: Equatable {
    var x: Double
    var y: Double
}

func anchorOf(_ frame: CGRect) -> WindowAnchor {
    WindowAnchor(x: Double(frame.minX), y: Double(frame.maxY))
}

/// 按锚点和当前尺寸还原窗口 frame
func frameForAnchor(_ anchor: WindowAnchor, size: CGSize) -> CGRect {
    CGRect(x: anchor.x, y: anchor.y - size.height, width: size.width, height: size.height)
}

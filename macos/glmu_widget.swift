// =====================================================================
// GLM 用量悬浮小组件（macOS 侧）—— 界面与调度
// 职责:   悬浮面板（置顶、不抢焦点、可拖动、可折叠）的绘制与交互、查询调度、状态记忆
// 约定:   显示什么由 glmu_model.swift 的 DisplayState 决定，这里只负责画出来和接事件；
//         排版全部手工计算（不依赖 Auto Layout），窗口高度按内容实算
// 对齐:   行为逐条对齐 windows/glmu_widget.ps1，注释里标注了对应的行号
// 设计稿: docs/plans/2026-11-28-macos-floating-widget-design.md
// =====================================================================
import AppKit

// MARK: - 配色与排版常量

/// 界面配色（色值常量在模型文件里）
enum Palette {
    /// 正文（ps1:96）
    static let text = NSColor(hex: HEX_TEXT)
    /// 标题与档位（ps1:97）
    static let accent = NSColor(hex: HEX_ACCENT)
    /// 维度名（ps1:101）
    static let name = NSColor(hex: "#BAC1D9")
    /// 分模型明细（ps1:272）
    static let details = NSColor(hex: "#6C7086")
    /// "缓存"小标与失败横幅的橙，取自身份色调色板
    static let orange = NSColor(hex: "#FAB387")
    static let green = NSColor(hex: HEX_GREEN)
    static let yellow = NSColor(hex: HEX_YELLOW)
    static let red = NSColor(hex: HEX_RED)
    static let dim = NSColor(hex: HEX_DIM)
}

extension NSColor {
    /// "#RRGGBB" → sRGB 颜色
    convenience init(hex: String) {
        var value: UInt64 = 0
        _ = Scanner(string: String(hex.dropFirst())).scanHexInt64(&value)
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                  green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255,
                  alpha: 1)
    }
}

/// 排版常量，数值取自 ps1 的 XAML
enum Layout {
    /// 窗口宽度（ps1:389）
    static let width: CGFloat = 330
    /// 面板圆角
    static let cornerRadius: CGFloat = 10
    /// 面板描边透明度（ps1:393 的 #3D = 24%）
    static let borderAlpha: CGFloat = 0.24
    /// 内容区内边距（ps1:394 的 Padding="14,10,14,12"）
    static let insetTop: CGFloat = 10
    static let insetLeft: CGFloat = 14
    static let insetBottom: CGFloat = 12
    static let insetRight: CGFloat = 14

    /// 系统字体（中文自动回落到苹方）
    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }
}

// MARK: - 富文本辅助

/// 生成一段富文本
func attributed(_ string: String, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) -> NSAttributedString {
    NSAttributedString(string: string, attributes: [.font: Layout.font(size, weight), .foregroundColor: color])
}

/// 生成一段等宽字体的富文本（用于要照着敲的命令）
func monospaced(_ string: String, size: CGFloat, color: NSColor) -> NSAttributedString {
    NSAttributedString(string: string, attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
        .foregroundColor: color,
    ])
}

/// 顺序拼接多段富文本
func join(_ parts: [NSAttributedString]) -> NSAttributedString {
    let result = NSMutableAttributedString()
    for part in parts {
        result.append(part)
    }
    return result
}

/// 富文本的单行宽度
func textWidth(_ text: NSAttributedString) -> CGFloat {
    text.size().width.rounded(.up)
}

/// 富文本在给定宽度内换行后的高度。多留 1pt，防止末行被裁掉
func textHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
    text.boundingRect(with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude),
                      options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up) + 1
}

/// 单行尾部省略（ps1:237 的 CharacterEllipsis）
func truncatingTail(_ text: NSAttributedString) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let result = NSMutableAttributedString(attributedString: text)
    result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
    return result
}

// MARK: - 基础视图

/// 只显示、不响应鼠标的视图：点击一律穿透给外层处理。
/// 同时暴露为辅助功能里的静态文本，读屏软件与冒烟脚本都能读到它显示的文字
class PassiveView: NSView {
    override var isOpaque: Bool { false }
    /// y 轴向下，排版按"从上往下"算
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
}

/// 内容区里的一块：带上间距，能按宽度报高度
protocol ContentBlocking: AnyObject {
    /// 与上一块的间距
    var marginTop: CGFloat { get }
    func measuredHeight(forWidth width: CGFloat) -> CGFloat
}

/// 画一段富文本的视图。truncatesLastLine 为 true 时按单行显示，放不下就尾部省略
final class TextLabel: PassiveView, ContentBlocking {
    let marginTop: CGFloat
    /// 单行时的自然尺寸
    private(set) var singleLineSize: NSSize
    private(set) var text: NSAttributedString
    private let truncatesLastLine: Bool

    init(_ text: NSAttributedString, marginTop: CGFloat = 0, truncatesLastLine: Bool = false) {
        self.text = text
        self.marginTop = marginTop
        self.truncatesLastLine = truncatesLastLine
        let size = text.size()
        singleLineSize = NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 nib 加载")
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        truncatesLastLine ? singleLineSize.height : textHeight(text, width: width)
    }

    override func accessibilityValue() -> Any? { text.string }

    override func draw(_ dirtyRect: NSRect) {
        if truncatesLastLine {
            truncatingTail(text).draw(with: bounds,
                                      options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        } else {
            text.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }
}

/// 状态栏 chip：身份色圆角块，上行简写、下行百分比（ps1:304-323）
final class ChipView: PassiveView {
    let info: ChipInfo
    /// 上下两行的富文本。draw 画的就是这两段；不设为私有，是为了让测试核对画出来的颜色
    let top: NSAttributedString
    let bottom: NSAttributedString?
    /// 左右内边距。ps1:377 是 6；这里取 4，是为了让"2 个订阅 + 2 个余额"的 chip 在 302 宽的标题行里
    /// 带上"缓存"小标也放得下（设计稿 2026-12-09 §2.2 实测：按 6 排会丢最后一枚余额 chip）
    private static let paddingX: CGFloat = 4
    private static let paddingY: CGFloat = 2
    private static let radius: CGFloat = 8        // ps1:307
    private static let topLineHeight: CGFloat = 13
    private static let bottomLineHeight: CGFloat = 14

    init(_ info: ChipInfo) {
        self.info = info
        top = attributed(info.short, size: 10, color: Palette.accent)
        bottom = info.valueText.map { attributed($0, size: 10.5, color: NSColor(hex: info.valueHex)) }
        let width = max(textWidth(top), bottom.map(textWidth) ?? 0) + Self.paddingX * 2
        let height = Self.paddingY * 2 + Self.topLineHeight + (bottom == nil ? 0 : Self.bottomLineHeight)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 nib 加载")
    }

    override func accessibilityValue() -> Any? {
        [info.short, info.valueText].compactMap { $0 }.joined(separator: " ")
    }

    /// 悬停文案同时给读屏软件
    override func accessibilityHelp() -> String? { info.tooltip }

    override func draw(_ dirtyRect: NSRect) {
        let accent = NSColor(hex: info.accentHex)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                xRadius: Self.radius, yRadius: Self.radius)
        // 底色 24%、描边 40%（ps1:308-309 的 #3D / #66）
        accent.withAlphaComponent(0.24).setFill()
        path.fill()
        accent.withAlphaComponent(0.40).setStroke()
        path.stroke()
        var y = Self.paddingY
        top.draw(at: NSPoint(x: bounds.midX - textWidth(top) / 2, y: y))
        if let bottom = bottom {
            y += Self.topLineHeight
            bottom.draw(at: NSPoint(x: bounds.midX - textWidth(bottom) / 2, y: y))
        }
    }
}

/// 一个维度的进度行：维度名 | 进度条 | 百分比（ps1:220-259）
final class BarRowView: PassiveView, ContentBlocking {
    let marginTop: CGFloat = 4      // ps1:222
    private let row: QuotaRow
    private static let nameWidth: CGFloat = 92     // ps1:224
    private static let pctWidth: CGFloat = 40      // ps1:228
    private static let barHeight: CGFloat = 6      // ps1:243
    private static let barRightGap: CGFloat = 6    // ps1:243 的 Margin="0,0,6,0"
    private static let rowHeight: CGFloat = 16

    init(_ row: QuotaRow) {
        self.row = row
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: Self.rowHeight))
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 nib 加载")
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        Self.rowHeight
    }

    /// 读出来是"维度名 百分比 剩余 · 重置 时间 · 明细"
    override func accessibilityValue() -> Any? {
        var value = "\(row.name) \(formatPct(row.pct)) \(row.extra) · 重置 \(formatReset(row.reset))"
        if !row.details.isEmpty {
            value += " · " + row.details
        }
        return value
    }

    override func draw(_ dirtyRect: NSRect) {
        let colorHex = pctColorHex(row.pct)
        let centerY = bounds.midY

        // 维度名：列宽固定，放不下时尾部省略
        let name = truncatingTail(attributed(row.name, size: 11, color: Palette.name))
        let nameHeight = name.size().height
        name.draw(with: NSRect(x: 0, y: centerY - nameHeight / 2, width: Self.nameWidth, height: nameHeight),
                  options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])

        // 进度轨道 15% 白（ps1:246 的 #26FFFFFF），进度部分按阈值着色
        let barWidth = max(0, bounds.width - Self.nameWidth - Self.pctWidth - Self.barRightGap)
        let track = NSRect(x: Self.nameWidth, y: centerY - Self.barHeight / 2, width: barWidth, height: Self.barHeight)
        NSColor.white.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: track, xRadius: Self.barHeight / 2, yRadius: Self.barHeight / 2).fill()
        let ratio = min(max(row.pct, 0), 100) / 100
        if ratio > 0 {
            // 再小也画出一个圆头的宽度，免得 1% 看起来像没有
            let fill = NSRect(x: track.minX, y: track.minY,
                              width: max(Self.barHeight, track.width * ratio), height: track.height)
            NSColor(hex: colorHex).setFill()
            NSBezierPath(roundedRect: fill, xRadius: Self.barHeight / 2, yRadius: Self.barHeight / 2).fill()
        }

        // 百分比：右对齐在末列
        let pct = attributed(formatPct(row.pct), size: 11, color: NSColor(hex: colorHex))
        let pctSize = pct.size()
        pct.draw(at: NSPoint(x: bounds.width - Self.pctWidth + (Self.pctWidth - pctSize.width),
                             y: centerY - pctSize.height / 2))
    }
}

/// 卡片外壳：强调色淡底、左侧粗描边（ps1:176-214）。订阅卡片与"API 余额"卡片共用（ps1:295-342）
final class CardView: PassiveView, ContentBlocking {
    let marginTop: CGFloat = 8      // ps1:187
    private let accent: NSColor
    private let rows: [(NSView & ContentBlocking)]
    private static let radius: CGFloat = 8         // ps1:183
    private static let leftBar: CGFloat = 3        // ps1:185 左侧粗色条
    private static let borderWidth: CGFloat = 1    // ps1:185 其余三边细描边
    private static let padding: CGFloat = 8        // ps1:188

    /// 指定构造器：给定强调色与拼好的各行
    init(accentHex: String, rows: [(NSView & ContentBlocking)]) {
        accent = NSColor(hex: accentHex)
        self.rows = rows
        super.init(frame: NSRect(x: 0, y: 0, width: Layout.width, height: 60))
        rows.forEach { addSubview($0) }
    }

    /// 订阅卡片：标题"● 名称 〔档位〕"，下面每个维度一组行（ps1:176-278）
    convenience init(_ profile: ProfileResult) {
        let hex = accentHex(profile.name)
        let accent = NSColor(hex: hex)
        var rows: [(NSView & ContentBlocking)] = []
        rows.append(TextLabel(join([
            attributed("● ", size: 10, color: accent),
            attributed(profile.name, size: 12, color: Palette.text, weight: .bold),
            attributed("  〔\(profile.level)〕", size: 11, color: accent),
        ])))
        if profile.ok {
            for row in profile.rows {
                rows.append(BarRowView(row))
                rows.append(TextLabel(attributed(row.extra + " · 重置 " + formatReset(row.reset),
                                                 size: 10.5, color: Palette.dim),
                                      marginTop: 1))
                if !row.details.isEmpty {
                    rows.append(TextLabel(attributed("· " + row.details, size: 10, color: Palette.details),
                                          marginTop: 1))
                }
            }
        } else {
            // 该订阅查询失败：红字显示原因，不影响其他卡片（ps1:203-214）
            rows.append(TextLabel(attributed("✗ " + profile.error, size: 11, color: Palette.red), marginTop: 2))
        }
        self.init(accentHex: hex, rows: rows)
        // 卡片自己只是容器：读屏时读它的名字和里面的各行
        setAccessibilityLabel(profile.name)
    }

    /// "API 余额"卡片（ps1:295-342）：标题"● API 余额"，每个条目一行，颜色由模型给的色调决定。
    /// 强调色固定用标题色，不按名称取身份色（ps1:301）。没有条目时返回 nil：旧 JSON 没有余额，不画空卡片
    static func balance(_ payload: UsagePayload) -> CardView? {
        let lines = balanceLines(payload.balances)
        guard !lines.isEmpty else { return nil }
        var rows: [(NSView & ContentBlocking)] = [TextLabel(join([
            attributed("● ", size: 10, color: Palette.accent),
            attributed("API 余额", size: 12, color: Palette.text, weight: .bold),
        ]))]
        for line in lines {
            rows.append(TextLabel(attributed(line.text, size: 11, color: color(for: line.tone)), marginTop: 3))
        }
        let card = CardView(accentHex: HEX_ACCENT, rows: rows)
        card.setAccessibilityLabel("API 余额")
        return card
    }

    /// 色调 → 颜色
    private static func color(for tone: TextTone) -> NSColor {
        switch tone {
        case .text: return Palette.text
        case .dim: return Palette.dim
        case .red: return Palette.red
        }
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 nib 加载")
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        let innerWidth = width - Self.leftBar - Self.borderWidth - Self.padding * 2
        var total = (Self.borderWidth + Self.padding) * 2
        for row in rows {
            total += row.marginTop + row.measuredHeight(forWidth: innerWidth)
        }
        return total.rounded(.up)
    }

    override func layout() {
        super.layout()
        let x = Self.leftBar + Self.padding
        let width = bounds.width - x - Self.borderWidth - Self.padding
        var y = Self.borderWidth + Self.padding
        for row in rows {
            y += row.marginTop
            let height = row.measuredHeight(forWidth: width)
            row.frame = NSRect(x: x, y: y, width: width, height: height)
            y += height
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: Self.radius, yRadius: Self.radius)
        // 底色 6%、描边 36%（ps1:179-180）
        accent.withAlphaComponent(0.06).setFill()
        shape.fill()
        accent.withAlphaComponent(0.36).setStroke()
        shape.lineWidth = Self.borderWidth
        shape.stroke()
        // 左侧粗色条：裁到卡片圆角内再画
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        accent.withAlphaComponent(0.36).setFill()
        NSRect(x: 0, y: 0, width: Self.leftBar, height: bounds.height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - 标题行

/// 关闭按钮 ×（ps1:405-407）。自己处理按下与松开，和标题行走同一套鼠标事件：
/// 面板不激活应用、点它之前也不是 key 窗口，不必依赖系统按钮在这种状态下的首击跟踪
final class CloseButton: NSView {
    /// 在按钮内按下并在按钮内松开时触发
    var onPress: (() -> Void)?
    private var isPressed = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 nib 加载")
    }

    override var isOpaque: Bool { false }
    override var isFlipped: Bool { true }
    /// 面板不激活应用，第一次点击也要能收到
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 读屏软件里是一个叫"关闭"的按钮，可以做按压动作
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "关闭" }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview = superview else { return nil }
        return bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        // 拖出按钮再松开不算点击；拖回来还算
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if inside != isPressed {
            isPressed = inside
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        if wasPressed {
            onPress?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let mark = attributed("×", size: 14, color: isPressed ? Palette.text : Palette.dim)
        let size = mark.size()
        mark.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// 标题行：左"GLM 用量"，中间是 chip 横排或状态文字，右 ×。
/// 按住拖动、松开未动算点击；判定规则在 glmu_model.swift 的 DragTracker（ps1:396-409、616-648）
final class TitleRowView: NSView, ContentBlocking, NSViewToolTipOwner {
    /// 松开且未移动时触发
    var onClick: (() -> Void)?
    /// 拖动结束时触发
    var onDragEnd: (() -> Void)?
    /// 点 × 时触发
    var onClose: (() -> Void)?
    let marginTop: CGFloat = 0

    /// 标题 14pt 加粗（ps1:397-398）
    private let title = TextLabel(attributed("GLM 用量", size: 14, color: Palette.accent, weight: .bold))
    /// "缓存"小标：当前显示的是此前成功的结果
    private let badge = TextLabel(attributed("缓存", size: 9, color: Palette.orange))
    private let closeButton = CloseButton()
    private var statusLabel: TextLabel?
    private var chips: [ChipView] = []
    private var overallTooltip = ""
    private var statusArea = NSRect.zero
    private var drag = DragTracker()

    static let height: CGFloat = 36
    /// chip 之间的间距。ps1:406 是 5；取 3 的原因同 ChipView.paddingX
    private static let chipSpacing: CGFloat = 3
    /// 标题（及"缓存"小标）到第一枚 chip 的间距；原为 10，收紧的原因同上
    private static let statusGap: CGFloat = 6
    /// 最后一枚 chip 与 × 之间至少留的空隙；原为 6，收紧的原因同上
    private static let closeGap: CGFloat = 2

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: Self.height))
        addSubview(title)
        addSubview(badge)
        addSubview(closeButton)
        closeButton.onPress = { [weak self] in self?.closeClicked() }
        badge.isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 nib 加载")
    }

    override var isOpaque: Bool { false }
    override var isFlipped: Bool { true }
    /// 标题行自己只是容器，读屏时直接读里面的标签、chip 和按钮
    override func isAccessibilityElement() -> Bool { false }
    /// 面板不激活应用，第一次点击也要能收到
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 标题文字和 chip 不拦截鼠标：除 × 以外都由标题行自己处理
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview = superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if closeButton.frame.contains(local) {
            return closeButton
        }
        return self
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        Self.height
    }

    /// 按展示状态更新标题行：有数据画 chip，否则画状态文字；缓存态显示"缓存"小标
    func render(_ state: DisplayState) {
        statusLabel?.removeFromSuperview()
        statusLabel = nil
        chips.forEach { $0.removeFromSuperview() }
        if let infos = state.chips {
            chips = infos.map { ChipView($0) }
            chips.forEach { addSubview($0) }
        } else {
            chips = []
            if let text = state.statusText {
                // 状态文字可能很长（带失败原因），到 × 之前截断；全文在悬停提示里
                let label = TextLabel(attributed(text, size: 10.5, color: NSColor(hex: state.statusHex)),
                                      truncatesLastLine: true)
                statusLabel = label
                addSubview(label)
            }
        }
        badge.isHidden = !state.isStale
        overallTooltip = state.titleTooltip
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let centerY = bounds.midY
        var x = place(title, at: 0, centerY: centerY)
        if !badge.isHidden {
            x = place(badge, at: x + 6, centerY: centerY)
        }
        let closeX = bounds.width - closeButton.frame.width
        closeButton.frame.origin = NSPoint(x: closeX, y: centerY - closeButton.frame.height / 2)

        let statusX = x + Self.statusGap
        // 状态文字和 chip 都不许压到 × 上
        let limit = closeX - Self.closeGap
        var cursor = statusX
        if let statusLabel = statusLabel {
            let available = max(0, limit - statusX)
            statusLabel.frame = NSRect(x: statusX, y: centerY - statusLabel.singleLineSize.height / 2,
                                       width: min(statusLabel.singleLineSize.width, available),
                                       height: statusLabel.singleLineSize.height)
            cursor = statusX + statusLabel.frame.width
        }
        // 放不下的 chip 不画：订阅或余额的 chip 多到挤不下时，宁可少显示，也不挤到 × 上。
        // 逐枚判断——某一枚放不下就跳过它，后面更窄的仍可能画得下；没画出来的 chip 信息仍在整体悬停提示里
        for chip in chips {
            if cursor + chip.frame.width <= limit {
                chip.frame.origin = NSPoint(x: cursor, y: centerY - chip.frame.height / 2)
                chip.isHidden = false
                cursor += chip.frame.width + Self.chipSpacing
            } else {
                chip.isHidden = true
            }
        }
        statusArea = NSRect(x: statusX, y: 0, width: max(0, cursor - statusX), height: bounds.height)
        refreshToolTips()
    }

    /// 把单行标签放在指定横坐标并垂直居中，返回右边界
    private func place(_ label: TextLabel, at x: CGFloat, centerY: CGFloat) -> CGFloat {
        label.frame = NSRect(x: x, y: centerY - label.singleLineSize.height / 2,
                             width: label.singleLineSize.width, height: label.singleLineSize.height)
        return x + label.singleLineSize.width
    }

    // MARK: 悬停提示（ps1:332、350-366）

    /// 悬停区域：整体一片（chip 或状态文字所占范围），其后每个 chip 一片，命中时以更具体的 chip 为准
    private func refreshToolTips() {
        removeAllToolTips()
        if !overallTooltip.isEmpty && statusArea.width > 0 {
            _ = addToolTip(statusArea, owner: self, userData: nil)
        }
        for chip in chips where !chip.isHidden {
            _ = addToolTip(chip.frame, owner: self, userData: nil)
        }
    }

    /// 问某个位置该显示哪段提示。只看画出来的 chip：放不下而隐藏的 chip 还留在 (0,0) 起的旧位置上，
    /// 宽的那枚会盖到状态区，不排除的话它会在 chip 之间的空隙上抢答
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        for chip in chips.reversed() where !chip.isHidden && chip.frame.contains(point) {
            return chip.info.tooltip
        }
        return overallTooltip
    }

    // MARK: 鼠标：拖动与点击

    override func mouseDown(with event: NSEvent) {
        drag.begin(mouse: screenLocation(of: event), windowOrigin: window?.frame.origin ?? .zero)
    }

    override func mouseDragged(with event: NSEvent) {
        // 用事件自带的位置而不是"当前鼠标位置"：事件是排队处理的，读当前位置会让窗口跑在事件流前面
        if let origin = drag.dragged(to: screenLocation(of: event)) {
            window?.setFrameOrigin(origin)
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch drag.end() {
        case .click:
            // 松开时才算点击，这时才让面板成为 key 窗口（Esc 要送到这里得先成为 key）。
            // 无边框窗口不会因为点击自动成为 key；面板是不激活应用的，成为 key 不会把别的程序挤到后台。
            // 按下时不动它：拖动只是挪窗口，不该把用户正在别处打的字抢过来
            window?.makeKey()
            onClick?()
        case .drag:
            onDragEnd?()
        case .none:
            break
        }
    }

    /// 鼠标事件在屏幕上的位置（AppKit 坐标，原点在主屏左下）
    private func screenLocation(of event: NSEvent) -> CGPoint {
        guard let window = window else { return .zero }
        return window.convertPoint(toScreen: event.locationInWindow)
    }

    private func closeClicked() {
        onClose?()
    }
}

// MARK: - 面板外壳

/// 毛玻璃底：铺满面板但不拦截鼠标，点击一律穿透给上面的内容块或外层
final class BackgroundEffect: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 面板内容：毛玻璃底 + 圆角描边，从上到下手工排布各块；点内容区触发 onContentClick
final class ContentView: NSView {
    var onContentClick: (() -> Void)?
    private let effect = BackgroundEffect()
    /// 第 0 块是标题行，始终可见；其余是数据块，折叠时整体隐藏（ps1:372-383）
    private var blocks: [(NSView & ContentBlocking)] = []
    /// 展开时内容区的最小高度（ps1:410 的 MinHeight="70"）：还没有数据时面板不会缩成一条
    static let minBodyHeight: CGFloat = 70
    private(set) var isCollapsed = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Layout.width, height: 60))
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = Layout.cornerRadius
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(Layout.borderAlpha).cgColor
        effect.material = .hudWindow
        effect.state = .active
        // 模糊窗口后面的内容，形成毛玻璃悬浮底
        effect.blendingMode = .behindWindow
        effect.frame = bounds
        effect.autoresizingMask = [.width, .height]
        addSubview(effect)
    }

    required init?(coder: NSCoder) {
        fatalError("不支持从 nib 加载")
    }

    override var isOpaque: Bool { false }
    override var isFlipped: Bool { true }
    /// 面板不激活应用，第一次点击也要能收到
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 放标题行：第 0 块，只放一次
    func setTitleBlock(_ block: NSView & ContentBlocking) {
        blocks = [block]
        addSubview(block)
        needsLayout = true
    }

    /// 用一组新的数据块换掉旧的（查询成功后整体重建，ps1:280-284）
    func setDataBlocks(_ newBlocks: [(NSView & ContentBlocking)]) {
        let old = Array(blocks.dropFirst())
        blocks = Array(blocks.prefix(1)) + newBlocks
        old.forEach { $0.removeFromSuperview() }
        newBlocks.forEach {
            addSubview($0)
            $0.isHidden = isCollapsed
        }
        needsLayout = true
    }

    /// 折叠/展开：只切数据块的可见性，数据照常更新，展开即最新
    func setCollapsed(_ collapsed: Bool) {
        isCollapsed = collapsed
        blocks.dropFirst().forEach { $0.isHidden = collapsed }
        needsLayout = true
    }

    /// 按宽度算出各块（标题行 + 未隐藏的数据块）从上往下的位置。
    /// 算总高度和真正摆位置都走这一份，两边的口径不会走样：
    /// 卡片上方一律留 marginTop（ps1:187 的 Margin="0,8,0,0"），首块与标题行之间也不例外
    private func laidOutBlocks(width: CGFloat) -> [(block: NSView & ContentBlocking, frame: NSRect)] {
        let innerWidth = width - Layout.insetLeft - Layout.insetRight
        var y = Layout.insetTop
        var output: [(block: NSView & ContentBlocking, frame: NSRect)] = []
        for (index, block) in blocks.enumerated() where index == 0 || !block.isHidden {
            if index > 0 { y += block.marginTop }
            let height = block.measuredHeight(forWidth: innerWidth)
            output.append((block, NSRect(x: Layout.insetLeft, y: y, width: innerWidth, height: height)))
            y += height
        }
        return output
    }

    /// 按当前各块实算的总高度；展开时数据区至少 minBodyHeight（ps1:410 的 MinHeight="70"）
    var contentHeight: CGFloat {
        let placed = laidOutBlocks(width: bounds.width)
        // 数据区从标题行底边起算，块自己的上间距算在数据区里
        let bodyTop = placed.first?.frame.maxY ?? Layout.insetTop
        let bodyBottom = placed.last?.frame.maxY ?? bodyTop
        let body = isCollapsed ? 0 : max(bodyBottom - bodyTop, Self.minBodyHeight)
        return (bodyTop + body + Layout.insetBottom).rounded(.up)
    }

    override func layout() {
        super.layout()
        effect.frame = bounds
        for (block, frame) in laidOutBlocks(width: bounds.width) {
            block.frame = frame
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        onContentClick?()
    }
}

/// 悬浮面板：无边框、不激活应用、置顶、所有桌面可见、能盖在全屏应用之上（设计稿 §4）
final class WidgetPanel: NSPanel {
    /// 按 Esc 时触发
    var onEscape: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Layout.width, height: 60),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "glmu-widget"
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // 拖动由标题行自绘处理，不走系统拖动
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        // 不在露面时自动成为 key 窗口。面板默认一露面就抢走键盘焦点：后台启动（比如登录项）时，
        // 用户正在别的程序里打的字会落到这里来。只在用户点标题行或内容区时才主动成为 key（Esc 需要它），
        // 拖动不成为 key
        becomesKeyOnlyIfNeeded = true
        // 固定深色外观，不随系统亮暗切换
        appearance = NSAppearance(named: .darkAqua)
    }

    /// 允许成为 key 窗口，Esc 才能送到这里
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Esc 关闭（ps1:656-658）
    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

// MARK: - 查询

/// 一次查询的结局
struct QueryOutcome {
    /// stdout 原文（写缓存用）
    var rawStdout: String
    var result: Result<UsagePayload, QueryFailure>
    /// 耗时（秒）
    var elapsed: TimeInterval
}

/// 在后台队列里起子进程做查询，结局回主线程。同一时刻最多一个查询在途
final class QueryRunner {
    typealias Completion = (QueryOutcome) -> Void

    /// 有查询在途（只在主线程读写）
    private(set) var isRunning = false
    private let queue = DispatchQueue(label: "com.glmu.widget.query", qos: .utility)

    /// 发起查询；completion 在主线程回调
    func start(command: QueryCommand, timeout: TimeInterval, completion: @escaping Completion) {
        isRunning = true
        queue.async { [weak self] in
            let outcome = Self.run(command, timeout: timeout)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRunning = false
                completion(outcome)
            }
        }
    }

    /// 跑子进程并等它结束，全程受 timeout 约束
    private static func run(_ command: QueryCommand, timeout: TimeInterval) -> QueryOutcome {
        let started = Date()
        func finish(rawStdout: String, result: Result<UsagePayload, QueryFailure>) -> QueryOutcome {
            QueryOutcome(rawStdout: rawStdout, result: result, elapsed: Date().timeIntervalSince(started))
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        // 不给子进程标准输入：免得它等输入；输出与错误分别走管道
        process.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            // 解释器或 shell 本身起不来（设计稿 §7.1 "解释器或脚本无法启动"）
            return finish(rawStdout: "",
                          result: .failure(.launchFailed("\(command.executable) 无法启动: \(error.localizedDescription)")))
        }

        // 两路输出同时读，到截止时间为止
        let output = drainPipes(stdoutPipe.fileHandleForReading, stderrPipe.fileHandleForReading, timeout: timeout)
        // 输出读完之后再把进程退出的时间等到同一个截止时间：输出已完整但进程还没退出的那一瞬间不能误判成超时
        let deadline = started.addingTimeInterval(timeout)
        let exited = waitUntil(timeout: max(0, deadline.timeIntervalSinceNow)) { !process.isRunning }
        guard exited else {
            // 超时强杀（ps1:151-154）。默认命令不经 shell，杀的就是 python 本身；
            // 覆盖命令若是复合命令，shell 的后代不保证一起退出，但读取有截止时间，结果不会被它们拖住
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            return finish(rawStdout: "", result: .failure(.timeout))
        }
        // 逐字节按 UTF-8 解码，遇到坏字节用替换符而不是整段丢弃
        let stdout = String(decoding: output.stdout, as: UTF8.self)
        let stderr = String(decoding: output.stderr, as: UTF8.self)
        return finish(rawStdout: stdout, result: classifyOutput(stdout: stdout, stderr: stderr))
    }
}

// MARK: - 编排

/// 把内容区提示变成一组标签块：要照着敲的命令用等宽字体
private func noticeBlocks(_ notice: Notice) -> [TextLabel] {
    switch notice {
    case .failure(let text):
        return [TextLabel(attributed(text, size: 11, color: Palette.red), marginTop: 6)]
    case .scriptMissing(let lines):
        return lines.enumerated().map { index, line in
            let text = line.isCommand
                ? monospaced(line.text, size: 10.5, color: Palette.accent)
                : attributed(line.text, size: 10.5, color: index == 0 ? Palette.red : Palette.dim)
            return TextLabel(text, marginTop: index == 0 ? 6 : 3)
        }
    }
}

/// 小组件的编排：持有面板与展示状态，接事件、发查询、落状态
final class WidgetController {
    /// 查询超时（ps1:15）
    static let queryTimeout: TimeInterval = 25

    // MARK: 路径

    private static var cachesDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
    }

    /// 磁盘缓存 ~/Library/Caches/glmu-widget/last.json
    static var cacheURL: URL { cachesDirectory.appendingPathComponent("glmu-widget/last.json") }
    /// 单实例锁
    static var lockURL: URL { cachesDirectory.appendingPathComponent("glmu-widget/instance.lock") }
    /// 运行日志 ~/Library/Logs/glmu-widget.log
    static var logURL: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return library.appendingPathComponent("Logs/glmu-widget.log")
    }

    /// .app 所在目录：从它向上找查询脚本。不是以 .app 形态运行时，就是可执行文件所在目录
    static var appDirectory: URL {
        let bundle = Bundle.main.bundleURL
        return bundle.pathExtension == "app" ? bundle.deletingLastPathComponent() : bundle
    }

    // MARK: 依赖与状态

    private let panel = WidgetPanel()
    private let content = ContentView()
    private let titleRow = TitleRowView()
    private let runner = QueryRunner()
    private let log: WidgetLog
    private let store: KeyValueStore
    private let cacheURL: URL
    private let setup: QuerySetup
    private let version: String
    /// 记忆的状态：位置、折叠、刷新间隔、命令覆盖
    private var state: WidgetState
    private var display: DisplayState = .starting
    private var autoTimer: Timer?
    private var screenObserver: NSObjectProtocol?

    init(store: KeyValueStore, cacheURL: URL, logURL: URL, bundleDir: URL, version: String) {
        self.store = store
        self.cacheURL = cacheURL
        self.version = version
        state = loadState(from: store)
        setup = resolveQuerySetup(override: state.queryCommand, bundleDir: bundleDir)
        log = WidgetLog(url: logURL)

        panel.contentView = content
        content.setTitleBlock(titleRow)
        content.onContentClick = { [weak self] in self?.toggleCollapsed() }
        titleRow.onClick = { [weak self] in self?.titleClicked() }
        titleRow.onClose = { [weak self] in self?.close() }
        panel.onEscape = { [weak self] in self?.close() }
        // 拖动结束就存位置：异常退出走不到关闭流程（设计稿 §5.4）
        titleRow.onDragEnd = { [weak self] in self?.saveStateNow() }
    }

    deinit {
        if let screenObserver = screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    // MARK: 启动

    /// 显示面板并开始工作
    func show() {
        let cached = loadCache(at: cacheURL)
        display = initialDisplayState(cached: cached, setup: setup)
        content.setCollapsed(state.collapsed)
        render(display)
        placeWindow()
        panel.orderFrontRegardless()

        log.rotateIfNeeded()
        log.append(startupLogMessage(version: version, setup: setup, cacheHit: cached != nil,
                                     hasProxy: hasProxyVariables(ProcessInfo.processInfo.environment),
                                     autoRefreshSec: state.autoRefreshSec, collapsed: state.collapsed))
        watchScreenChanges()
        startAutoRefresh()
        // 启动即查（ps1:663）
        startQuery(manual: false, initial: true)
    }

    /// 退出前（含系统注销、关机）再存一次状态
    func prepareToQuit() {
        saveStateNow()
    }

    /// 程序被再次启动或重新激活时把窗口提到前面（单实例的"弹到前台"，ps1:55-92）
    func bringToFront() {
        panel.orderFrontRegardless()
    }

    // MARK: 查询

    /// 查询入口。找不到查询脚本时不发查询（窗口里已有提示）；上一轮在途则跳过本轮（ps1:611）。
    /// 手动刷新显示"查询中…"，自动刷新不改显示（ps1:606-607、643）；initial 是启动时的首个查询
    private func startQuery(manual: Bool, initial: Bool = false) {
        guard case .resolved(let command, _, _) = setup, !runner.isRunning else { return }
        render(initial ? beginInitialQuery(display) : beginQuery(display, manual: manual))
        runner.start(command: command, timeout: Self.queryTimeout) { [weak self] outcome in
            self?.finishQuery(outcome)
        }
    }

    /// 查询结束：记日志、按条件写缓存、更新显示
    private func finishQuery(_ outcome: QueryOutcome) {
        log.append(queryLogMessage(outcome.result, elapsed: outcome.elapsed))
        if case .success(let payload) = outcome.result, shouldOverwriteCache(payload) {
            do {
                try saveCache(raw: outcome.rawStdout, at: cacheURL)
            } catch {
                log.append("写缓存失败: \(error.localizedDescription)")
            }
        }
        render(applyQueryResult(display, result: outcome.result))
    }

    /// 自动刷新：每 autoRefreshSec 秒静默补一查，0 为关闭（ps1:606-613）
    private func startAutoRefresh() {
        guard state.autoRefreshSec > 0 else { return }
        let interval = TimeInterval(state.autoRefreshSec)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.startQuery(manual: false)
        }
        RunLoop.main.add(timer, forMode: .default)
        autoTimer = timer
    }

    // MARK: 显示

    /// 把展示状态画出来：标题行 + 数据块（橙字原因、提示、卡片），窗口高度跟着重算
    private func render(_ next: DisplayState) {
        display = next
        titleRow.render(next)
        content.setDataBlocks(dataBlocks(for: next))
        fitWindow()
    }

    private func dataBlocks(for state: DisplayState) -> [(NSView & ContentBlocking)] {
        var blocks: [(NSView & ContentBlocking)] = []
        // 找不到脚本时不画橙字横幅：原因由下面的红字提示第一行说，免得同一句话连着出现两遍
        if let banner = bannerText(state: state, setup: setup) {
            blocks.append(TextLabel(attributed(banner, size: 11, color: Palette.orange), marginTop: 6))
        }
        if let notice = contentNotice(state: state, setup: setup) {
            blocks += noticeBlocks(notice)
        }
        if let payload = state.payload {
            blocks += payload.results.map { CardView($0) }
            // 订阅卡片之后追加余额卡片；没有余额条目时不画（ps1:344-349）
            if let balanceCard = CardView.balance(payload) {
                blocks.append(balanceCard)
            }
        }
        return blocks
    }

    /// 按内容实算高度，左上角钉住（ps1:372-383）
    private func fitWindow() {
        panel.setFrame(frameKeepingTopLeft(panel.frame, newHeight: content.contentHeight), display: false)
    }

    /// 摆放窗口：记忆的位置还看得见就用它，否则回主屏右上角（ps1:435-441、533-559）
    private func placeWindow() {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        let size = panel.frame.size
        var origin = defaultOrigin(visibleFrame: primary.visibleFrame, size: size)
        var recalled = false
        if let x = state.winX, let y = state.winY {
            let remembered = frameForAnchor(WindowAnchor(x: x, y: y), size: size)
            if hasUsableOverlap(remembered, visibleFrames: screens.map(\.visibleFrame)) {
                origin = remembered.origin
            } else {
                recalled = true
            }
        }
        panel.setFrameOrigin(origin)
        // 记忆的位置已不可见：把召回后的新位置存回去，免得每次启动都要召回一遍
        if recalled {
            saveStateNow()
        }
    }

    // MARK: 交互与状态

    /// 点标题行：折叠态先展开；两种状态下都手动刷新（ps1:641-644）
    private func titleClicked() {
        if state.collapsed {
            toggleCollapsed()
        }
        startQuery(manual: true)
    }

    /// 点内容区：折叠与展开互切，高度按内容实算、左上角钉住（ps1:650-653）
    private func toggleCollapsed() {
        state.collapsed.toggle()
        content.setCollapsed(state.collapsed)
        fitWindow()
        saveStateNow()
    }

    /// 存状态：位置以左上角为锚点，连同折叠、刷新间隔、命令覆盖一起写回（ps1:382-383、655）
    private func saveStateNow() {
        let anchor = anchorOf(panel.frame)
        state.winX = anchor.x
        state.winY = anchor.y
        saveState(state, to: store)
    }

    /// 关闭：存状态后退出（× 与 Esc 共用）
    private func close() {
        saveStateNow()
        panel.close()
        NSApp.terminate(nil)
    }

    // MARK: 屏幕变化

    private func watchScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.recallIfNeeded()
        }
    }

    /// 窗口跟不到任何一块屏幕上（显示器拔了、分辨率变了）就召回主屏右上角（ps1:533-559）
    private func recallIfNeeded() {
        let screens = NSScreen.screens
        guard let primary = screens.first,
              !hasUsableOverlap(panel.frame, visibleFrames: screens.map(\.visibleFrame)) else { return }
        panel.setFrameOrigin(defaultOrigin(visibleFrame: primary.visibleFrame, size: panel.frame.size))
        saveStateNow()
    }
}

// MARK: - 入口

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 单实例锁的文件描述：拿到后持有到进程结束，不主动关
    private static var instanceLock: Int32 = -1

    static func main() {
        // 单实例：已有实例在跑就把它弹到前面，自己退出（ps1:55-92）
        if let lock = acquireSingleInstanceLock(at: WidgetController.lockURL) {
            instanceLock = lock
        } else {
            activateExistingInstance()
            exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // NSApplication.delegate 是弱引用，用 withExtendedLifetime 保证委托在运行期存活
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    private var controller: WidgetController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        controller = WidgetController(store: UserDefaults.standard, cacheURL: WidgetController.cacheURL,
                                      logURL: WidgetController.logURL, bundleDir: WidgetController.appDirectory,
                                      version: version)
        controller?.show()
    }

    /// 在 Finder 里再次双击已在运行的 .app：把窗口提到前面
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller?.bringToFront()
        return false
    }

    /// 被重新激活时（第二个实例启动时会请求激活它）：把窗口提到前面
    func applicationDidBecomeActive(_ notification: Notification) {
        controller?.bringToFront()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.prepareToQuit()
    }

    /// 把已在运行的那个实例弹到前面（对应 ps1 的 ShowWindow + SetForegroundWindow）
    private static func activateExistingInstance() {
        let identifier = Bundle.main.bundleIdentifier ?? "com.glmu.widget"
        let mine = ProcessInfo.processInfo.processIdentifier
        for application in NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        where application.processIdentifier != mine {
            _ = application.unhide()
            _ = application.activate(options: [.activateAllWindows])
        }
    }
}

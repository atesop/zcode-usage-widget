// glmu_widget.swift 的进程内集成测试
// 做法:   把界面源码与这份测试编进同一个可执行文件，在进程内给面板投递真实的鼠标事件（NSEvent），
//         走的是 AppKit 自己的事件路由（命中测试 → 视图的鼠标处理），不经过窗口服务器，
//         所以不需要有人在屏幕前，屏幕锁定时也能跑
// 覆盖:   命中测试（点击不穿透）、拖动与点击的区分、点标题行刷新、点内容区折叠、
//         折叠态点标题行展开并刷新、点 × 关闭、Esc 对应命令的派发，以及每一步之后的状态记忆
// 不覆盖: 别的程序在最前面时系统是否把点击派发给这个面板；真实 Esc 按键（面板拿得到 key 状态时才顺带测）；
//         悬停提示；观感。这几项靠真启动冒烟
// 副作用: 会短暂显示一个面板（不激活应用、不抢焦点）。查询命令换成打印样例，不联网；
//         偏好只存在内存里，缓存、日志落在临时目录，不在用户的偏好、缓存、日志目录里留任何文件
// 运行:   bash macos/tests/run_integration.sh
import AppKit

@main
enum WidgetIntegrationTest {
    private static var passed = 0
    private static var failed = 0

    /// 内存版键值存储：代替 UserDefaults，集成测试不往用户的偏好目录写东西
    private final class MemoryStore: KeyValueStore {
        private var values: [String: Any] = [:]
        func object(forKey key: String) -> Any? { values[key] }
        func set(_ value: Any?, forKey key: String) { values[key] = value }
    }

    /// 只拦截最后的退出请求：关闭流程（存状态、关面板）照常走，测完还能继续下一条
    private final class ExitInterceptingDelegate: NSObject, NSApplicationDelegate {
        var requests = 0
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            requests += 1
            return .terminateCancel
        }
    }

    /// 全局常量：NSApplication.delegate 是弱引用，得有人拿着它
    private static let delegate = ExitInterceptingDelegate()

    private static func ok(_ name: String) {
        passed += 1
        print("  PASS  \(name)")
    }

    private static func bad(_ name: String) {
        failed += 1
        print("  FAIL  \(name)")
    }

    /// 只记录、不计入通过与失败：给人看的测量值，不是断言
    private static func info(_ name: String) {
        print("  INFO  \(name)")
    }

    /// 精确相等
    private static func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
        if got == want {
            ok(name)
        } else {
            bad("\(name)（期望 \(want)，实际 \(got)）")
        }
    }

    /// 数值比较，容差半像素（窗口位置可能是小数）
    private static func check(_ name: String, _ got: CGFloat, _ want: CGFloat) {
        if abs(got - want) < 0.51 {
            ok(name)
        } else {
            bad("\(name)（期望 \(want)，实际 \(got)）")
        }
    }

    /// 从偏好域里取数；取不到给 -1，断言自然不成立
    private static func stored(_ store: KeyValueStore, _ key: String) -> CGFloat {
        CGFloat((store.object(forKey: key) as? NSNumber)?.doubleValue ?? -1)
    }

    /// 富文本在指定位置的前景色，写成 "#RRGGBB"；取不到颜色时返回占位文字，断言自然不成立
    private static func colorHex(_ text: NSAttributedString, at index: Int = 0) -> String {
        guard index < text.length,
              let color = text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor,
              let srgb = color.usingColorSpace(.sRGB) else { return "（取不到颜色）" }
        return String(format: "#%02X%02X%02X", Int((srgb.redComponent * 255).rounded()),
                      Int((srgb.greenComponent * 255).rounded()), Int((srgb.blueComponent * 255).rounded()))
    }

    /// 富文本在指定位置的字号；取不到字体时返回 -1
    private static func fontSize(_ text: NSAttributedString, at index: Int = 0) -> CGFloat {
        guard index < text.length, let font = text.attribute(.font, at: index, effectiveRange: nil) as? NSFont else {
            return -1
        }
        return font.pointSize
    }

    /// 反复让出 run loop，直到条件成立或超时（查询结果是在主队列上回来的）
    @discardableResult
    private static func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }

    /// 样例：三个订阅，第二个失败；每个订阅一行，数据到达后窗口约 274 高
    private static let sample = """
    {
      "queried_at": "2026-11-28 02:00:00",
      "pattern": "glm-flash",
      "results": [
        {"name": "01-wanghao-glm-flash-bigmodel", "ok": true, "level": "max",
         "rows": [{"name": "5 小时窗口", "pct": 11, "extra": "剩 89%", "reset": "2026-11-28 06:15", "details": ""}],
         "error": ""},
        {"name": "02-zhengtong-glm-flash", "ok": false, "level": "", "rows": [], "error": "HTTP 401：token 无效"},
        {"name": "03-api-glm-flash", "ok": true, "level": "lite",
         "rows": [{"name": "5 小时窗口", "pct": 70.9, "extra": "剩 2000", "reset": "未知", "details": "glm-4.6=197"}],
         "error": ""}
      ]
    }
    """

    private static func finish() -> Never {
        print("进程内集成测试：通过 \(passed)，失败 \(failed)")
        exit(failed == 0 ? 0 : 1)
    }

    static func main() {
        // 关闭 stdout 缓冲：进程意外崩溃时，已失败的条目也不会丢
        setvbuf(stdout, nil, _IONBF, 0)
        guard CommandLine.arguments.count > 1 else {
            print("用法: test_widget <临时工作目录>")
            exit(2)
        }
        let work = URL(fileURLWithPath: CommandLine.arguments[1])
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate

        // 偏好只存在内存里，每次从空开始
        let store = MemoryStore()
        let sampleURL = work.appendingPathComponent("sample.json")
        let logURL = work.appendingPathComponent("widget.log")
        do {
            try sample.write(to: sampleURL, atomically: true, encoding: .utf8)
        } catch {
            bad("写样例失败: \(error)")
            finish()
        }
        // 查询命令换成"把样例打印出来"，不联网
        store.set("/bin/cat \(sampleURL.path)", forKey: StateKey.queryCommand)

        let controller = WidgetController(store: store, cacheURL: work.appendingPathComponent("last.json"),
                                          logURL: logURL, bundleDir: work, version: "test")
        controller.show()
        func queryLines() -> Int {
            ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").components(separatedBy: "\n")
                .filter { $0.contains("查询成功") }.count
        }
        // 出数据前窗口是 128 高（最小内容区），出数据后约 274
        func hasData() -> Bool {
            NSApp.windows.contains { ($0 as? WidgetPanel)?.frame.height ?? 0 > 200 }
        }
        guard wait(10, hasData), let panel = NSApp.windows.compactMap({ $0 as? WidgetPanel }).first,
              let content = panel.contentView as? ContentView,
              let titleRow = content.subviews.compactMap({ $0 as? TitleRowView }).first,
              let closeButton = titleRow.subviews.compactMap({ $0 as? CloseButton }).first else {
            bad("启动后没有出现带数据的面板")
            finish()
        }
        ok("启动后出数据：窗口 \(Int(panel.frame.width))×\(Int(panel.frame.height))，日志查询行 \(queryLines()) 条")

        // ---- 事件辅助 ----
        // 视图坐标（原点左上）→ 屏幕坐标（原点左下）
        func screen(_ view: NSView, _ point: NSPoint) -> NSPoint {
            panel.convertPoint(toScreen: view.convert(point, to: nil))
        }
        // 视图里的某个点，命中的是哪个视图。hitTest 的入参在"被测视图的父视图"的坐标系里，
        // 而要调的是"父视图的 hitTest"，入参得是父视图的父视图坐标系：先换算到窗口坐标再换算上去；
        // 父视图已是窗口根视图时，它的坐标系就是窗口坐标
        func hit(_ view: NSView, _ point: NSPoint) -> NSView? {
            guard let parent = view.superview else { return nil }
            let inWindow = view.convert(point, to: nil)
            return parent.hitTest(parent.superview?.convert(inWindow, from: nil) ?? inWindow)
        }
        func send(_ type: NSEvent.EventType, atScreen point: NSPoint, to window: NSWindow = panel) {
            guard let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point),
                                                 modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            window.sendEvent(event)
        }
        func click(atScreen point: NSPoint) {
            send(.leftMouseDown, atScreen: point)
            send(.leftMouseUp, atScreen: point)
        }
        /// 在指定面板里点某个视图上的某个点（后两个场景各有一个新面板）
        func click(in window: NSWindow, _ view: NSView, _ point: NSPoint) {
            let onScreen = window.convertPoint(toScreen: view.convert(point, to: nil))
            send(.leftMouseDown, atScreen: onScreen, to: window)
            send(.leftMouseUp, atScreen: onScreen, to: window)
        }
        func titleTexts() -> [String] {
            titleRow.subviews.compactMap { $0 as? TextLabel }.filter { !$0.isHidden }.map { $0.text.string }
        }
        /// 数据块（标题行和毛玻璃底以外）是否全部隐藏
        func dataBlocksHidden() -> Bool {
            content.subviews.filter { !($0 is BackgroundEffect) && !($0 is TitleRowView) }.allSatisfy(\.isHidden)
        }
        /// 余额卡片：标题以"● API 余额"开头的那张卡片；没画时为 nil
        func balanceCard(in view: NSView) -> CardView? {
            view.subviews.compactMap { $0 as? CardView }.first {
                ($0.subviews.first as? TextLabel)?.text.string.hasPrefix("● API 余额") == true
            }
        }
        func titleClick() {
            click(atScreen: screen(titleRow, NSPoint(x: 40, y: 18)))
        }

        // ---- 键盘焦点：启动与拖动都不抢；点击才成为 key 窗口（Esc 需要它） ----
        // 面板默认一露面就自动成为 key 窗口：后台启动（比如登录项）时会把用户正在别处打的字抢过来。
        // 这个测试进程里不复现"一露面自动成为 key"，所以除了行为，还守住那个设置本身；
        // 启动时的真实表现由冒烟 S2 验证
        check("启动后面板不是 key 窗口（后台启动不抢键盘焦点）", panel.isKeyWindow ? "是" : "否", "否")
        check("面板设为不自动成为 key 窗口", panel.becomesKeyOnlyIfNeeded ? "是" : "否", "是")

        // ---- 排版：各块按实排的位置都要完整落在自己的容器里（底部不裁切），换行的文字不被自己的框裁掉 ----
        // 这组断言量的是"排布结果"而不是"计算结果"：算高度和摆位置各写一份间距时，
        // 算出来的窗口会偏矮，最后一张卡片的下边框被窗口裁掉
        func titleRowOf(_ content: NSView) -> TitleRowView? {
            content.subviews.compactMap { $0 as? TitleRowView }.first
        }
        /// 数据区里装不下自己文字的标签（末行会被裁掉）。标题行的状态文字是单行省略，不在此列
        func clippedLabels(in view: NSView) -> [String] {
            if view is TitleRowView { return [] }
            var problems: [String] = []
            if let label = view as? TextLabel {
                let needed = label.text.boundingRect(with: NSSize(width: label.frame.width, height: .greatestFiniteMagnitude),
                                                     options: [.usesLineFragmentOrigin, .usesFontLeading]).height
                if needed > label.frame.height + 0.01 {
                    problems.append("「\(label.text.string.prefix(20))…」需要 \(needed)，实有 \(label.frame.height)")
                }
            }
            for subview in view.subviews where !subview.isHidden { problems += clippedLabels(in: subview) }
            return problems
        }
        /// 摆出来的间距、卡片高度、文字不被裁掉三项检查。blockLabel 说明数据块数为什么是这个数
        func checkLayout(_ content: ContentView, blockCount: Int, tag: String = "",
                         blockLabel: String = "数据块数与订阅数一致") {
            content.layoutSubtreeIfNeeded()
            let blocks = content.subviews.filter { !($0 is BackgroundEffect) && !($0 is TitleRowView) }
            check("\(tag)\(blockLabel)", CGFloat(blocks.count), CGFloat(blockCount))
            if let last = blocks.last, let lastFrame = last.superview.map({ last.convert(last.bounds, to: $0) }) {
                check("\(tag)最后一块的底边 + 下内边距 = 内容高度", lastFrame.maxY + Layout.insetBottom, content.bounds.height)
            } else {
                bad("\(tag)取不到最后一块数据块")
            }
            // 块与块之间、首块与标题行之间，摆出来的间距都应等于各自声明的 marginTop；
            // 卡片里的行同理：末行的底边 + 下内边距 + 下描边 = 卡片高度
            var problems: [String] = []
            var previous: NSView? = titleRowOf(content)
            for block in blocks {
                guard let declaring = block as? ContentBlocking, let earlier = previous else { continue }
                let gap = block.convert(block.bounds, to: content).minY - earlier.convert(earlier.bounds, to: content).maxY
                if abs(gap - declaring.marginTop) > 0.01 { problems.append("\(type(of: block)) 间距 \(gap) ≠ \(declaring.marginTop)") }
                if let lastRow = block.subviews.last, let card = block as? CardView,
                   let rowFrame = lastRow.superview.map({ lastRow.convert(lastRow.bounds, to: $0) }),
                   abs(rowFrame.maxY + 9 - card.bounds.height) > 0.01 {
                    problems.append("卡片高度 \(card.bounds.height) ≠ 末行底边 + 9（\(rowFrame.maxY + 9)）")
                }
                previous = block
            }
            check("\(tag)各块的实排间距与卡片内边距符合声明", problems.joined(separator: "；"), "")
            check("\(tag)换行的文字不被自己的框裁掉", clippedLabels(in: content).joined(separator: "；"), "")
        }
        checkLayout(content, blockCount: 3)
        // 样例没有 balances：不出余额 chip、不画余额卡片。旧 JSON 与升级前写下的缓存都走这条路径
        check("没有 balances 时不画余额卡片", balanceCard(in: content) == nil ? "没画" : "画了", "没画")

        // ---- 命中：标题文字、卡片、内容区空白处都不会穿透出面板 ----
        check("标题文字处命中的是标题行自己", hit(titleRow, NSPoint(x: 40, y: 18)) is TitleRowView ? "是" : "否", "是")
        check("内容区（卡片上）命中的是内容视图自己", hit(content, NSPoint(x: 60, y: 70)) is ContentView ? "是" : "否", "是")
        check("内容区空白处也不会穿透出内容视图", hit(content, NSPoint(x: 5, y: 5)) is ContentView ? "是" : "否", "是")
        check("× 处命中的是关闭按钮自己", hit(closeButton, NSPoint(x: closeButton.bounds.midX, y: closeButton.bounds.midY)) === closeButton ? "是" : "否", "是")

        // ---- 拖动：窗口跟手，结束时存位置，不算点击 ----
        let titlePoint = screen(titleRow, NSPoint(x: 40, y: 18))
        let frame0 = panel.frame
        send(.leftMouseDown, atScreen: titlePoint)
        for step in 1...10 {
            let t = CGFloat(step) / 10
            send(.leftMouseDragged, atScreen: NSPoint(x: titlePoint.x + 200 * t, y: titlePoint.y - 100 * t))
        }
        send(.leftMouseUp, atScreen: NSPoint(x: titlePoint.x + 200, y: titlePoint.y - 100))
        check("拖动后窗口右移 200", panel.frame.minX, frame0.minX + 200)
        check("拖动后窗口下移 100", panel.frame.minY, frame0.minY - 100)
        check("拖动不改高度", panel.frame.height, frame0.height)
        check("拖动结束已存位置 x", stored(store, StateKey.winX), panel.frame.minX)
        check("拖动结束已存上边缘", stored(store, StateKey.winY), panel.frame.maxY)
        check("拖动不算点击：没有发起查询", CGFloat(queryLines()), 1)
        check("拖动标题行不会让面板成为 key 窗口（拖动不抢键盘焦点）", panel.isKeyWindow ? "是" : "否", "否")

        // ---- 点标题行：立即显示查询中，发起手动刷新，窗口不动 ----
        let frameBeforeClick = panel.frame
        titleClick()
        // 面板此刻是不是 key 窗口。能不能下结论要看这个环境拿不拿得到 key 状态，留到 Esc 那一段再判
        let keyAfterClick = panel.isKeyWindow
        check("点下后立即显示查询中", titleTexts().contains("查询中…") ? "是" : "否", "是")
        wait(10) { queryLines() >= 2 }
        check("点标题行发起新查询", CGFloat(queryLines()), 2)
        check("查询完成后恢复 chip", CGFloat(titleRow.subviews.filter { $0 is ChipView && !$0.isHidden }.count), 3)
        check("点击不挪窗口", panel.frame, frameBeforeClick)

        // ---- 悬停提示的文字：问哪个位置、答哪段文字 ----
        // 提示窗口要等真鼠标移上来才出现，留给真启动冒烟（S3）；这里直接问标题行"这个位置该显示什么"
        titleRow.layoutSubtreeIfNeeded()
        func tooltip(at point: NSPoint) -> String {
            titleRow.view(titleRow, stringForToolTip: 0, point: point, userData: nil)
        }
        /// 同上，问的是指定的标题行（后面几个场景各有新面板）
        func tooltip(on title: TitleRowView, at point: NSPoint) -> String {
            title.view(title, stringForToolTip: 0, point: point, userData: nil)
        }
        /// 标题行里可见的文字标签
        func titleLabels(of title: TitleRowView) -> [String] {
            title.subviews.compactMap { $0 as? TextLabel }.filter { !$0.isHidden }.map { $0.text.string }
        }
        /// 标题行的全部 chip，含放不下而隐藏的；顺带确保已经排过版
        func chips(of title: TitleRowView) -> [ChipView] {
            title.layoutSubtreeIfNeeded()
            return title.subviews.compactMap { $0 as? ChipView }
        }
        func shownShorts(of title: TitleRowView) -> [String] {
            chips(of: title).filter { !$0.isHidden }.map(\.info.short)
        }
        /// 可见的 chip 有没有互相重叠、有没有压到 × 上；返回问题描述，空数组表示都没问题
        func chipLayoutProblems(of title: TitleRowView) -> [String] {
            let shown = chips(of: title).filter { !$0.isHidden }
            let close = title.subviews.compactMap { $0 as? CloseButton }.first?.frame ?? .zero
            var problems: [String] = []
            for (earlier, later) in zip(shown, shown.dropFirst()) where earlier.frame.maxX > later.frame.minX {
                problems.append("\(earlier.info.short) 与 \(later.info.short) 重叠")
            }
            if let last = shown.last, last.frame.maxX > close.minX {
                problems.append("\(last.info.short) 压到 × 上")
            }
            return problems
        }
        /// 最后一枚可见 chip 的右边到 × 左边的距离；没有可见 chip 时为 -1
        func roomBeforeClose(of title: TitleRowView) -> CGFloat {
            let close = title.subviews.compactMap { $0 as? CloseButton }.first?.frame ?? .zero
            return chips(of: title).filter { !$0.isHidden }.last.map { close.minX - $0.frame.maxX } ?? -1
        }
        /// 整体提示：问的是状态区里紧挨最后一枚可见 chip 右侧的空隙，那才是登记了整体提示的区域
        /// （标题文字上不登记提示；放不下而隐藏的 chip 留着 (0,0) 起的旧 frame，后一个场景专门验它不抢答）
        func overallTooltip(of title: TitleRowView) -> String {
            let last = chips(of: title).filter { !$0.isHidden }.last
            return tooltip(on: title, at: NSPoint(x: (last?.frame.maxX ?? 0) + 1, y: last?.frame.midY ?? title.bounds.midY))
        }
        /// 第一枚可见 chip 的左边缘，到它左边那个文字标签右边缘的距离。小标可见时那是"缓存"小标，否则是标题；
        /// 应等于 TitleRowView.statusGap。现有的检查只管 chip 之间、chip 与 × ，不管 chip 压没压到小标上
        func gapBeforeFirstChip(of title: TitleRowView) -> CGFloat {
            let first = chips(of: title).first { !$0.isHidden }
            let left = title.subviews.compactMap { $0 as? TextLabel }.filter { !$0.isHidden }.last
            return (first?.frame.minX ?? 0) - (left?.frame.maxX ?? 0)
        }
        let visibleChips = titleRow.subviews.compactMap { $0 as? ChipView }.filter { !$0.isHidden }
        if let first = visibleChips.first, let last = visibleChips.last {
            check("悬停在一枚 chip 上得到该订阅的提示", tooltip(at: NSPoint(x: first.frame.midX, y: first.frame.midY)), first.info.tooltip)
            check("悬停在另一枚 chip 上得到它自己的提示", tooltip(at: NSPoint(x: last.frame.midX, y: last.frame.midY)), last.info.tooltip)
        } else {
            bad("找不到可见的 chip，悬停提示未测")
        }
        let overall = tooltip(at: NSPoint(x: 40, y: 18))
        check("悬停在标题文字上得到整体提示（更新时间与成功数）",
              overall.hasPrefix("更新于 ") && overall.contains(" · 2/3") ? "是" : "否", "是")

        // ---- 点内容区：折叠 ----
        let frameBeforeCollapse = panel.frame
        click(atScreen: screen(content, NSPoint(x: 60, y: 70)))
        check("点内容区后折叠为 58 高", panel.frame.height, 58)
        check("折叠时左上角不动", panel.frame, frameKeepingTopLeft(frameBeforeCollapse, newHeight: 58))
        check("折叠后数据块全部隐藏", dataBlocksHidden() ? "是" : "否", "是")
        check("折叠后标题行仍可见", titleRow.isHidden ? "否" : "是", "是")
        check("折叠状态已存", (store.object(forKey: StateKey.collapsed) as? NSNumber)?.boolValue == true ? "是" : "否", "是")

        // ---- 折叠态点标题行：展开并刷新 ----
        titleClick()
        check("折叠态点标题行：展开", panel.frame.height, frameBeforeCollapse.height)
        check("展开时左上角不动", panel.frame, frameBeforeCollapse)
        wait(10) { queryLines() >= 3 }
        check("折叠态点标题行同时发起新查询", CGFloat(queryLines()), 3)
        check("展开后数据块恢复可见", dataBlocksHidden() ? "否" : "是", "是")
        check("展开状态已存", (store.object(forKey: StateKey.collapsed) as? NSNumber)?.boolValue == false ? "是" : "否", "是")

        // ---- × ----
        let savedX = panel.frame.minX
        // 窗口拖动过，按钮的屏幕位置按现在的窗口重算
        click(atScreen: screen(closeButton, NSPoint(x: closeButton.bounds.midX, y: closeButton.bounds.midY)))
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        check("点 × 后面板关闭", panel.isVisible ? "否" : "是", "是")
        check("点 × 请求了退出", CGFloat(delegate.requests), 1)
        check("点 × 时已存位置", stored(store, StateKey.winX), savedX)
        if panel.isVisible {
            // 鼠标事件没触发时，用读屏软件的"按压"动作再验一次接线
            _ = closeButton.accessibilityPerformPress()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            check("读屏按压动作后面板关闭", panel.isVisible ? "否" : "是", "是")
        }

        // ---- Esc ----
        // 面板是 key 窗口时，Esc 按键经 AppKit 的按键绑定变成 cancelOperation: 命令，沿响应链送到面板。
        // 应用不活跃或屏幕锁定时面板拿不到 key 状态，按键事件不会被解释：
        // 拿得到 key 就发真实按键；拿不到就直接派发那条命令，只验证后半段
        panel.orderFrontRegardless()
        panel.makeKey()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        if panel.isKeyWindow {
            // 这个环境拿得到 key 状态，前面记下的"点击后是不是 key"才有意义
            check("点标题行后面板成为 key 窗口（Esc 因此可用）", keyAfterClick ? "是" : "否", "是")
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                          context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                          isARepeat: false, keyCode: 53)!
            panel.sendEvent(escape)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            check("按 Esc 后面板关闭", panel.isVisible ? "否" : "是", "是")
        } else {
            print("  SKIP  真实 Esc 按键（面板拿不到 key 状态）")
            panel.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            check("Esc 对应的命令派发到面板后关闭", panel.isVisible ? "否" : "是", "是")
        }
        check("Esc 请求了退出", CGFloat(delegate.requests), 2)

        // ---- 查询在途时点标题行：不重复发起查询，也不改显示（设计稿 §5.3） ----
        // 下面两个场景各另起一个小组件（同一个进程里可以有多个，单实例锁在入口 main() 里，不在这条路径上）。
        // 偏好域、缓存、日志沿用：上一轮的缓存还在，新面板一出面就有数据
        let cacheURL = work.appendingPathComponent("last.json")
        var extraControllers: [WidgetController] = []
        func startExtra(_ command: String) -> WidgetController {
            store.set(command, forKey: StateKey.queryCommand)
            let started = WidgetController(store: store, cacheURL: cacheURL, logURL: logURL, bundleDir: work, version: "test")
            extraControllers.append(started)
            started.show()
            return started
        }
        /// 最新的那个可见面板及其内容视图、标题行
        func newestPanel() -> (WidgetPanel, ContentView, TitleRowView)? {
            guard let panel = NSApp.windows.compactMap({ $0 as? WidgetPanel }).last(where: { $0.isVisible }),
                  let content = panel.contentView as? ContentView, let title = titleRowOf(content) else { return nil }
            return (panel, content, title)
        }

        // 查询命令先睡 3 秒：面板带着缓存数据出面时，首个查询还在途
        let completedBefore = queryLines()
        _ = startExtra("sleep 3; /bin/cat \(sampleURL.path)")
        guard wait(10, { newestPanel() != nil }), let (slowPanel, _, slowTitle) = newestPanel() else {
            bad("查询在途场景：面板没有出现")
            finish()
        }
        func slowTitleTexts() -> [String] {
            slowTitle.subviews.compactMap { $0 as? TextLabel }.filter { !$0.isHidden }.map { $0.text.string }
        }
        let textsBefore = slowTitleTexts()
        check("对照条件：点下去的时候首个查询还没回来（确实在途）", CGFloat(queryLines()), CGFloat(completedBefore))
        click(in: slowPanel, slowTitle, NSPoint(x: 40, y: 18))
        check("查询在途时点标题行不改显示",
              slowTitleTexts() == textsBefore && !textsBefore.contains("查询中…") ? "是" : "否", "是")
        wait(10) { queryLines() > completedBefore }
        // 果真多发起了一轮，它要再过 3 秒才回来；多等一会儿，让这种情形暴露出来
        RunLoop.main.run(until: Date().addingTimeInterval(3.5))
        check("查询在途时点标题行不重复发起查询", CGFloat(queryLines()), CGFloat(completedBefore + 1))
        slowPanel.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // ---- 长文本：订阅名、分模型明细、维度名都远超常规长度时的排版 ----
        let longURL = work.appendingPathComponent("long.json")
        let long = """
        {"queried_at": "2026-11-28 02:00:00", "pattern": "glm-flash", "results": [
          {"name": "01-a-very-long-profile-name-that-keeps-going-and-going-until-it-wraps-around-glm-coding-plan",
           "ok": true, "level": "max", "rows": [
             {"name": "5 小时窗口", "pct": 91.4, "extra": "剩 8.6%", "reset": "2026-12-01 08:30",
              "details": "glm-4.6=1200; glm-4.5-air=300; glm-4.5=12; search-prime=125; web-reader=72; zread=0; a-very-long-model-name-nobody-remembers=99999"},
             {"name": "一个名字特别特别长的维度名称在固定列里放不下会变成省略号", "pct": 0.4, "extra": "剩 9999", "reset": "未知", "details": ""}],
           "error": ""},
          {"name": "无序号的订阅", "ok": true, "level": "lite", "rows": [
             {"name": "5 小时窗口", "pct": 60, "extra": "剩 40%", "reset": "2026-12-01 08:30", "details": ""}],
           "error": ""}]}
        """
        do {
            try long.write(to: longURL, atomically: true, encoding: .utf8)
        } catch {
            bad("写长文本样例失败: \(error)")
            finish()
        }
        _ = startExtra("/bin/cat \(longURL.path)")
        // 面板先带着上一轮的样例数据出面；等长文本的数据画上去。以内容为判据，不依赖具体高度
        func longDataShown() -> Bool {
            newestPanel()?.1.subviews.compactMap { $0 as? CardView }.contains {
                ($0.subviews.first as? TextLabel)?.text.string.contains("very-long-profile-name") == true
            } ?? false
        }
        guard wait(10, longDataShown), let (longPanel, longContent, _) = newestPanel() else {
            bad("长文本场景：新数据没有到达")
            finish()
        }
        checkLayout(longContent, blockCount: 2, tag: "长文本：")
        let header = longContent.subviews.compactMap { $0 as? CardView }.first?.subviews.first as? TextLabel
        check("长订阅名确实换成了多行（确认测到了换行）", (header?.frame.height ?? 0) > 30 ? "是" : "否", "是")
        longPanel.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // ---- 余额：2 个订阅，加成功、失败、占位各一个余额条目 ----
        // 规则对齐 ps1:295-342（卡片）与 433-461（chip）：余额 chip 排在订阅 chip 之后；占位条目只在卡片里占一行，不出 chip。
        // 占位条目的原因取历史原文；历史上的占位条目名叫 aicodewith，这里为了三种条目并存另起了名字
        let balancesURL = work.appendingPathComponent("balances.json")
        let balances = """
        {"queried_at": "2026-12-09 02:00:00", "pattern": "glm-flash", "results": [
          {"name": "01-wanghao-glm-flash-bigmodel", "ok": true, "level": "max",
           "rows": [{"name": "5 小时窗口", "pct": 11, "extra": "剩 89%", "reset": "2026-12-09 06:15", "details": ""}],
           "error": ""},
          {"name": "02-zhengtong-glm-flash", "ok": true, "level": "pro",
           "rows": [{"name": "5 小时窗口", "pct": 70.9, "extra": "剩 2000", "reset": "未知", "details": ""}],
           "error": ""}],
         "balances": [
          {"name": "deepseek", "ok": true, "kind": "balance", "currency": "CNY",
           "total": "168.92", "granted": "0.00", "topped_up": "168.92", "error": ""},
          {"name": "aicodewith", "ok": false, "kind": "balance", "currency": null,
           "total": null, "granted": null, "topped_up": null, "error": "余额查询失败：HTTP 429"},
          {"name": "legacy", "ok": false, "kind": "placeholder", "currency": null,
           "total": null, "granted": null, "topped_up": null, "error": "余额需网页查询（sk- token 无余额接口）"}]}
        """
        do {
            try balances.write(to: balancesURL, atomically: true, encoding: .utf8)
        } catch {
            bad("写余额样例失败: \(error)")
            finish()
        }
        _ = startExtra("/bin/cat \(balancesURL.path)")
        func balanceShown() -> Bool {
            newestPanel().map { balanceCard(in: $0.1) != nil } ?? false
        }
        check("余额场景：带余额的数据到达，画出余额卡片", wait(10, balanceShown) ? "是" : "否", "是")
        guard let (balPanel, balContent, balTitle) = newestPanel() else {
            bad("余额场景：面板没有出现")
            finish()
        }
        checkLayout(balContent, blockCount: 3, tag: "余额：", blockLabel: "数据块数 = 2 张订阅卡片 + 余额卡片")

        // 卡片：认"最后一张卡片"，标题对得上才说明余额卡片排在订阅卡片之后
        let balanceTexts = balContent.subviews.compactMap { $0 as? CardView }.last?.subviews
            .compactMap { ($0 as? TextLabel)?.text } ?? []
        func cardLine(_ index: Int) -> NSAttributedString? { index < balanceTexts.count ? balanceTexts[index] : nil }
        func cardString(_ index: Int) -> String { cardLine(index)?.string ?? "（没有第 \(index) 行）" }
        func cardColor(_ index: Int, at offset: Int = 0) -> String {
            cardLine(index).map { colorHex($0, at: offset) } ?? "（没有第 \(index) 行）"
        }
        func cardFontSize(_ index: Int, at offset: Int = 0) -> CGFloat {
            cardLine(index).map { fontSize($0, at: offset) } ?? -1
        }
        let balanceCard = balContent.subviews.compactMap { $0 as? CardView }.last
        check("余额：最后一张卡片的标题（排在订阅卡片之后）", cardString(0), "● API 余额")
        check("余额：标题的圆点用标题色", cardColor(0), "#89B4FA")
        check("余额：标题文字用正文色", cardColor(0, at: 2), "#CDD6F4")
        check("余额：标题文字 12 号", cardFontSize(0, at: 2), 12)
        check("余额：成功条目一行，名称后两个空格，金额按原文",
              cardString(1), "deepseek  ¥168.92（充值 168.92 · 赠送 0.00）")
        check("余额：成功条目是正文色", cardColor(1), "#CDD6F4")
        check("余额：失败条目一行，红字显示原因", cardString(2), "aicodewith  余额查询失败：HTTP 429")
        check("余额：失败条目是红字", cardColor(2), "#F38BA8")
        check("余额：占位条目一行，暗色显示原因", cardString(3), "legacy  余额需网页查询（sk- token 无余额接口）")
        check("余额：占位条目是暗色", cardColor(3), "#9399B2")
        check("余额：条目行 11 号", cardFontSize(1), 11)
        check("余额：卡片共四行（标题加三个条目）", CGFloat(balanceTexts.count), 4)
        check("余额：卡片的读屏标签", balanceCard?.accessibilityLabel() ?? "（卡片不在）", "API 余额")

        // 标题行：订阅 chip 在前、余额 chip 在后；占位条目不出 chip
        balTitle.layoutSubtreeIfNeeded()
        let balanceChips = balTitle.subviews.compactMap { $0 as? ChipView }
        check("余额：标题行一共四枚 chip（占位条目不占）", CGFloat(balanceChips.count), 4)
        let shownBalanceChips = balanceChips.filter { !$0.isHidden }
        check("余额：可见 chip 四枚，订阅在前、余额在后", shownBalanceChips.map(\.info.short), ["01-w", "02-z", "de", "ai"])
        if shownBalanceChips.count == 4 {
            let (deepseek, aicodewith) = (shownBalanceChips[2], shownBalanceChips[3])
            check("余额：成功条目的 chip 下行是两位小数的金额", deepseek.info.valueText ?? "（无）", "¥168.92")
            // 颜色取自 chip 实际画的富文本，不比模型字段（字段由纯逻辑断言管）
            check("余额：成功条目的 chip 下行画成正文色", deepseek.bottom.map { colorHex($0) } ?? "（没有下行）", "#CDD6F4")
            check("余额：失败条目的 chip 下行是红叉", aicodewith.info.valueText ?? "（无）", "✗")
            check("余额：失败条目的 chip 下行画成红色", aicodewith.bottom.map { colorHex($0) } ?? "（没有下行）", "#F38BA8")
            check("余额：chip 上行画成标题色（ps1:445）", colorHex(deepseek.top), "#89B4FA")
            check("余额：悬停在成功条目的 chip 上得到该账户的提示",
                  tooltip(on: balTitle, at: NSPoint(x: deepseek.frame.midX, y: deepseek.frame.midY)), deepseek.info.tooltip)
            check("余额：成功条目的提示文案", deepseek.info.tooltip, "deepseek 余额 ¥168.92（充值 168.92 · 赠送 0.00）")
            check("余额：失败条目的提示带原因", aicodewith.info.tooltip, "aicodewith 余额查询失败: 余额查询失败：HTTP 429")
        } else {
            bad("余额：可见 chip 不是四枚，余额 chip 的内容与悬停提示未测")
        }
        let balanceOverall = overallTooltip(of: balTitle)
        check("余额：整体提示的首行是订阅成功数（不含余额）",
              balanceOverall.hasPrefix("更新于 ") && balanceOverall.contains(" · 2/2") ? "是" : "否", "是")
        check("余额：整体提示在订阅各行之后列出余额 chip 的提示",
              balanceOverall.components(separatedBy: "\n").filter { $0.contains(" 余额") },
              ["deepseek 余额 ¥168.92（充值 168.92 · 赠送 0.00）", "aicodewith 余额查询失败: 余额查询失败：HTTP 429"])
        check("余额：整体提示不含占位条目", balanceOverall.contains("legacy") ? "含" : "不含", "不含")

        // 折叠：内容区连同余额卡片隐藏，余额 chip 留在标题行上
        let expandedHeight = balPanel.frame.height
        click(in: balPanel, balContent, NSPoint(x: 60, y: 70))
        check("余额：点内容区后折叠为 58 高", balPanel.frame.height, 58)
        check("余额：折叠后余额 chip 仍在（收起态看得到余额）",
              balTitle.subviews.compactMap { $0 as? ChipView }.filter { !$0.isHidden }.map(\.info.short),
              ["01-w", "02-z", "de", "ai"])
        check("余额：折叠后余额卡片随数据块隐藏", balanceCard?.isHidden ?? false ? "是" : "否", "是")
        // 展开回去，后面的场景用展开态
        let queriesBeforeExpand = queryLines()
        click(in: balPanel, balTitle, NSPoint(x: 40, y: 18))
        check("余额：折叠态点标题行展开", balPanel.frame.height, expandedHeight)
        wait(10) { queryLines() > queriesBeforeExpand }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        balPanel.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // ---- 标题行容量：2 个订阅（百分比 100%）加 2 个余额，带不带"缓存"小标都要 4 枚全可见 ----
        // 标题行实宽 302（窗口 330 减左右内边距各 14）。百分比 100% 时订阅 chip 最宽，带小标又少 24pt：
        // 这是本机常见组合（2 个订阅、2 个余额账户，金额不足四位整数）里最紧的情形。
        // 带小标的状态出现在启动时和任何一次查询失败时，所以单独立一个面板：查询命令先睡 3 秒，趁查询在途时量
        func writeSample(_ json: String, to url: URL, _ what: String) {
            do {
                try json.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                bad("写\(what)样例失败: \(error)")
                finish()
            }
        }
        let capacityURL = work.appendingPathComponent("capacity.json")
        writeSample("""
        {"queried_at": "2026-12-09 02:00:00", "pattern": "glm-flash", "results": [
          {"name": "01-wanghao-glm-flash-bigmodel", "ok": true, "level": "max",
           "rows": [{"name": "5 小时窗口", "pct": 100, "extra": "剩 0%", "reset": "2026-12-09 06:15", "details": ""}],
           "error": ""},
          {"name": "02-zhengtong-glm-flash", "ok": true, "level": "pro",
           "rows": [{"name": "5 小时窗口", "pct": 100, "extra": "剩 0", "reset": "未知", "details": ""}],
           "error": ""}],
         "balances": [
          {"name": "deepseek", "ok": true, "kind": "balance", "currency": "CNY",
           "total": "168.92", "granted": "0.00", "topped_up": "168.92", "error": ""},
          {"name": "aicodewith", "ok": true, "kind": "balance", "currency": "CNY",
           "total": "12.5", "granted": "12.50", "topped_up": "0.00", "error": ""}]}
        """, to: capacityURL, "容量")
        /// 最新面板显示的是不是容量样例：认首枚 chip 的下行（上一份样例是 11%）
        func capacityShown() -> Bool {
            newestPanel().map { chips(of: $0.2).first?.info.valueText == "100%" } ?? false
        }
        _ = startExtra("/bin/cat \(capacityURL.path)")
        check("容量场景：数据到达", wait(10, capacityShown) ? "是" : "否", "是")
        guard let (capPanel, _, capTitle) = newestPanel() else {
            bad("容量场景：面板没有出现")
            finish()
        }
        check("容量：对照条件——查询成功后不带缓存小标", titleLabels(of: capTitle).contains("缓存") ? "带" : "不带", "不带")
        check("容量：不带小标时 4 枚全可见", shownShorts(of: capTitle), ["01-w", "02-z", "de", "ai"])
        check("容量：不带小标时 chip 不重叠、不压到 ×", chipLayoutProblems(of: capTitle).joined(separator: "；"), "")
        check("容量：不带小标时第一枚 chip 从标题右侧 6pt 开始", gapBeforeFirstChip(of: capTitle), 6)
        info("容量：不带小标时最后一枚 chip 离 × 还有 \(Int(roomBeforeClose(of: capTitle)))pt")
        capPanel.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        let queriesBeforeStale = queryLines()
        _ = startExtra("sleep 3; /bin/cat \(capacityURL.path)")
        check("容量（带小标）：面板带着缓存数据出面", wait(10, capacityShown) ? "是" : "否", "是")
        guard let (stalePanel, _, staleTitle) = newestPanel() else {
            bad("容量（带小标）：面板没有出现")
            finish()
        }
        check("容量（带小标）：对照条件——查询在途，此刻带着缓存小标", titleLabels(of: staleTitle).contains("缓存") ? "带" : "不带", "带")
        check("容量（带小标）：4 枚全可见", shownShorts(of: staleTitle), ["01-w", "02-z", "de", "ai"])
        check("容量（带小标）：chip 不重叠、不压到 ×", chipLayoutProblems(of: staleTitle).joined(separator: "；"), "")
        check("容量（带小标）：第一枚 chip 从小标右侧 6pt 开始，不压到小标上", gapBeforeFirstChip(of: staleTitle), 6)
        info("容量（带小标）：最后一枚 chip 离 × 还有 \(Int(roomBeforeClose(of: staleTitle)))pt")
        check("容量（带小标）：整体提示里两条余额都在", overallTooltip(of: staleTitle)
              .components(separatedBy: "\n").filter { $0.contains(" 余额") }.count, 2)
        wait(10) { queryLines() > queriesBeforeStale }
        stalePanel.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // ---- 放不下：4 个订阅加 2 个余额，只画放得下的，画出来的不重叠、不压到 × ----
        // 紧凑间距下这一组是 5/6：第 5 枚放得下（余 16pt），第 6 枚放不下（差 27pt），两边都不擦边。
        // 规则是逐枚判断：某一枚放不下就跳过它，后面更窄的仍可能画得下
        let overflowURL = work.appendingPathComponent("overflow.json")
        writeSample("""
        {"queried_at": "2026-12-09 02:00:00", "pattern": "glm-flash", "results": [
          {"name": "01-wanghao-glm-flash-bigmodel", "ok": true, "level": "max",
           "rows": [{"name": "5 小时窗口", "pct": 11, "extra": "剩 89%", "reset": "2026-12-09 06:15", "details": ""}], "error": ""},
          {"name": "02-zhengtong-glm-flash", "ok": true, "level": "pro",
           "rows": [{"name": "5 小时窗口", "pct": 70.9, "extra": "剩 2000", "reset": "未知", "details": ""}], "error": ""},
          {"name": "03-api-glm-flash", "ok": true, "level": "lite",
           "rows": [{"name": "5 小时窗口", "pct": 5, "extra": "剩 95%", "reset": "未知", "details": ""}], "error": ""},
          {"name": "04-fourth-plan", "ok": true, "level": "max",
           "rows": [{"name": "5 小时窗口", "pct": 100, "extra": "剩 0%", "reset": "未知", "details": ""}], "error": ""}],
         "balances": [
          {"name": "deepseek", "ok": true, "kind": "balance", "currency": "CNY",
           "total": "168.92", "granted": "0.00", "topped_up": "168.92", "error": ""},
          {"name": "aicodewith", "ok": true, "kind": "balance", "currency": "CNY",
           "total": "12.5", "granted": "12.50", "topped_up": "0.00", "error": ""}]}
        """, to: overflowURL, "放不下")
        /// 最新面板显示的是不是"放不下"样例：认 chip 总数（4 个订阅加 2 个余额）
        func overflowShown() -> Bool {
            newestPanel().map { chips(of: $0.2).count == 6 && !titleLabels(of: $0.2).contains("缓存") } ?? false
        }
        _ = startExtra("/bin/cat \(overflowURL.path)")
        check("放不下场景：数据到达", wait(10, overflowShown) ? "是" : "否", "是")
        guard let (overPanel, overContent, overTitle) = newestPanel() else {
            bad("放不下场景：面板没有出现")
            finish()
        }
        let overChips = chips(of: overTitle)
        check("放不下：对照条件——一共 6 枚 chip，确实放不下", overChips.count == 6 && shownShorts(of: overTitle).count < 6 ? "是" : "否", "是")
        check("放不下：前 5 枚可见，第 6 枚不画", shownShorts(of: overTitle), ["01-w", "02-z", "03-a", "04-f", "de"])
        check("放不下：画出来的 chip 不重叠、不压到 ×", chipLayoutProblems(of: overTitle).joined(separator: "；"), "")
        info("放不下：画出来的最后一枚离 × 还有 \(Int(roomBeforeClose(of: overTitle)))pt")
        let overflowTip = overallTooltip(of: overTitle).components(separatedBy: "\n")
        check("放不下：整体提示仍列出全部条目（首行加 6 条）", CGFloat(overflowTip.count), 7)
        check("放不下：没画出来的余额 chip 的提示也在", overflowTip.last ?? "（没有）", "aicodewith 余额 ¥12.5（充值 0.00 · 赠送 12.50）")
        check("放不下：余额卡片照常列出两个条目",
              overContent.subviews.compactMap { $0 as? CardView }.last?.subviews.compactMap { ($0 as? TextLabel)?.text.string } ?? [],
              ["● API 余额", "deepseek  ¥168.92（充值 168.92 · 赠送 0.00）", "aicodewith  ¥12.5（充值 0.00 · 赠送 12.50）"])
        overPanel.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // ---- 跳过宽的、画出窄的：逐枚判断的另一半 ----
        // 3 个订阅加 3 个余额：第 5 枚（金额很长）放不下，被跳过；第 6 枚（红叉，很窄）照常画出来。
        // 被跳过的那枚留在 (0,0) 起的旧位置上，宽度一直盖到前两枚 chip 之间的空隙：
        // 悬停在那个空隙上，应答的必须是整体提示，不能是这枚没画出来的 chip
        let skipURL = work.appendingPathComponent("skip.json")
        writeSample("""
        {"queried_at": "2026-12-09 02:00:00", "pattern": "glm-flash", "results": [
          {"name": "01-wanghao-glm-flash-bigmodel", "ok": true, "level": "max",
           "rows": [{"name": "5 小时窗口", "pct": 11, "extra": "剩 89%", "reset": "2026-12-09 06:15", "details": ""}], "error": ""},
          {"name": "02-zhengtong-glm-flash", "ok": true, "level": "pro",
           "rows": [{"name": "5 小时窗口", "pct": 70.9, "extra": "剩 2000", "reset": "未知", "details": ""}], "error": ""},
          {"name": "03-api-glm-flash", "ok": true, "level": "lite",
           "rows": [{"name": "5 小时窗口", "pct": 5, "extra": "剩 95%", "reset": "未知", "details": ""}], "error": ""}],
         "balances": [
          {"name": "deepseek", "ok": true, "kind": "balance", "currency": "CNY",
           "total": "168.92", "granted": "0.00", "topped_up": "168.92", "error": ""},
          {"name": "aicodewith", "ok": true, "kind": "balance", "currency": "CNY",
           "total": "123456789012345", "granted": "0.00", "topped_up": "123456789012345", "error": ""},
          {"name": "kimi", "ok": false, "kind": "balance", "currency": null,
           "total": null, "granted": null, "topped_up": null, "error": "余额查询失败：HTTP 500"}]}
        """, to: skipURL, "跳过")
        /// 最新面板显示的是不是这一份样例：认余额卡片里的 kimi 那一行（卡片总是列出全部条目，上一份样例里没有它）
        func skipArrived() -> Bool {
            newestPanel().map {
                ($0.1.subviews.compactMap { $0 as? CardView }.last?.subviews
                    .contains { (($0 as? TextLabel)?.text.string.hasPrefix("kimi  ")) ?? false }) ?? false
            } ?? false
        }
        _ = startExtra("/bin/cat \(skipURL.path)")
        check("跳过场景：数据到达", wait(10, skipArrived) ? "是" : "否", "是")
        guard let (skipPanel, skipContent, skipTitle) = newestPanel() else {
            bad("跳过场景：面板没有出现")
            finish()
        }
        let skipChips = chips(of: skipTitle)
        check("跳过：对照条件——一共 6 枚 chip（3 个订阅加 3 个余额条目）", CGFloat(skipChips.count), 6)
        check("跳过：放不下的第 5 枚被跳过，更窄的第 6 枚照常画出", shownShorts(of: skipTitle), ["01-w", "02-z", "03-a", "de", "ki"])
        check("跳过：被跳过的是金额很长的那一枚", skipChips.filter(\.isHidden).map(\.info.short), ["ai"])
        check("跳过：画出来的 chip 不重叠、不压到 ×", chipLayoutProblems(of: skipTitle).joined(separator: "；"), "")
        if let hidden = skipChips.first(where: \.isHidden), let first = skipChips.first {
            let gap = NSPoint(x: first.frame.maxX + 1.5, y: first.frame.midY)
            check("跳过：对照条件——被跳过的 chip 留在 (0,0) 起的旧位置，宽度盖到了前两枚 chip 之间的空隙",
                  hidden.frame.contains(gap) ? "盖到" : "盖不到", "盖到")
            check("跳过：悬停在 chip 之间的空隙上得到整体提示，不被没画出来的 chip 抢答",
                  tooltip(on: skipTitle, at: gap), overallTooltip(of: skipTitle))
        } else {
            bad("跳过：找不到被跳过的 chip，悬停提示的回归断言未测")
        }
        check("跳过：整体提示仍列出全部条目（首行加 6 条）",
              CGFloat(overallTooltip(of: skipTitle).components(separatedBy: "\n").count), 7)
        check("跳过：余额卡片照常列出三个条目",
              skipContent.subviews.compactMap { $0 as? CardView }.last?.subviews.compactMap { ($0 as? TextLabel)?.text.string } ?? [],
              ["● API 余额", "deepseek  ¥168.92（充值 168.92 · 赠送 0.00）",
               "aicodewith  ¥123456789012345（充值 123456789012345 · 赠送 0.00）", "kimi  余额查询失败：HTTP 500"])
        skipPanel.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        finish()
    }
}

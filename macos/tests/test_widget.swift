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
        func checkLayout(_ content: ContentView, blockCount: Int, tag: String = "") {
            content.layoutSubtreeIfNeeded()
            let blocks = content.subviews.filter { !($0 is BackgroundEffect) && !($0 is TitleRowView) }
            check("\(tag)数据块数与订阅数一致", CGFloat(blocks.count), CGFloat(blockCount))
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
        finish()
    }
}

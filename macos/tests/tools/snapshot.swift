// 离屏渲染工具：把小组件几种展示状态下的面板内容画成 PNG，并把界面暴露给读屏软件的文字转储成文件
// 用途: 检查排版与配色。锁屏期间、或者宿主没有屏幕录制权限时截不了屏，离屏渲染不经过屏幕
// 局限: 毛玻璃底在离屏结果里是透明的，这里垫深灰底；图层的圆角与描边也不进离屏结果，按同样的参数手工补画。
//       所以它能看排版与配色，不能代替真机观感
// 不做的事: 不发起真实查询（查询命令只有现成的几条，不联网）、不发输入、不读写用户的偏好、缓存、运行日志，
//           也不占单实例锁（锁在正式入口里才获取）。用户的小组件开着也能跑，锁屏也能跑
// 构建: 同目录 build.sh 的 snapshot 目标。和小组件的源码一起编译：界面源码复制一份、只去掉入口标记（@main），
//       入口由本文件提供，界面源码本身不改
// 用法: snapshot <输出目录> <样例 JSON> [余额样例 JSON]
//       snapshot --hidden <查询结果 JSON> <清单文件>
//         不出面板：按小组件的真实排版算出标题行放不下、按规则不画的 chip，写成清单给 check_s4.py。
//         清单两行：fresh 是不带"缓存"小标时藏起的 chip，stale 是带小标时藏起的，chip 文字之间用制表符分隔
// 输出: 每种状态一张 PNG；另有可访问文本转储（ax_primary.txt、ax_sample.txt、ax_many.txt，给了余额样例时再加 ax_balances.txt）
//       和对应的数据（样例 JSON 本身、sample.json、many.json），交给 check_s4.py 做进程内的核对
// 面板会真的在屏幕上出现一小会儿（离屏渲染要求视图已经布局），摆在屏幕左侧，不挡右上角正在运行的小组件
import AppKit

/// 内存版键值存储（同仓库集成测试里的那个）：不让小组件把状态写进用户的偏好
final class MemoryStore: KeyValueStore {
    private var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@main
enum SnapshotTool {
    /// 输出目录
    private static var out = URL(fileURLWithPath: "/")
    /// 样例数据：第 1 张（就绪状态）用它渲染，也是进程内核对的依据
    private static var primaryURL = URL(fileURLWithPath: "/")
    /// 三个订阅都成功的数据（代码里拼出来的），第 9 张与第二份核对用
    private static var sampleURL = URL(fileURLWithPath: "/")
    /// 带余额的样例数据（可选的第三个参数），第 12 张与第三份核对用；没给时不出第 12 张
    private static var balancesURL: URL?
    /// 自检没过：--hidden 单独排版的结果与真实面板里排出来的不一致
    private static var hiddenOracleMismatch = false

    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        _ = NSApplication.shared.setActivationPolicy(.accessory)
        let arguments = CommandLine.arguments
        if arguments.count == 4, arguments[1] == "--hidden" {
            exit(writeHiddenList(from: URL(fileURLWithPath: arguments[2]), to: URL(fileURLWithPath: arguments[3])))
        }
        guard arguments.count == 3 || arguments.count == 4 else {
            print("用法: snapshot <输出目录> <样例 JSON> [余额样例 JSON]\n      snapshot --hidden <查询结果 JSON> <清单文件>")
            exit(2)
        }
        out = URL(fileURLWithPath: arguments[1])
        primaryURL = URL(fileURLWithPath: arguments[2])
        if arguments.count == 4 {
            balancesURL = URL(fileURLWithPath: arguments[3])
        }
        sampleURL = out.appendingPathComponent("sample.json")
        // 查询命令按空白切分，路径里有空格的话 cat 命令会被拆错，这里直接拒绝
        if out.path.contains(" ") || primaryURL.path.contains(" ") || balancesURL?.path.contains(" ") == true {
            print("!! 输出目录与样例 JSON 的路径里不能有空格：\(out.path) \(primaryURL.path) \(balancesURL?.path ?? "")")
            exit(2)
        }
        guard (try? String(contentsOf: primaryURL, encoding: .utf8)) != nil else {
            print("!! 读不到样例数据 \(primaryURL.path)")
            exit(2)
        }
        if let balancesURL = balancesURL, (try? String(contentsOf: balancesURL, encoding: .utf8)) == nil {
            print("!! 读不到余额样例数据 \(balancesURL.path)")
            exit(2)
        }
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        } catch {
            print("!! 建不出输出目录 \(out.path): \(error)")
            exit(2)
        }
        renderAll()
        exit(hiddenOracleMismatch ? 1 : 0)
    }

    /// 按小组件的真实排版，算一份查询结果在标题行里哪些 chip 画得出来、哪些放不下。
    /// 标题行单独排版、不放进窗口：chip 可不可见只取决于文字的宽度和标题行的宽度（302，同 ContentView 的摆法）。
    /// 这种排法与真实面板是否一致，由 renderAll 里第 11 种状态的自检核对
    private static func splitChips(payload: UsagePayload, stale: Bool) -> (shown: [String], hidden: [String]) {
        let row = TitleRowView()
        row.frame = NSRect(x: 0, y: 0, width: Layout.width - Layout.insetLeft - Layout.insetRight, height: TitleRowView.height)
        row.render(.ready(payload: payload, stale: stale))
        row.layoutSubtreeIfNeeded()
        func text(_ chip: ChipView) -> String { (chip.accessibilityValue() as? String) ?? "" }
        let chips = row.subviews.compactMap { $0 as? ChipView }
        return (chips.filter { !$0.isHidden }.map(text), chips.filter(\.isHidden).map(text))
    }

    /// --hidden：读一份查询结果（--json 的原文），算出不带、带"缓存"小标时各藏起哪些 chip，写成清单。返回退出码
    private static func writeHiddenList(from jsonURL: URL, to listURL: URL) -> Int32 {
        guard let raw = try? String(contentsOf: jsonURL, encoding: .utf8), case .success(let payload) = classifyOutput(stdout: raw, stderr: "") else {
            print("!! 读不了查询结果 \(jsonURL.path)（应当是查询脚本 --json 输出的原文）")
            return 2
        }
        // 带小标时标题行少放得下一枚 chip，两种状态各算一遍
        let lines = [(key: "fresh", hidden: splitChips(payload: payload, stale: false).hidden),
                     (key: "stale", hidden: splitChips(payload: payload, stale: true).hidden)]
            .map { [$0.key] + $0.hidden }.map { $0.joined(separator: "\t") }
        do {
            try (lines.joined(separator: "\n") + "\n").write(to: listURL, atomically: true, encoding: .utf8)
        } catch {
            print("!! 写清单失败 \(listURL.path): \(error)")
            return 2
        }
        let count = lines.map { $0.components(separatedBy: "\t").count - 1 }
        print("放不下的 chip：不带小标 \(count[0]) 枚，带小标 \(count[1]) 枚，清单写入 \(listURL.path)")
        return 0
    }

    /// 让主线程的 run loop 转一段时间（等查询出结果、等布局）
    private static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// 把内容视图画成 2 倍像素的 PNG：深灰底 → 圆角裁剪 → 内容 → 描边
    private static func snapshot(_ content: NSView, named name: String) {
        let scale: CGFloat = 2
        let size = content.bounds.size
        let pixels = NSSize(width: size.width * scale, height: size.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        content.layoutSubtreeIfNeeded()
        content.cacheDisplay(in: content.bounds, to: rep)
        let image = NSImage(size: pixels)
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: pixels)
        NSColor(srgbRed: 0.12, green: 0.12, blue: 0.15, alpha: 1).setFill()
        rect.fill()
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1),
                                 xRadius: Layout.cornerRadius * scale, yRadius: Layout.cornerRadius * scale)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        rep.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(Layout.borderAlpha).setStroke()
        shape.lineWidth = 2
        shape.stroke()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            print("!! \(name).png 编不出来")
            return
        }
        do {
            try png.write(to: out.appendingPathComponent(name + ".png"))
            print("已输出 \(name).png（\(Int(size.width))×\(Int(size.height))pt）")
        } catch {
            print("写 \(name).png 失败: \(error)")
        }
    }

    /// 起一个小组件，等面板出现后再让 run loop 转 settle 秒（等查询出结果），把面板交给处理函数，最后关掉面板。
    /// cached 是启动时载入的缓存（nil 表示没有），command 是查询命令（nil 表示没有覆盖）
    private static func withWidget(cached: String?, command: String?, settle: TimeInterval = 1.5,
                                  _ body: (WidgetPanel, ContentView) -> Void) {
        // 偏好用内存版存储：不在用户的偏好目录里留文件
        let store = MemoryStore()
        store.set(command, forKey: StateKey.queryCommand)
        // 关掉自动刷新，免得前一张的状态在后面的渲染期间被定时器改掉
        store.set(0.0, forKey: StateKey.autoRefreshSec)
        // 面板摆在屏幕左侧、上边缘离可见区顶部 160pt
        let visible = NSScreen.screens.first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        store.set(60.0, forKey: StateKey.winX)
        store.set(visible.maxY - 160, forKey: StateKey.winY)
        // 缓存与运行日志都放进输出目录下一个一次性的子目录，不碰用户的那一份
        let work = out.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let cacheURL = work.appendingPathComponent("last.json")
        if let cached = cached {
            try! cached.write(to: cacheURL, atomically: true, encoding: .utf8)
        }
        // 查询脚本的查找起点是一个空的临时目录，向上三层也没有 glm_usage_all.py：没给查询命令时才是"找不到脚本"
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("glmu-snapshot-" + UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let controller = WidgetController(store: store, cacheURL: cacheURL, logURL: work.appendingPathComponent("log"),
                                          bundleDir: empty, version: "snapshot")
        controller.show()
        var panel: WidgetPanel?
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            // 关掉的面板还留在 NSApp.windows 里，要取最新的那个可见面板
            panel = NSApp.windows.compactMap { $0 as? WidgetPanel }.last { $0.isVisible }
            if panel != nil { break }
            spin(0.05)
        }
        guard let found = panel, let content = found.contentView as? ContentView else {
            print("!! 面板没有出现")
            return
        }
        spin(settle)
        body(found, content)
        found.close()
    }

    /// 在面板里、距窗口左上角 (dx, dy) 处点一下：事件直接递给面板，不经过系统，屏幕上的鼠标不动
    private static func click(_ panel: WidgetPanel, dx: CGFloat, dy: CGFloat) {
        let top = panel.frame.maxY
        let screen = NSPoint(x: panel.frame.minX + dx, y: top - dy)
        let location = panel.convertPoint(fromScreen: screen)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 0) else { continue }
            panel.sendEvent(event)
        }
    }

    /// 把界面暴露给读屏软件的文字按 probe text 的格式转储出来（角色、位置、value=…）。
    /// 外部进程经辅助功能接口读到的就是这些方法的返回值；屏幕锁定时外部读不了，进程内可以直接调。
    /// 隐藏的视图不在辅助功能树里，跳过
    private static func axDump(_ view: NSView) -> [String] {
        var lines: [String] = []
        if view.isHiddenOrHasHiddenAncestor { return lines }
        if view.isAccessibilityElement() {
            let role = view.accessibilityRole()?.rawValue ?? "?"
            let frame = view.convert(view.bounds, to: nil)
            var line = "\(role)\t\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
            if let label = view.accessibilityLabel() { line += "\tlabel=\(label)" }
            if let value = view.accessibilityValue() as? String { line += "\tvalue=\(value)" }
            lines.append(line)
        }
        for subview in view.subviews {
            lines += axDump(subview)
        }
        return lines
    }

    private static func writeDump(_ panel: WidgetPanel, named name: String) {
        guard let content = panel.contentView else { return }
        let text = axDump(content).joined(separator: "\n") + "\n"
        do {
            try text.write(to: out.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
        } catch {
            print("写 \(name).txt 失败: \(error)")
        }
    }

    /// 依次渲染各种状态
    private static func renderAll() {
        let primary = (try? String(contentsOf: primaryURL, encoding: .utf8)) ?? "{}"
        let echoPrimary = "/bin/cat \(primaryURL.path)"

        // 1 就绪：数据齐全、查询成功（不带"缓存"小标）。样例里有一个失败的订阅、带明细的行、未知的重置时间
        withWidget(cached: nil, command: echoPrimary) { panel, content in
            snapshot(content, named: "1-ready")
            writeDump(panel, named: "ax_primary")
        }
        // 2 首次启动、查询还没回来：状态行"查询中…"，内容区只有最小高度
        withWidget(cached: nil, command: "/bin/sleep 40", settle: 0.6) { _, content in
            snapshot(content, named: "2-querying-no-cache")
        }
        // 3 折叠
        withWidget(cached: nil, command: echoPrimary) { panel, content in
            click(panel, dx: 80, dy: 70)
            snapshot(content, named: "3-collapsed")
        }
        // 4 手动刷新的瞬间：有数据时点标题行，chip 换成黄色"查询中…"。点完立刻渲染：查询结果要等下一轮 run loop 才回来
        withWidget(cached: primary, command: echoPrimary) { panel, content in
            // 先让首个查询完成（带缓存启动时不闪"查询中"），再点标题行
            spin(1.0)
            click(panel, dx: 40, dy: 28)
            snapshot(content, named: "4-querying-with-cache")
        }
        // 5 带缓存的失败：顶部橙字原因 + "缓存"小标
        withWidget(cached: primary, command: "/no/such/python3 x") { _, content in
            snapshot(content, named: "5-failure-with-cache")
        }
        // 6 没有缓存的失败：状态行红字 + 内容区提示
        withWidget(cached: nil, command: "/no/such/python3 x") { _, content in
            snapshot(content, named: "6-failure-no-cache")
        }
        // 7 找不到查询脚本（.app 被挪出仓库），没有缓存
        withWidget(cached: nil, command: nil, settle: 0.6) { _, content in
            snapshot(content, named: "7-script-missing")
        }
        // 8 找不到查询脚本，但有缓存
        withWidget(cached: primary, command: nil) { _, content in
            snapshot(content, named: "8-script-missing-with-cache")
        }
        // 9 三个订阅都成功，每个三个维度（数据由 profile 拼出）
        try! payload((1...3).map { profile($0) }).write(to: sampleURL, atomically: true, encoding: .utf8)
        withWidget(cached: nil, command: "/bin/cat \(sampleURL.path)") { panel, content in
            snapshot(content, named: "9-three-profiles")
            writeDump(panel, named: "ax_sample")
        }

        // ---- 压力用例 ----
        // 10 超长订阅名、超长维度名、超长明细（都应换行或在固定列内省略，不应被裁掉）
        let longURL = out.appendingPathComponent("long.json")
        try! payload([
            """
            {"name": "01-a-very-long-profile-name-that-keeps-going-and-going-until-it-wraps-around-glm-coding-plan",
             "ok": true, "level": "max", "rows": [
               {"name": "5 小时窗口", "pct": 91.4, "extra": "剩 8.6%", "reset": "2026-12-01 08:30",
                "details": "glm-4.6=1200; glm-4.5-air=300; glm-4.5=12; search-prime=125; web-reader=72; zread=0; a-very-long-model-name-nobody-remembers=99999"},
               {"name": "一个名字特别特别长的维度名称在固定列里放不下会变成省略号", "pct": 0.4, "extra": "剩 9999", "reset": "未知", "details": ""}],
             "error": ""}
            """,
            """
            {"name": "无序号的订阅", "ok": true, "level": "", "rows": [
               {"name": "5 小时窗口", "pct": 60, "extra": "剩 40%", "reset": "2026-12-01 08:30", "details": ""}],
             "error": ""}
            """,
        ]).write(to: longURL, atomically: true, encoding: .utf8)
        withWidget(cached: nil, command: "/bin/cat \(longURL.path)") { _, content in
            snapshot(content, named: "10-long-text")
        }

        // 11 订阅很多（9 个 × 3 个维度）：窗口会比屏幕还高，看会不会出异常
        let manyURL = out.appendingPathComponent("many.json")
        try! payload((1...9).map { profile($0) }).write(to: manyURL, atomically: true, encoding: .utf8)
        withWidget(cached: nil, command: "/bin/cat \(manyURL.path)") { panel, content in
            let visible = NSScreen.screens.first?.visibleFrame ?? .zero
            print("    屏幕可见区高 \(Int(visible.height))，窗口 \(Int(panel.frame.height)) 高，左上角离可见区顶部 \(Int(visible.maxY - panel.frame.maxY))")
            snapshot(content, named: "11-many-profiles")
            writeDump(panel, named: "ax_many")
            // 自检：--hidden 是把标题行单独排版算的，结果要与这个真实面板里排出来的逐枚一致
            if let raw = try? String(contentsOf: manyURL, encoding: .utf8), case .success(let payload) = classifyOutput(stdout: raw, stderr: ""),
               let row = content.subviews.compactMap({ $0 as? TitleRowView }).first {
                row.layoutSubtreeIfNeeded()
                let shown = row.subviews.compactMap { $0 as? ChipView }.filter { !$0.isHidden }
                    .map { ($0.accessibilityValue() as? String) ?? "" }
                let alone = splitChips(payload: payload, stale: false).shown
                if shown == alone {
                    print("自检：算放不下清单用的单独排版与真实面板一致（可见 \(shown.count) 枚，放不下 \(payload.chips.count - shown.count) 枚）")
                } else {
                    print("!! 自检：算放不下清单用的单独排版与真实面板不一致：面板里可见 \(shown.count) 枚，单独排版可见 \(alone.count) 枚")
                    hiddenOracleMismatch = true
                }
            } else {
                print("!! 自检：取不到第 11 种状态的数据或标题行")
                hiddenOracleMismatch = true
            }
        }

        // 12 余额：两个订阅，加成功、失败、占位各一个余额条目（样例由可选的第三个参数给出）。
        // 标题行在订阅 chip 之后多出两枚余额 chip（占位条目不出 chip），内容区末尾多一张"API 余额"卡片
        if let balancesURL = balancesURL {
            withWidget(cached: nil, command: "/bin/cat \(balancesURL.path)") { panel, content in
                snapshot(content, named: "12-balances")
                writeDump(panel, named: "ax_balances")
            }
        } else {
            print("没有给余额样例，不出第 12 种状态")
        }
    }

    /// 拼一个订阅的 JSON；rows 是维度个数（第一个维度固定叫"5 小时窗口"，chip 取它）
    private static func profile(_ index: Int, rows: Int = 3) -> String {
        let profileName = String(format: "%02d-plan%02d-glm-coding-plan", index, index)
        let quotaRows = (1...max(rows, 1)).map { r -> String in
            let rowName = r == 1 ? "5 小时窗口" : "维度\(r)"
            return """
            {"name": "\(rowName)", "pct": \(5 * r), "extra": "剩 \(100 - 5 * r)%", "reset": "2026-12-0\(r) 10:00", "details": ""}
            """
        }.joined(separator: ",\n")
        return """
        {"name": "\(profileName)", "ok": true, "level": "max", "rows": [\(quotaRows)], "error": ""}
        """
    }

    /// 把几个订阅拼成一份完整的查询结果
    private static func payload(_ profiles: [String]) -> String {
        "{\n  \"queried_at\": \"2026-11-28 02:00:00\",\n  \"results\": [\n\(profiles.joined(separator: ",\n"))\n  ]\n}"
    }
}

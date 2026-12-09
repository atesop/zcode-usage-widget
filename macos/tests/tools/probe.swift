// 界面探测工具：查询某个进程的窗口与辅助功能树，按需合成鼠标、键盘事件
// 用途: 冒烟脚本靠它读小组件显示的文字、定位窗口、注入点击与拖动
// 环境变量 PROBE_PID 设为目标进程的进程号。只查目标进程的命令必须设；
//       不针对某个进程的命令（front、mouse、move、shift、trusted）不用设
// 安全约束:
//   - 凡是注入输入的命令，都先确认目标位置落在目标进程自己的可访问元素上，否则拒绝并返回 1，
//     防止点击穿透到别的程序
//   - Esc 只在有证据表明目标面板持有键盘焦点时才发；诊断键盘焦点用无害的 shift（左 Shift）
//   - 不提供"不经自检发任意按键"的命令
// 退出码: 0 成功；1 被自检拒绝，或 iskey 查到面板不持有键盘焦点；2 用法有误
// 用法:
//   probe frame                 屏上主窗口的矩形 "x,y wxh"（屏幕坐标，原点在主屏左上）；没有则什么都不输出
//   probe list                  目标进程名下的全部窗口（含提示框等辅助窗口）
//   probe text                  逐行打印目标进程的可访问元素：角色、位置、文字值（制表符分隔）
//   probe keywin                目标进程自己认的焦点窗口与主窗口
//   probe iskey                 目标面板是否持有键盘焦点
//   probe hit X Y               某个屏幕坐标下是哪个进程的哪个元素（只读）
//   probe focused               系统当前的焦点元素属于哪个进程（只读）
//   probe front                 当前最前面的程序（只读）
//   probe mouse                 当前鼠标位置（只读，屏幕坐标）
//   probe clickat DX DY         在主窗口内、距窗口左上角 (DX, DY) 处单击
//   probe dragat DX DY EX EY    从 (DX, DY) 按下，拖到偏移 (EX, EY) 后松开
//   probe hover DX DY           把鼠标移到主窗口内 (DX, DY) 处停住（不点击）
//   probe move X Y              把鼠标移到指定屏幕坐标（测完把鼠标放回原处用）
//   probe esc                   按一下 Esc（目标面板不持有键盘焦点则拒绝）
//   probe shift                 按一下左 Shift（无害，用来观察键盘焦点在谁那里）
//   probe convert "x,y wxh"     把窗口列表报出的矩形换算成真实屏幕坐标（给脱机自测用，不需要目标进程）
//   probe trusted               本进程是否有辅助功能权限
// 坐标: 对外的坐标一律是真实的屏幕坐标（原点在主屏左上）。窗口列表报出的矩形有时被窗口服务器缩放过——主显示器休眠并锁屏时
//       等比缩小、居中——本工具按环境变量 PROBE_WIN_SCALE、PROBE_WIN_DX、PROBE_WIN_DY 把读数换算回去（lib.sh 的 calibrate 导出；
//       参数来自 envcheck --calibrate）。这三个变量没设或者不完整，就按不缩放处理
import AppKit
import ApplicationServices

let environment = ProcessInfo.processInfo.environment
let pid = Int32(environment["PROBE_PID"] ?? "") ?? -1
let arguments = CommandLine.arguments

// MARK: 坐标换算

/// 换算参数：真实坐标 = （报出的坐标 − 偏移）÷ 比例。三个变量都给了、都是数字、比例是正数才算数
let calibration: (scale: Double, dx: Double, dy: Double)? = {
    guard let scaleText = environment["PROBE_WIN_SCALE"], let dxText = environment["PROBE_WIN_DX"],
          let dyText = environment["PROBE_WIN_DY"],
          let scale = Double(scaleText), let dx = Double(dxText), let dy = Double(dyText),
          scale > 0, scale.isFinite else { return nil }
    return (scale, dx, dy)
}()

/// 窗口列表报出的矩形 → 真实屏幕坐标。
/// 报出的矩形在窗口服务器那头已经贴着像素取过整：左、上边缘向下取整，右、下边缘向上取整（2026-11-28 实测）。
/// 所以四条边分别还原：左、上取不小于它的最小整数，右、下取不大于它的最大整数。
/// 比例小于 1 时，报出的同一个像素可能对应两个相邻的真实坐标，还原会差 1 像素（宽高最多差 2）——
/// 所以几何断言在换算状态下带容差（lib.sh 的 check_geo）
func displayRect(_ reported: CGRect) -> CGRect {
    guard let values = calibration, values.scale != 1 || values.dx != 0 || values.dy != 0 else { return reported }
    // epsilon：抵消除法的浮点误差，免得恰好落在整数上的边缘多算 1
    let epsilon = 1e-7
    let left = ceil((reported.minX - values.dx) / values.scale - epsilon)
    let top = ceil((reported.minY - values.dy) / values.scale - epsilon)
    let right = floor((reported.maxX - values.dx) / values.scale + epsilon)
    let bottom = floor((reported.maxY - values.dy) / values.scale + epsilon)
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
}

/// 把 "x,y wxh" 这样的文字解析成矩形
func parseRect(_ text: String) -> CGRect? {
    let parts = text.split(separator: " ")
    guard parts.count == 2 else { return nil }
    let origin = parts[0].split(separator: ",")
    let size = parts[1].split(separator: "x")
    guard origin.count == 2, size.count == 2,
          let x = Double(origin[0]), let y = Double(origin[1]), let width = Double(size[0]), let height = Double(size[1]) else {
        return nil
    }
    return CGRect(x: x, y: y, width: width, height: height)
}

/// 主窗口的最高层级。悬停提示等辅助窗口的层级比它高，不算主窗口
let maxMainWindowLayer = 25

/// 针对目标进程的命令：没给进程号就不能跑
func requireTarget() {
    guard pid > 0 else {
        print("用法有误：要先设环境变量 PROBE_PID 为目标进程的进程号")
        exit(2)
    }
}

// MARK: 窗口

func targetWindows() -> [[String: Any]] {
    let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    return all.filter { window in
        (window[kCGWindowOwnerPID as String] as? Int32) == pid
    }
}

/// 窗口列表里这个窗口的矩形，换成真实的屏幕坐标
func bounds(of window: [String: Any]) -> CGRect {
    if let dict = window[kCGWindowBounds as String] as? NSDictionary,
       let rect = CGRect(dictionaryRepresentation: dict) {
        return displayRect(rect)
    }
    return .zero
}

/// 屏上那个主窗口。提示窗口层级更高、排在列表前面，不能拿它当基准：只认普通层级的窗口
func onscreenWindow() -> CGRect {
    let window = targetWindows().first { candidate in
        (candidate[kCGWindowIsOnscreen as String] as? Bool) == true
            && ((candidate[kCGWindowLayer as String] as? Int) ?? 99) < maxMainWindowLayer
    }
    return bounds(of: window ?? [:])
}

/// 屏幕坐标 → 一行文字。取整而不截断：换算回来的坐标带着浮点误差，截断会差 1
func rectText(_ rect: CGRect) -> String {
    "\(Int(rect.minX.rounded())),\(Int(rect.minY.rounded())) \(Int(rect.width.rounded()))x\(Int(rect.height.rounded()))"
}

func listWindows() {
    let windows = targetWindows()
    if windows.isEmpty {
        print("（目标进程没有窗口）")
    }
    for window in windows {
        let id = window[kCGWindowNumber as String] as? Int ?? -1
        let layer = window[kCGWindowLayer as String] as? Int ?? -999
        let alpha = window[kCGWindowAlpha as String] as? Double ?? -1
        let onscreen = window[kCGWindowIsOnscreen as String] as? Bool ?? false
        print("id=\(id) layer=\(layer) alpha=\(alpha) onscreen=\(onscreen) bounds=\(rectText(bounds(of: window)))")
    }
}

// MARK: 事件

func post(_ type: CGEventType, at point: CGPoint) {
    guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
        return
    }
    // 合成的按下、拖动、松开要带点击计数，否则 AppKit 可能不当成一次点击
    if type != .mouseMoved {
        event.setIntegerValueField(.mouseEventClickState, value: 1)
    }
    event.post(tap: .cghidEventTap)
}

func postKey(_ keyCode: CGKeyCode) {
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down) else { continue }
        event.post(tap: .cghidEventTap)
        usleep(50_000)
    }
}

/// 主窗口左上角偏移 (dx, dy) 对应的屏幕坐标
func windowPoint(_ dx: Double, _ dy: Double) -> CGPoint {
    let rect = onscreenWindow()
    return CGPoint(x: rect.minX + dx, y: rect.minY + dy)
}

func argument(_ index: Int, _ fallback: Double = 0) -> Double {
    index < arguments.count ? (Double(arguments[index]) ?? fallback) : fallback
}

// MARK: 辅助功能读取

func axAttribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return status == .success ? value : nil
}

func elementPid(_ element: AXUIElement) -> pid_t {
    var owner: pid_t = 0
    AXUIElementGetPid(element, &owner)
    return owner
}

func describe(_ element: AXUIElement) -> String {
    let role = (axAttribute(element, kAXRoleAttribute) as? String) ?? "?"
    let value = (axAttribute(element, kAXValueAttribute) as? String) ?? ""
    let title = (axAttribute(element, kAXTitleAttribute) as? String) ?? ""
    return "pid=\(elementPid(element)) role=\(role) value=[\(value)] title=[\(title)]"
}

func axPoint(_ value: AnyObject?) -> CGPoint {
    var point = CGPoint.zero
    if let value = value, CFGetTypeID(value) == AXValueGetTypeID() {
        AXValueGetValue(value as! AXValue, .cgPoint, &point)
    }
    return point
}

func axSize(_ value: AnyObject?) -> CGSize {
    var size = CGSize.zero
    if let value = value, CFGetTypeID(value) == AXValueGetTypeID() {
        AXValueGetValue(value as! AXValue, .cgSize, &size)
    }
    return size
}

func frameOf(_ element: AXUIElement) -> CGRect {
    CGRect(origin: axPoint(axAttribute(element, kAXPositionAttribute)), size: axSize(axAttribute(element, kAXSizeAttribute)))
}

func elementAt(_ point: CGPoint) -> AXUIElement? {
    var found: AXUIElement?
    let status = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &found)
    return status == .success ? found : nil
}

/// 深度优先收集目标进程名下的可访问元素（防环、限深）
func collect(_ element: AXUIElement, depth: Int, into output: inout [AXUIElement]) {
    guard depth < 14, elementPid(element) == pid, !(output.contains { CFEqual($0, element) }) else { return }
    output.append(element)
    for child in (axAttribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        collect(child, depth: depth + 1, into: &output)
    }
}

func targetElements() -> [AXUIElement] {
    var output: [AXUIElement] = []
    let application = AXUIElementCreateApplication(pid)
    for window in (axAttribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
        collect(window, depth: 0, into: &output)
    }
    return output
}

/// 系统当前焦点元素属于哪个进程
func focusedOwner() -> AXUIElement? {
    guard let value = axAttribute(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) else { return nil }
    // 对 CoreFoundation 类型做条件转换会被判为"恒成立"而报错，这里判空之后直接转（加括号，否则编译器提示"把强制转写当可选值用"）
    return (value as! AXUIElement)
}

/// 发事件前自检：该点必须落在目标进程自己的元素上，否则拒绝（防点击穿透到别的程序）
func guardOwned(_ point: CGPoint) -> Bool {
    guard let element = elementAt(point) else {
        print("拒绝：该位置没有可访问元素，点击可能穿透")
        return false
    }
    guard elementPid(element) == pid else {
        print("拒绝：该位置属于别的进程: \(describe(element))")
        return false
    }
    return true
}

/// 屏幕坐标 → 输出一行
func dumpTexts() {
    let elements = targetElements()
    print("元素数: \(elements.count)")
    for element in elements {
        let role = (axAttribute(element, kAXRoleAttribute) as? String) ?? "?"
        let value = (axAttribute(element, kAXValueAttribute) as? String) ?? ""
        let title = (axAttribute(element, kAXTitleAttribute) as? String) ?? ""
        let label = (axAttribute(element, kAXDescriptionAttribute) as? String) ?? ""
        var line = "\(role)\t\(rectText(frameOf(element)))"
        if !title.isEmpty { line += "\ttitle=\(title)" }
        if !label.isEmpty { line += "\tlabel=\(label)" }
        if !value.isEmpty { line += "\tvalue=\(value)" }
        print(line)
    }
}

/// 目标进程自己认的焦点元素、焦点窗口与主窗口（按进程取，不看系统焦点）。
/// 面板可以是不激活应用的：它成了 key 窗口时，系统焦点元素可能是空的，这里给出另一半证据
func keyWindowInfo() {
    let application = AXUIElementCreateApplication(pid)
    if let focused = axAttribute(application, kAXFocusedUIElementAttribute) {
        print("进程内焦点元素：\(describe(focused as! AXUIElement))")
    } else {
        print("进程内焦点元素：没有")
    }
    for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
        guard let any = axAttribute(application, name) else {
            print("\(name)：没有")
            continue
        }
        let window = any as! AXUIElement
        let role = (axAttribute(window, kAXRoleAttribute) as? String) ?? "?"
        print("\(name)：role=\(role) 自报聚焦=\(isFocused(window) ? "是" : "否") 位置 \(rectText(frameOf(window)))")
    }
}

/// 窗口自己报告是否持有焦点（AXFocused）
func isFocused(_ window: AXUIElement) -> Bool {
    guard let value = axAttribute(window, kAXFocusedAttribute), CFGetTypeID(value) == CFBooleanGetTypeID() else { return false }
    return CFBooleanGetValue((value as! CFBoolean))
}

/// 目标面板是否持有键盘焦点：系统焦点元素属于目标进程，或者目标进程的焦点窗口自报为聚焦
func panelIsKey() -> Bool {
    if let focused = focusedOwner(), elementPid(focused) == pid { return true }
    let application = AXUIElementCreateApplication(pid)
    guard let window = axAttribute(application, kAXFocusedWindowAttribute) else { return false }
    return isFocused(window as! AXUIElement)
}

/// 屏幕是否锁定。锁定时系统不向普通程序派发合成输入，事件会落到锁屏界面上
func screenLocked() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
}

/// 注入输入前的两道公共检查：屏幕没锁、参数够。通过了返回 true
func mayInject(_ argumentCount: Int) -> Bool {
    if arguments.count < argumentCount {
        usage()
    }
    if screenLocked() {
        print("拒绝：屏幕处于锁定状态，不注入输入")
        exit(1)
    }
    return true
}

func usage() -> Never {
    print("用法: probe frame | list | text | keywin | iskey | hit X Y | focused | front | mouse")
    print("      probe clickat DX DY | dragat DX DY EX EY | hover DX DY | move X Y | esc | shift | convert \"x,y wxh\" | trusted")
    print("      针对目标进程的命令要先设环境变量 PROBE_PID")
    exit(2)
}

let mouseText: String = {
    let mouse = NSEvent.mouseLocation
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    return "\(Int(mouse.x)),\(Int(top - mouse.y))"
}()

switch arguments.count > 1 ? arguments[1] : "" {
case "frame":
    requireTarget()
    let rect = onscreenWindow()
    if rect != .zero { print(rectText(rect)) }
case "list":
    requireTarget()
    listWindows()
case "text":
    requireTarget()
    dumpTexts()
case "keywin":
    requireTarget()
    keyWindowInfo()
case "iskey":
    requireTarget()
    if panelIsKey() {
        print("面板持有键盘焦点（系统焦点元素属于目标进程，或目标进程的焦点窗口自报为聚焦）")
    } else {
        print("面板没有持有键盘焦点的证据")
        exit(1)
    }
case "hit":
    guard mayInject(4) else { exit(2) }
    if let element = elementAt(CGPoint(x: argument(2), y: argument(3))) {
        print(describe(element))
    } else {
        print("该位置没有可访问元素")
    }
case "focused":
    if let focused = focusedOwner() {
        print(describe(focused))
    } else {
        print("没有焦点元素")
    }
case "front":
    print(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")
case "mouse":
    print(mouseText)
case "move":
    guard arguments.count >= 4 else { usage() }
    post(.mouseMoved, at: CGPoint(x: argument(2), y: argument(3)))
    print("moved \(mouseText)")
case "clickat":
    requireTarget()
    guard mayInject(4) else { exit(2) }
    let point = windowPoint(argument(2), argument(3))
    guard guardOwned(point) else { exit(1) }
    post(.leftMouseDown, at: point)
    usleep(60_000)
    post(.leftMouseUp, at: point)
    print("clicked \(Int(point.x)),\(Int(point.y))")
case "dragat":
    requireTarget()
    guard mayInject(6) else { exit(2) }
    let start = windowPoint(argument(2), argument(3))
    let end = windowPoint(argument(4), argument(5))
    guard guardOwned(start) else { exit(1) }
    post(.mouseMoved, at: start)
    usleep(40_000)
    post(.leftMouseDown, at: start)
    usleep(60_000)
    let steps = 12
    for step in 1...steps {
        let t = Double(step) / Double(steps)
        post(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
        usleep(25_000)
    }
    post(.leftMouseUp, at: end)
    print("dragged \(Int(start.x)),\(Int(start.y)) -> \(Int(end.x)),\(Int(end.y))")
case "hover":
    requireTarget()
    guard mayInject(4) else { exit(2) }
    let point = windowPoint(argument(2), argument(3))
    guard guardOwned(point) else { exit(1) }
    post(.mouseMoved, at: point)
    print("hover \(Int(point.x)),\(Int(point.y))")
case "esc":
    requireTarget()
    guard mayInject(2) else { exit(2) }
    guard panelIsKey() else {
        print("拒绝：焦点不在目标进程上（\(focusedOwner().map(describe) ?? "没有焦点元素")）")
        exit(1)
    }
    postKey(53)
    print("esc sent")
case "shift":
    guard mayInject(2) else { exit(2) }
    postKey(56)
    print("已按一下左 Shift")
case "convert":
    guard arguments.count == 3, let rect = parseRect(arguments[2]) else { usage() }
    print(rectText(displayRect(rect)))
case "trusted":
    print(AXIsProcessTrusted())
default:
    usage()
}

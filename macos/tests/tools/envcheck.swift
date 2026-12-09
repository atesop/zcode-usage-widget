// 环境检查工具：锁屏状态、显示器是否休眠、屏幕尺寸、最前面的程序、辅助功能权限。只读，不注入任何输入
// 做图形界面自动化之前第一步先跑它：屏幕锁定时辅助功能查询与合成输入全部失效，看着像被测程序坏了
// 输出是"键=值"每行一个，供脚本读取（见 lib.sh 的 envcheck_value、load_screen）
// 只输出状态位与尺寸，不输出用户名等身份信息
// 用法: envcheck               状态与尺寸
//       envcheck --calibrate   另做窗口坐标标定（会起一个透明窗口约 0.3 秒），多输出 win_scale、win_dx、win_dy
import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IONBF, 0)

/// 数字输出成最短的小数形式：1、0.9、96、-12.5
func number(_ value: Double) -> String {
    let text = String(format: "%.4f", value)
    return text.replacingOccurrences(of: "\\.?0+$", with: "", options: .regularExpression)
}

/// 从窗口列表里读回某个窗口报出的矩形（窗口服务器报出来的，未必是真实的屏幕坐标，见 calibrate）
func reportedBounds(windowNumber: Int) -> CGRect? {
    let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows where (window[kCGWindowNumber as String] as? Int) == windowNumber {
        if let dict = window[kCGWindowBounds as String] as? NSDictionary {
            return CGRect(dictionaryRepresentation: dict)
        }
    }
    return nil
}

/// 窗口坐标标定：量出"窗口列表报出的矩形"与真实屏幕坐标之间的换算，返回（比例、横向偏移、纵向偏移）。
/// 真实坐标 = （报出的坐标 − 偏移）÷ 比例。
/// 起因：主显示器休眠并锁屏时，窗口服务器把这时新建的窗口等比缩小、居中后再报——2026-11-28 在 1920×1080 的屏上实测
/// 缩到 0.9 倍、左右各偏 96、上下各偏 54（已经在屏幕上的旧窗口不受影响）。靠窗口几何下结论的冒烟在这时会把尺寸、位置全部判错。
/// 做法：起一个边长已知、完全透明、不接收鼠标事件的窗口，从窗口列表里读回它的矩形，与真实矩形相比
func windowCoordinateCalibration() -> (scale: Double, dx: Double, dy: Double)? {
    guard let screen = NSScreen.screens.first else { return nil }
    let side: CGFloat = 400
    // 窗口放在主屏左下角内侧。屏幕不到 800×800 就放不下，不标定
    guard screen.frame.width >= side * 2, screen.frame.height >= side * 2 else { return nil }
    let frame = NSRect(x: side / 2, y: side / 2, width: side, height: side)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.backgroundColor = .clear
    window.orderFrontRegardless()
    // 窗口要等 run loop 转一圈才登记进窗口列表
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    defer { window.close() }
    guard let reported = reportedBounds(windowNumber: window.windowNumber), reported.width > 0, reported.height > 0 else {
        return nil
    }
    let scale = Double(reported.width / side)
    // 横纵比例不一致说明不是单纯的等比缩放（比如动画进行到一半），这种换算不了
    guard abs(Double(reported.height / side) - scale) < 0.01 else { return nil }
    let trueTop = screen.frame.maxY - frame.maxY
    return (scale, Double(reported.minX) - scale * Double(frame.minX), Double(reported.minY) - scale * Double(trueTop))
}

var locked = "unknown"
if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
    let isLocked = (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    locked = isLocked ? "1" : "0"
}
print("locked=\(locked)")
print("ax_trusted=\(AXIsProcessTrusted())")
print("frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")")
// 主显示器是否休眠。休眠时窗口列表报出的矩形可能被缩放过，见 --calibrate
print("display_asleep=\(CGDisplayIsAsleep(CGMainDisplayID()) != 0 ? 1 : 0)")

// 鼠标位置用屏幕坐标：原点在主屏左上（AppKit 的原点在左下，这里翻过来）
let mouse = NSEvent.mouseLocation
let top = NSScreen.screens.first?.frame.maxY ?? 0
print("mouse=\(Int(mouse.x)),\(Int(top - mouse.y))")

// 屏幕用 AppKit 坐标（原点在主屏左下）。第一块是主屏；visible 是去掉菜单栏与程序坞之后的可见区
print("screen_count=\(NSScreen.screens.count)")
for (index, screen) in NSScreen.screens.enumerated() {
    let frame = screen.frame
    let visible = screen.visibleFrame
    print("screen\(index)_frame=\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))")
    print("screen\(index)_visible=\(Int(visible.minX)),\(Int(visible.minY)) \(Int(visible.width))x\(Int(visible.height))")
}

if CommandLine.arguments.contains("--calibrate") {
    // 起窗口得是个不显示 Dock 图标的界面程序
    _ = NSApplication.shared.setActivationPolicy(.accessory)
    if let calibration = windowCoordinateCalibration() {
        print("win_scale=\(number(calibration.scale))")
        print("win_dx=\(number(calibration.dx))")
        print("win_dy=\(number(calibration.dy))")
    } else {
        print("win_scale=unknown")
    }
}

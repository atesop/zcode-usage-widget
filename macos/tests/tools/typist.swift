// 按键对照窗口：一个普通窗口，把自己收到的修饰键变化与 Esc 记进日志。测试工具，不是小组件的一部分
// 用途: 充当"用户正在里面打字的程序"。验"某个程序抢不抢键盘焦点"时，看它还在不在收按键——
//       "最前面的程序没变"说明不了没抢按键，系统级的焦点读数也不可靠，只认按键有没有被收到
// 构建: 同目录 build.sh 的 typist 目标，产物是 macos/dist/tools/Typist.app
// 启动: open -n Typist.app --args <日志文件> [自动退出秒数]（会被激活，窗口成为接收按键的窗口）。
//       日志路径走命令行参数而不走环境变量：经 open 启动的应用不一定继承调用方的环境变量
// 日志: 启动时记一行"已启动"；修饰键的状态变化（比如单独按一下 Shift）记"收到 修饰键状态变化 keyCode=…"，
//       按下 Esc 记"收到 按下 keyCode=53"，别的按键不记。多次启动接着写，调用方要"从现在开始"的话自己记下行数
// 退出: 启动若干秒后自动退出（默认 120 秒，0 表示不自动退出），免得测试工具留在用户的桌面上；也响应 SIGTERM
import AppKit

setvbuf(stdout, nil, _IONBF, 0)

let arguments = CommandLine.arguments
/// 收到的按键写到哪：第一个参数；没给时是临时目录下的 glmu-typist.log
let logPath: String = arguments.count > 1 ? arguments[1] : NSTemporaryDirectory() + "glmu-typist.log"
/// 多少秒后自动退出：第二个参数
let lifetime: TimeInterval = TimeInterval(arguments.count > 2 ? arguments[2] : "") ?? 120

/// 往日志追加一行。多次启动会接着写，调用方需要"从现在开始"的话自己记下行数
func note(_ text: String) {
    let line = text + "\n"
    if let handle = FileHandle(forWritingAtPath: logPath) {
        handle.seekToEndOfFile()
        handle.write(line.data(using: .utf8)!)
        handle.closeFile()
    } else {
        do {
            try line.write(toFile: logPath, atomically: true, encoding: .utf8)
        } catch {
            print("写日志失败: \(error)")
        }
    }
}

final class TypistDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 本地事件监视器：窗口收到修饰键的状态变化就记一笔（单独按一下 Shift 就是这种）。
        // 普通按键只记 Esc（核对 Esc 有没有落到这里）：测试期间要是有人误打了几个字，不该被写进日志
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .flagsChanged {
                note("收到 修饰键状态变化 keyCode=\(event.keyCode)")
            } else if event.keyCode == 53 {
                note("收到 按下 keyCode=\(event.keyCode)")
            }
            return event
        }
        // 放在屏幕左中部，避开右上角的小组件。窗口里不放输入框：误打进来的字不显示
        let window = NSWindow(contentRect: NSRect(x: 400, y: 300, width: 460, height: 110),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "按键对照窗口（测试用，会自动关闭）"
        window.isReleasedWhenClosed = false
        let label = NSTextField(labelWithString: "测试用：对照窗口在收按键")
        label.frame = NSRect(x: 20, y: 44, width: 420, height: 22)
        window.contentView?.addSubview(label)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        note("已启动")
        if lifetime > 0 {
            Timer.scheduledTimer(withTimeInterval: lifetime, repeats: false) { _ in exit(0) }
        }
    }
}

signal(SIGTERM) { _ in exit(0) }
signal(SIGINT) { _ in exit(0) }
let application = NSApplication.shared
let delegate = TypistDelegate()
application.delegate = delegate
// NSApplication.delegate 是弱引用，用 withExtendedLifetime 保证委托在运行期存活
withExtendedLifetime(delegate) {
    application.run()
}

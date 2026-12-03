import AppKit

/// 程序入口。
///
/// 正常启动走 AppDelegate；带 `--ui-tests` 时以「无界面」模式跑一遍自检再退出
/// （自检代码在 Tests/ 目录下，编译进同一个二进制，方便在真实进程里验证）。
@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--ui-tests") {
            app.setActivationPolicy(.accessory)
            // 需要主循环跑起来，文本框/异步加载才能完成
            var code: Int32 = 1
            DispatchQueue.main.async {
                code = Int32(SelfTests.runAll())
                fflush(stdout)
                exit(code)
            }
            app.run()
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

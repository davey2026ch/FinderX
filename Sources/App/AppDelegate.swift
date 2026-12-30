import AppKit
import SwiftUI

/// 应用代理：生命周期、窗口管理、Dock 菜单、标签拖出成窗口。
///
/// 这一层只做"应用级"的事，具体命令（菜单项的动作）在 `AppCommands.swift`，
/// 菜单结构在 `MainMenu.swift`，键盘焦点相关在 `TextFocus.swift`。
final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var shared: AppDelegate!

    private(set) var windows: [FolderWindowController] = []
    private var isTerminating = false

    /// 标签拖出成独立窗口的过程（浮块面板 + 松手落点）
    private lazy var tabDrag = TabDragController(delegate: self)

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        NSWindow.allowsAutomaticWindowTabbing = false
        Theme.refresh()
        buildMainMenu()
        installClickAwayDefocus()

        // 数据目录（~/.FinderX）：建目录 + 从老位置（~/Library/Application Support/FinderX）搬一次家。
        // 必须在读写任何配置之前做。
        AppPaths.prepare()
        // 上次异常退出（崩溃 / 被强杀）可能留下中途的暂存文件，启动时清掉
        AppPaths.cleanStaleScratch()
        _ = Prefs.shared          // 触发初始化：首次运行时把老的 UserDefaults 导入 config.json
        FavoritesStore.shared.start()
        SidebarPrefsStore.shared.start()
        // 外接磁盘 / U 盘：启动扫描一次，并监听挂载 / 卸载通知实时更新左侧边栏
        RemovableVolumesStore.shared.start()
        // 剪切的文件可能在访达等外部程序里被粘贴走，定期清理已失效的灰色状态
        FileActions.startPendingCutWatcher()
        // 每次启动后 5 秒检查一次更新（运行期间不再检查）
        scheduleUpdateCheckOnLaunch()

        // 从别的应用切回来时，主动把当前显示的目录与磁盘对齐一次。
        // 文件系统事件（FSEvents）偶尔会漏（休眠唤醒、网络卷、权限限制等），
        // 漏一次就会表现为「文件已经不在，界面还显示着，点删除报不存在」。
        // 这一步是兜底，成本极低（只读当前显示的目录）。
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { _ in
            for state in TabState.allLiveStates {
                for t in state.tabs where !t.isSearching {
                    t.reconcileWithDisk()
                }
            }
        }

        // 调试用：FX_OPEN_DIR=/some/path 直接打开该目录
        if let envDir = ProcessInfo.processInfo.environment["FX_OPEN_DIR"], !envDir.isEmpty {
            openDebugWindows(firstPath: envDir)
            return
        }

        let initial = AppState.shared.savedTabs
        let paths: [URL] = initial.isEmpty ? [FileManager.default.homeDirectoryForCurrentUser] : initial.map { $0.url }
        let selected = initial.isEmpty ? 0 : AppState.shared.selectedTabIndex
        let wc = openWindow(paths: paths, selectedIndex: min(selected, max(0, paths.count - 1)))
        // 注意：不要在这里调用 window.center()。
        // 此时窗口可能还没有最终尺寸，center() 会把它算到屏幕外，表现为"进程在跑但看不到窗口"。
        // 窗口位置已由 FolderWindowController.restoreFrame() 负责。
        wc.window?.makeKeyAndOrderFront(nil)

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(appearanceChanged),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil)

        DispatchQueue.main.async { AppState.shared.scheduleTabsSave() }
    }

    /// 调试启动：按 `FX_OPEN_DIR`（可再加 `FX_OPEN_DIR2` 验证跨窗口拖拽）开窗口
    private func openDebugWindows(firstPath: String) {
        let wc = openWindow(paths: [URL(fileURLWithPath: firstPath)], selectedIndex: 0)
        wc.window?.makeKeyAndOrderFront(nil)

        if let second = ProcessInfo.processInfo.environment["FX_OPEN_DIR2"], !second.isEmpty {
            let wc2 = openWindow(paths: [URL(fileURLWithPath: second)], selectedIndex: 0)
            // 错开位置，避免完全重叠
            if let w = wc2.window, let main = wc.window {
                var f = main.frame
                f.origin.x = min(main.frame.maxX + 12,
                                 (NSScreen.main?.visibleFrame.maxX ?? 1800) - f.width)
                f.origin.y = max(main.frame.minY - 40, 40)
                w.setFrame(f, display: false)
            }
            wc2.window?.orderFront(nil)
        }
        DispatchQueue.main.async { AppState.shared.scheduleTabsSave() }
    }

    @objc private func appearanceChanged() { Theme.refresh() }

    // MARK: - 生命周期

    /// 关闭所有叶子窗口后退出
    func windowDidClose(_ wc: FolderWindowController) {
        windows.removeAll { $0 === wc }
        wc.state.unregisterLive()
        if windows.isEmpty && !isTerminating {
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        isTerminating = true
        AppState.shared.saveTabsNow()
        Prefs.shared.flush()      // 配置是延迟合并写盘的，退出前必须落一次
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if windows.isEmpty {
            _ = openWindow(paths: [FileManager.default.homeDirectoryForCurrentUser], selectedIndex: 0)
        }
        return true
    }

    // MARK: - 打开 URL（拖到 Dock 图标 / 访达"打开方式"）

    /// Dock 图标右键菜单。
    ///
    /// 系统默认只给「选项 / 打开 / 窗口列表」，这里补上「新建窗口」——
    /// 和其它文件管理器一致：哪怕当前一个窗口都没有，也能直接开一个新窗口。
    ///
    /// 注意：菜单项的 target 必须指向 AppDelegate 自己，否则会显示成灰色不可点。
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(title: "新建窗口", action: #selector(newWindow), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "macwindow.badge.plus", accessibilityDescription: "新建窗口")
        menu.addItem(item)
        return menu
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        if windows.isEmpty {
            _ = openWindow(paths: [first], selectedIndex: 0)
        } else if let wc = windows.first, let tab = wc.state.selectedTab {
            tab.navigate(to: first)
            wc.state.selectedTabID = tab.id
            wc.window?.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - 窗口管理

    @discardableResult
    func openWindow(paths: [URL], selectedIndex: Int) -> FolderWindowController {
        let wc = FolderWindowController(paths: paths, selectedIndex: selectedIndex)
        windows.append(wc)
        wc.show()
        return wc
    }

    /// 当前拿来做动作的窗口：优先键盘窗口，退回到第一个窗口
    func activeWC() -> FolderWindowController? {
        (NSApp.keyWindow?.windowController as? FolderWindowController) ?? windows.first
    }

    // MARK: - 标签拖出成独立窗口

    /// 按住标签拖动超过阈值时调用：开始显示跟随鼠标的浮块
    func beginTabDrag(tab: FolderTab, cursor: NSPoint, grabOffset: CGPoint, source: TabState) {
        tabDrag.begin(tab: tab, cursor: cursor, grabOffset: grabOffset, source: source)
    }

    /// 拖动过程中（手势每移动一步都会调用）
    func updateTabDrag(cursor: NSPoint) {
        tabDrag.update(cursor: cursor)
    }

    /// 松手：收掉浮块，在鼠标位置把标签变成独立窗口。
    /// 重复调用无副作用（手势的 onEnded 与兜底定时器都会调）。
    func endTabDrag(cursor: NSPoint?) {
        tabDrag.end(cursor: cursor)
    }

    /// 把标签从原窗口摘下，在鼠标位置以「该标签」为唯一内容开新窗口。
    ///
    /// - Parameters:
    ///   - tabID: 被拖的标签
    ///   - cursor: 鼠标当前屏幕坐标（左下角为原点的 Cocoa 坐标）
    ///   - grabOffset: 鼠标按下点在标签内的位置（x 向右、y 向下，单位 pt）
    func detachTab(_ tabID: UUID, cursor: NSPoint, grabOffset: CGPoint,
                   sourceTabController source: TabState) {
        // 摘下标签；原窗口没标签了会自动补一个同目录的新标签（见 TabState.detachTab）
        guard let tab = source.detachTab(tabID) else { return }

        let wc = FolderWindowController(detachedTab: tab)
        windows.append(wc)
        source.save()

        guard let window = wc.window else { return }
        window.setFrameOrigin(WindowPlacement.origin(size: window.frame.size,
                                                     cursor: cursor,
                                                     grabOffset: grabOffset))
        wc.show()
    }
}

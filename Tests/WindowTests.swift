import AppKit
import SwiftUI
import PDFKit
import AVKit

// MARK: - 窗口与标签：标签页状态、面板显隐、拖出成窗口、Dock 菜单、窗口宽度

extension SelfTests {
    /// testTabState
    func testTabState() {
        print("\n=== 8. 标签页状态 ===")
        let t1 = FolderTab(directory: tmp)
        let t2 = FolderTab(directory: fm.homeDirectoryForCurrentUser)
        let state = TabState(tabs: [t1, t2], selectedIndex: 0)
        check("初始选中第一个", state.selectedTab?.id == t1.id)
        state.selectTab(t2.id)
        check("切换标签", state.selectedTabID == t2.id)
        let t3 = FolderTab(directory: tmp)
        state.addTab(at: tmp)
        check("新增标签", state.tabs.count == 3)
        state.tabs = [t1, t2, t3]; state.selectedTabID = t1.id
        let taken = state.takeTab(t1.id)
        check("摘下标签", taken != nil && state.tabs.count == 2)
        check("摘下后自动选中其他", state.selectedTabID != nil)
        state.tabs = [t1, t2, t3]; state.selectedTabID = t2.id
        state.moveTab(t3.id, to: 0)
        check("调整顺序", state.tabs.first?.id == t3.id, "\(state.tabs.map { $0.title })")
    }

    /// testPanelVisibilityPrefs
    func testPanelVisibilityPrefs() {
        print("\n=== 8b. 左侧导航栏 / 右侧预览栏的显示状态持久化 ===")
        // 用临时配置文件，绝不碰用户真实的 ~/.FinderX/config.json
        let cfgURL = tmp.appendingPathComponent("cfg-\(UUID().uuidString).json")
        let store = Prefs(fileURL: cfgURL)
        let wprefs = WindowPrefs(prefs: store)
        // 新的初始默认值（用户要求）：隐藏文件不显示、导航栏显示、预览栏收起
        check("配置文件为空时：导航栏显示、预览栏收起",
              wprefs.showSidebar && !wprefs.showPreview)
        check("没有设置过时不会凭空写入键", !store.hasKey(WindowPrefs.Key.showSidebar))

        let s1 = TabState(tabs: [FolderTab(directory: tmp)], selectedIndex: 0, prefs: wprefs)
        check("新窗口初值来自配置", s1.showSidebar && !s1.showPreview)
        s1.toggleSidebar()
        s1.togglePreview()
        check("切换后内存状态已变", !s1.showSidebar && s1.showPreview)
        store.flush()
        check("切换后写进配置文件",
              store.hasKey(WindowPrefs.Key.showSidebar)
              && store.bool(WindowPrefs.Key.showSidebar, true) == false
              && store.bool(WindowPrefs.Key.showPreview, false) == true)
        check("配置文件是纯文本 JSON，内容可读",
              (try? String(contentsOf: cfgURL, encoding: .utf8))?.contains("showSidebar") == true)

        // 模拟"退出软件再打开"：重新读同一个文件
        let reopened = WindowPrefs(prefs: Prefs(fileURL: cfgURL))
        check("重新启动后读到的是切换后的状态", !reopened.showSidebar && reopened.showPreview)
        let s2 = TabState(tabs: [FolderTab(directory: tmp)], selectedIndex: 0, prefs: reopened)
        check("重启后新窗口沿用该状态", !s2.showSidebar && s2.showPreview)

        // 显示状态是全局的：一个窗口切换，其它窗口跟上，配置文件跟着更新
        s1.registerLive(); s2.registerLive()
        s2.togglePreview()
        check("一个窗口收起预览，另一个同步收起", !s1.showPreview && !s2.showPreview)
        check("同步后配置文件也更新", !reopened.showPreview)
        s1.unregisterLive(); s2.unregisterLive()
        check("注销后不残留在全局表里",
              !TabState.allLiveStates.contains { $0 === s1 }
              && !TabState.allLiveStates.contains { $0 === s2 })
    }

    /// testDetachTab
    func testDetachTab() {
        print("\n=== 12r. 拖出标签成独立窗口前的准备（摘下 + 原窗口补位） ===")
        do {
            let a = FolderTab(directory: tmp)
            let b = FolderTab(directory: fm.homeDirectoryForCurrentUser)
            let state = TabState(tabs: [a, b], selectedIndex: 0)
            state.selectTab(b.id)
            let detached = state.detachTab(b.id)
            check("摘下被拖的标签（多标签）", detached === b)
            check("多标签：原窗口剩下另一个标签", state.tabs.count == 1 && state.tabs.first === a)
            check("多标签：原窗口自动选中剩下的标签", state.selectedTabID == a.id)

            let solo = FolderTab(directory: tmp)
            let state2 = TabState(tabs: [solo], selectedIndex: 0)
            let detached2 = state2.detachTab(solo.id)
            check("只有一个标签也能摘下（之前直接不处理，怎么拖都没反应）", detached2 === solo)
            check("单标签：原窗口补了一个同目录的新标签，不会变空",
                  state2.tabs.count == 1 && state2.tabs.first !== solo
                  && state2.tabs.first?.currentDirectory.standardizedFileURL == tmp.standardizedFileURL
                  && state2.tabs.first?.viewMode == solo.viewMode, "\(state2.tabs.map { $0.title })")
            check("单标签：原窗口新标签已选中", state2.selectedTabID == state2.tabs.first?.id)
            let missing = state2.detachTab(UUID())
            check("摘不存在的标签返回 nil", missing == nil)
            check("单标签：新标签挂在原窗口上", state2.tabs.first?.owner === state2)
        }
    }

    /// testDockMenu
    func testDockMenu() {
        print("\n=== 14. Dock 图标右键菜单 ===")
        // Dock 菜单是系统向 NSApplicationDelegate 要的，这里直接问一遍。
        // 只构造 delegate、不启动应用，不会产生窗口或弹窗。
        let dockDelegate = AppDelegate()
        if let dockMenu = dockDelegate.applicationDockMenu(NSApplication.shared) {
            check("Dock 菜单非空", !dockMenu.items.isEmpty)
            check("第一项是「新建窗口」", dockMenu.items.first?.title == "新建窗口",
                  "\(dockMenu.items.map { $0.title })")
            check("菜单项动作是 newWindow",
                  dockMenu.items.first?.action == NSSelectorFromString("newWindow"),
                  "\(dockMenu.items.first.map { NSStringFromSelector($0.action ?? NSSelectorFromString("")) } ?? "nil")")
            check("菜单项有 target（否则会显示成灰色不可点）",
                  dockMenu.items.first?.target === dockDelegate)
        } else {
            check("Dock 菜单非空", false)
        }
    }

    /// testDefaultWindowWidth
    func testDefaultWindowWidth() {
        print("\n=== 15. 默认窗口宽度 = 一行 10 个图标 ===")
        // IconsView 的列数算法：cols = floor((内容宽 - 26) / cellWidth)，cellWidth = max(104, iconSize+24)
        // 这里用它反过来验证「按宽度算出来正好 10 列，且不浪费到 11 列」
        func cols(iconSize: CGFloat = 96, windowW: CGFloat,
                  sidebar: Bool, preview: Bool, previewW: CGFloat = 330) -> Int {
            let cell = max(104, iconSize + 24)
            var content = windowW
            if sidebar { content -= 211 }
            content -= preview ? (7 + previewW) : 27
            return Int(max(1, (content - 26)) / cell)
        }
        let wSidebarOnly = FolderWindowController.widthForColumns(
            10, iconSize: 96, showSidebar: true, showPreview: false, previewWidth: 330)
        check("侧栏显示、预览收起 → 正好 10 列",
              cols(windowW: wSidebarOnly, sidebar: true, preview: false) == 10,
              "窗口宽 \(Int(wSidebarOnly))")
        let wThree = FolderWindowController.widthForColumns(
            10, iconSize: 96, showSidebar: true, showPreview: true, previewWidth: 330)
        check("三栏都显示 → 正好 10 列",
              cols(windowW: wThree, sidebar: true, preview: true) == 10,
              "窗口宽 \(Int(wThree))")
        let wNoPanels = FolderWindowController.widthForColumns(
            10, iconSize: 96, showSidebar: false, showPreview: false, previewWidth: 330)
        check("两栏都收起 → 正好 10 列",
              cols(windowW: wNoPanels, sidebar: false, preview: false) == 10,
              "窗口宽 \(Int(wNoPanels))")
        check("宽度随预览栏宽度增长",
              FolderWindowController.widthForColumns(10, iconSize: 96, showSidebar: true,
                                                     showPreview: true, previewWidth: 520)
              - wThree == 190)
        check("不会小于窗口最小宽度", wNoPanels > FolderWindowController.minWindowWidth)
    }

    /// testCopyPathQuoting
    func testCopyPathQuoting() {
        print("\n=== 16. 拷贝路径（右键菜单带英文双引号）===")
        let spaced = tmp.appendingPathComponent("带 空格 的文件.txt")
        try? "x".write(to: spaced, atomically: true, encoding: .utf8)
        FileActions.copyPath([spaced], quoted: true)
        let quoted1 = NSPasteboard.general.string(forType: .string) ?? ""
        check("右键「拷贝路径」= 路径被英文双引号包住",
              quoted1 == "\"" + spaced.path + "\"",
              quoted1)
        FileActions.copyPath([spaced])
        let plain = NSPasteboard.general.string(forType: .string) ?? ""
        check("地址栏「复制路径」不加引号", plain == spaced.path, plain)
        let second = tmp.appendingPathComponent("b.txt")
        try? "y".write(to: second, atomically: true, encoding: .utf8)
        FileActions.copyPath([spaced, second], quoted: true)
        let multi = NSPasteboard.general.string(forType: .string) ?? ""
        check("多选：每行一个，各自带引号",
              multi == "\"" + spaced.path + "\"\n\"" + second.path + "\"",
              multi)
    }
}

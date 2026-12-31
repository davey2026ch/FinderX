import AppKit
import SwiftUI
import PDFKit

/// 可在无界面环境下运行的自动化自检（通过 `FinderX --ui-tests` 触发）。
///
/// 结构：这个类是「运行器 + 断言器」，具体用例按主题分散在同目录的
/// `CoreTests / PreviewTests / WindowTests / NavigationTests / ClipboardTests /
/// FocusTests / SelectionTests / DragDropTests` 里，每个方法对应输出里的一个分节
/// （`=== 1. 路径解析 ===` 这样）。
///
/// ⚠️ 用例之间有少量**顺序依赖**（先建测试目录，后面几节才验证收藏 / 预览），
/// 所以 `execute()` 里的调用顺序不能随便调整。
final class SelfTests {
    let fm = FileManager.default
    /// 所有用例共用的临时目录，跑完整体删掉
    let tmp: URL

    private(set) var passes = 0
    private(set) var failures: [String] = []

    init() {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("finderx-selftest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    /// 记一条断言结果
    func check(_ name: String, _ cond: Bool, _ detail: String = "") {
        if cond {
            passes += 1
            print("  ✅ \(name) \(detail)")
        } else {
            failures.append(name + " " + detail)
            print("  ❌ \(name) \(detail)")
        }
    }

    /// 入口：每次新建一个运行器，跑完打印汇总并返回退出码
    static func runAll() -> Int {
        SelfTests().execute()
    }

    func execute() -> Int {
        defer { try? fm.removeItem(at: tmp) }
        testPathParsing()
        testListingAndMetadata()
        testSorting()
        testTags()
        testFileOperations()
        testFavorites()
        testPreviewLoading()
        testTabState()
        testPanelVisibilityPrefs()
        testSupportDirectoryAndPrefs()
        testNavigationHistory()
        testSearchAndFilters()
        testSidebarHighlight()
        testPathResolutionRules()
        testPreviewKindCoverage()
        testQuickLookThumbnail()
        testFullDiskSearch()
        testPPTXParsing()
        testMismatchedExtension()
        testPreviewSubtitle()
        testSearchState()
        testRenameInteraction()
        testRenameBaseNameRange()
        testRenameSelectsBaseNameInRealField()
        testCutCopyPaste()
        testWindowsStyleCut()
        testClipboardOverwrite()
        testAffectedSourceDirs()
        testCutPasteReturnToSource()
        testKeyboardPaste()
        testPendingCutInvalidation()
        testFinderPastedAway()
        testAddressBarFocus()
        testDetachTab()
        testSelectionModes()
        testActionTargetsGroup()
        testDragMoveIntoFolder()
        testDragBatchSignature()
        testCrossWindowRefresh()
        testDropOnTabHeader()
        testDropOnTabHeaderProvider()
        testTabWatching()
        testDropOnContentArea()
        testDropHitTesting()
        testBulkDrag()
        testClearSelection()
        testDragReadNoDeadlock()
        testNativeDragPayload()
        testNativeDragExternalFiles()
        testMarqueeCleanup()
        testDockMenu()
        testDefaultWindowWidth()
        testCopyPathQuoting()
        testZoomableScrolling()
        testSinglePreviewRenders()
        testFolderPreviewSortOrder()
        testAudioPreviewSwitchingFile()
        testCompress()
        testScratchDiscipline()
        testOpenAction()
        testUndo()
        testUpdateBasics()
        testFavoritesBarZone()
        testDragPasteboardPaths()
        testRefresh()
        testTerminalCommand()
        testListMarquee()
        testMarqueeHitRegions()
        testMarqueeInRealWindow()
        testMarqueeGeometryStaysAligned()
        testIconCellHugsContent()
        testDragRegionsLive()
        testRenameFieldNoDrag()
        testBulkDragInRealViews()
        testViewOptionsMenuState()
        testApplicationsMergeRules()
        testApplicationsListingHasSystemApps()
        testThumbnailKindDetection()
        testImageThumbnail()
        testVideoThumbnail()
        testIconCellDrawsThumbnail()
        testModifierClickSelection()
        testTabContentStaysVisible()
        testPasteAcrossTabs()
        testIconZoomByScroll()
        testEncryptedArchive()
        testDisplayedCacheInvalidation()
        testNewTextFileFromBlankMenu()
        testExternalVolumesInSidebar()
        testNetworkLocation()
        testRecentsPrivacy()
        testTransferProgressAndRefresh()

        print("\n----------------------------------------")
        print("通过 \(passes) 项，失败 \(failures.count) 项")
        if !failures.isEmpty {
            print("失败项：")
            for f in failures { print("  - \(f)") }
        }
        return failures.isEmpty ? 0 : 1
    }

    // MARK: - 共用测试数据

    /// 第 2 节创建的测试子文件夹（第 6 节收藏夹会用到）
    var sub: URL { tmp.appendingPathComponent("TestFolder") }
    /// 第 2 节创建的测试文本文件（第 4 节写标签、第 7 节做文本预览）
    var tagFile: URL { tmp.appendingPathComponent("a.txt") }

    // MARK: - 工具

    /// 构造一个 ⌘+字母 的按键事件（模拟用户在内容区按下快捷键）
    func cmdKey(_ ch: String, keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                         timestamp: 0, windowNumber: 0, context: nil,
                         characters: ch, charactersIgnoringModifiers: ch,
                         isARepeat: false, keyCode: keyCode)!
    }

    /// 让主线程转 RunLoop 指定时长（异步加载 / 界面刷新要主线程空闲才跑得起来）
    func pump(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    /// 自检运行在主队列上，不能阻塞等待信号量，否则异步回调永远排不上队。
    /// 这里转一次 RunLoop，让排队的回调有机会执行。
    func waitMainQueue() {
        for _ in 0..<10 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
    }

    /// 等待标签页的异步加载完成。
    /// 自检跑在主队列上，必须让出主线程，加载回调才能被派发执行；
    /// 但加载结束后还要留一点时间让 SwiftUI 完成一次刷新。
    func waitForLoad(_ tab: FolderTab, minWait: TimeInterval = 0.6, timeout: TimeInterval = 4) {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
            let elapsed = Date().timeIntervalSince(start)
            if !tab.items.isEmpty && !tab.isLoading && elapsed >= minWait { return }
        }
    }

    /// SwiftUI `.global` 坐标（本项目里是内容坐标、左上原点）→ 窗口坐标（左下原点）。
    /// 用探针里**同一块区域**的两个矩形换算，不写死任何公式。
    func windowPoint(fromGlobal g: CGPoint) -> NSPoint {
        let area = MarqueeProbe.viewFrame, wr = MarqueeProbe.viewWindowRect
        guard area.width > 1, wr.width > 1 else { return NSPoint(x: g.x, y: g.y) }
        return NSPoint(x: wr.minX + (g.x - area.minX), y: wr.minY + (area.maxY - g.y))
    }

    /// 构造一条鼠标事件（窗口坐标，左下原点）
    func mouseEvent(_ type: NSEvent.EventType, at windowPoint: NSPoint,
                    in win: NSWindow,
                    flags: NSEvent.ModifierFlags = [],
                    clickCount: Int = 1) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: windowPoint, modifierFlags: flags,
                           timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: win.windowNumber, context: nil,
                           eventNumber: 0, clickCount: clickCount,
                           pressure: type == .leftMouseUp ? 0 : 1)
    }

    /// 往 DragTrigger 里喂一条鼠标事件（走真实状态机，只是绕过窗口服务器的投递）
    func feedMouse(_ type: NSEvent.EventType, at windowPoint: NSPoint, in win: NSWindow) {
        guard let e = mouseEvent(type, at: windowPoint, in: win) else {
            check("能构造鼠标事件", false)
            return
        }
        DragTrigger.shared.handleForTest(e)
    }

    /// 排障用：把真实窗口的内容离屏画成 PNG。
    ///
    /// 本机被远程桌面覆盖窗挡着、`CGWindowListCreateImage` 也拿不到画面，
    /// 所以"界面上到底长什么样"只能靠这个：`cacheDisplay` 直接问视图自己要像素，
    /// 不受窗口遮挡影响。设 `FX_RENDER_OUT=<path>` 才会真的写文件。
    func dumpRender(_ win: NSWindow, to path: String?) {
        guard let path, !path.isEmpty else { return }
        guard let view = win.contentView, view.bounds.width > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            check("能离屏渲染窗口内容", false)
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            check("渲染图能编码成 PNG", false)
            return
        }
        try? data.write(to: URL(fileURLWithPath: path))
        print("  📷 渲染图已存: \(path)")
    }

    func writePNG(to url: URL) {        let size = NSSize(width: 40, height: 30)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.systemTeal.setFill()
        NSRect(origin: .zero, size: size).fill()
        img.unlockFocus()
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }
}

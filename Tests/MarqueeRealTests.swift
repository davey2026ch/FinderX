import AppKit
import SwiftUI

// MARK: - 框选：真实窗口 + 真实事件处理路径
//
// 之前的框选用例都是"构造坐标 + 直接调状态机"，只能证明算法自洽，
// 证明不了真实窗口里的坐标换算、命中区大小、窗口归属判断是否成立。
// 这一组用例开一个**真的窗口**（和用户看到的一样：标题栏、三栏、真实布局），
// 拿到视图真正上报的几何，然后把 NSEvent 直接喂给控制器的处理函数 ——
// 除了"事件从窗口服务器进来"这一跳（本机被远程桌面覆盖窗挡着，没法验），
// 其余每一行代码都会走到。
extension SelfTests {
    private func makeMouseEvent(_ type: NSEvent.EventType, globalPoint g: CGPoint,
                                window: NSWindow) -> NSEvent? {
        let h = window.contentView?.bounds.height ?? window.frame.height
        return NSEvent.mouseEvent(
            with: type,
            location: CGPoint(x: g.x, y: h - g.y),   // 窗口坐标：左下原点
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        )
    }

    /// 用一条完整的手势（按下 → 拖动 → 抬起）走控制器的真实处理路径
    private func performDrag(_ controller: MarqueeController, window: NSWindow,
                             from: CGPoint, to: CGPoint) {
        guard let down = makeMouseEvent(.leftMouseDown, globalPoint: from, window: window) else {
            check("能构造鼠标事件", false)
            return
        }
        controller.handleForTest(down)
        for i in 1...4 {
            let t = CGFloat(i) / 4
            let p = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            if let e = makeMouseEvent(.leftMouseDragged, globalPoint: p, window: window) {
                controller.handleForTest(e)
            }
        }
        if let up = makeMouseEvent(.leftMouseUp, globalPoint: to, window: window) {
            controller.handleForTest(up)
        }
    }

    /// testMarqueeInRealWindow
    func testMarqueeInRealWindow() {
        print("\n=== 29. 真实窗口里的框选（图标 / 列表） ===")

        let dir = tmp.appendingPathComponent("real-marquee")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...6 {
            try? "x".write(to: dir.appendingPathComponent("m\(i).txt"),
                           atomically: true, encoding: .utf8)
        }

        for mode in [ViewMode.icons, ViewMode.list] {
            MarqueeProbe.enabled = true
            MarqueeProbe.reset()
            defer { MarqueeProbe.enabled = false }

            let wc = FolderWindowController(paths: [dir], selectedIndex: 0)
            guard let win = wc.window else {
                check("能创建真实窗口", false)
                continue
            }
            let tab = wc.state.tabs[0]
            tab.viewMode = mode
            win.orderFront(nil)
            pump(1.2)
            waitForLoad(tab)

            let label = mode == .icons ? "图标" : "列表"
            let area = MarqueeProbe.viewFrame
            let windowRect = MarqueeProbe.viewWindowRect
            let hits = MarqueeProbe.hitRects
            let frames = MarqueeProbe.itemFrames.values.sorted { $0.minY < $1.minY }

            check("[\(label)] 上报了文件区", area.width > 100 && windowRect.width > 100,
                  "global=\(area) window=\(windowRect)")
            check("[\(label)] 上报了 6 个格子", frames.count == 6, "\(frames.count)")
            check("[\(label)] 每项都上报了可交互区（图标 + 名字）", hits.count >= 6, "\(hits.count) 个")

            guard let controller = MarqueeProbe.controller(for: win) else {
                check("[\(label)] 拿到文件视图的框选控制器", false)
                win.orderOut(nil)
                continue
            }

            // 两套坐标必须能互相换算回去（换算错了，后面全错）
            let probeGlobal = CGPoint(x: area.midX, y: area.midY)
            let h = win.contentView?.bounds.height ?? win.frame.height
            let back = controller.globalPoint(fromWindow: CGPoint(x: probeGlobal.x, y: h - probeGlobal.y),
                                              in: win)
            check("[\(label)] 窗口坐标↔视图坐标换算自洽",
                  abs(back.x - probeGlobal.x) < 1 && abs(back.y - probeGlobal.y) < 1,
                  "\(probeGlobal) → \(back)")

            guard let firstHit = hits.first else {
                win.orderOut(nil)
                continue
            }

            // ---- 1. 按在图标/名字上：这是"拖文件"，不该起框 ----
            tab.clearSelection()
            let onItem = CGPoint(x: firstHit.midX, y: firstHit.midY)
            performDrag(controller, window: win, from: onItem,
                        to: CGPoint(x: onItem.x, y: onItem.y + 60))
            check("[\(label)] 按在图标/名字上拖 → 不起框", tab.selectedURLs.isEmpty,
                  "选中 \(tab.selectedURLs.count) 项")

            // ---- 2. 紧贴文件边缘 6pt 的空白：必须能起框 ----
            tab.clearSelection()
            let beside = CGPoint(x: firstHit.maxX + 6, y: firstHit.midY - 10)
            let across: CGPoint = mode == .icons
                ? CGPoint(x: firstHit.minX + 2, y: firstHit.midY + 10)
                : CGPoint(x: firstHit.maxX + 6, y: firstHit.minY + 2)
            performDrag(controller, window: win, from: beside, to: across)
            check("[\(label)] 紧贴文件边缘 6pt 起拖 → 能起框", !tab.selectedURLs.isEmpty,
                  "选中 \(tab.selectedURLs.count) 项")

            // ---- 2b. 最后一行下方的大片空白（用户截图指的位置）----
            tab.clearSelection()
            var allCells = frames[0]
            for f in frames { allCells = allCells.union(f) }
            let belowLastRow = CGPoint(x: allCells.midX,
                                       y: min(allCells.maxY + 30, area.maxY - 6))
            performDrag(controller, window: win, from: belowLastRow,
                        to: CGPoint(x: belowLastRow.x, y: allCells.maxY - 30))
            check("[\(label)] 最后一行下方的空白 → 能起框", !tab.selectedURLs.isEmpty,
                  "起点 y=\(Int(belowLastRow.y)) 选中 \(tab.selectedURLs.count) 项")

            // ---- 3. 从整片空白框过若干项 ----
            tab.clearSelection()
            guard frames.count >= 2 else {
                win.orderOut(nil)
                continue
            }
            let start: CGPoint
            let end: CGPoint
            if mode == .icons {
                // 图标模式：所有格子在同一行，从整行的右下空白框到左上角
                var union = frames[0]
                for f in frames.dropFirst() { union = union.union(f) }
                start = CGPoint(x: union.maxX - 2, y: union.maxY + 10)
                end = CGPoint(x: union.minX + 2, y: union.minY + 2)
            } else {
                // 列表模式：第二行下方空白 → 第一行顶部，竖着框过两行
                start = CGPoint(x: frames[1].midX + 200, y: frames[1].maxY + 4)
                end = CGPoint(x: frames[1].midX + 200, y: frames[0].minY + 2)
            }
            performDrag(controller, window: win, from: start, to: end)
            let boxed = tab.selectedURLs.count
            check("[\(label)] 从空白框过若干项 → 选中多个", boxed >= 2, "选中 \(boxed) 项")

            win.orderOut(nil)
        }
    }

    /// testMarqueeGeometryStaysAligned
    func testMarqueeGeometryStaysAligned() {
        print("\n=== 29b. 滚动后命中区仍与图标对齐 ===")
        let dir = tmp.appendingPathComponent("scroll-align")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...60 {
            try? "x".write(to: dir.appendingPathComponent("s\(i).txt"),
                           atomically: true, encoding: .utf8)
        }

        MarqueeProbe.enabled = true
        MarqueeProbe.reset()
        defer { MarqueeProbe.enabled = false }

        let wc = FolderWindowController(paths: [dir], selectedIndex: 0)
        guard let win = wc.window else { check("能创建真实窗口", false); return }
        let tab = wc.state.tabs[0]
        tab.viewMode = .icons
        win.orderFront(nil)
        pump(1.2)
        waitForLoad(tab)

        /// 每个"可交互区"都应该落在某个格子里（否则框选判定和图标对不上）
        func misalignedHits() -> Int {
            let cells = Array(MarqueeProbe.itemFrames.values)
            return MarqueeProbe.hitRects.filter { hit in
                let c = CGPoint(x: hit.midX, y: hit.midY)
                return !cells.contains { $0.insetBy(dx: -2, dy: -2).contains(c) }
            }.count
        }

        check("滚动前：命中区都落在格子里", misalignedHits() == 0,
              "错位 \(misalignedHits()) 个 / 共 \(MarqueeProbe.hitRects.count)")

        // 往下滚：找**文件区**那个滚动视图（不是预览栏的横向滚动条）
        var all: [NSScrollView] = []
        func collect(_ v: NSView) {
            if let sv = v as? NSScrollView, sv.documentView != nil { all.append(sv) }
            for sub in v.subviews { collect(sub) }
        }
        collect(win.contentView ?? NSView())
        let area = MarqueeProbe.viewFrame
        let screenArea = win.convertFromScreen(NSRect(x: area.minX, y: area.minY, width: area.width, height: area.height))
        guard let sv = all.filter({ $0.convert($0.bounds, to: nil).intersects(screenArea) })
                         .max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) else {
            check("能找到文件区的滚动视图", false); win.orderOut(nil); return
        }
        let maxY = max(0, (sv.documentView?.frame.height ?? 0) - sv.contentView.bounds.height)
        sv.contentView.scroll(to: NSPoint(x: 0, y: min(300, maxY)))
        sv.reflectScrolledClipView(sv.contentView)
        pump(0.5)

        check("滚动后：命中区仍然跟着图标走", misalignedHits() == 0,
              "错位 \(misalignedHits()) 个 / 共 \(MarqueeProbe.hitRects.count)，滚动量=\(Int(sv.contentView.bounds.origin.y))")

        // 滚动后仍然能从空白处起框
        tab.clearSelection()
        if let controller = MarqueeProbe.controller(for: win) {
            let cells = Array(MarqueeProbe.itemFrames.values).sorted { $0.minY < $1.minY }
            if let last = cells.last, let first = cells.first {
                var union = first
                for f in cells { union = union.union(f) }
                let start = CGPoint(x: union.midX, y: min(union.maxY + 10, MarqueeProbe.viewFrame.maxY - 4))
                let end = CGPoint(x: union.minX + 2, y: union.minY + 2)
                performDrag(controller, window: win, from: start, to: end)
                check("滚动后从空白拖动仍能起框", !tab.selectedURLs.isEmpty,
                      "选中 \(tab.selectedURLs.count) 项（格子 \(cells.count) 个）")
                _ = last
            }
        } else {
            check("拿到框选控制器", false)
        }

        win.orderOut(nil)
    }

    /// testViewOptionsMenuState
    func testViewOptionsMenuState() {
        print("\n=== 30. 视图选项 / 排序菜单的勾选状态 ===")
        // 菜单里的勾由 Picker 的 selection 决定，selection 来自 FolderTab.viewMode。
        // 之前菜单写在只观察 TabState 的视图里，viewMode 变了菜单不重建 ——
        // 界面已经是列表，勾还停在图标。
        let dir = tmp.appendingPathComponent("vmenu")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tab = FolderTab(directory: dir)
        waitForLoad(tab)

        let binding = ViewOptionsMenu.viewModeBinding(for: tab)

        tab.viewMode = .list
        check("菜单读到的是当前模式（列表）", binding.wrappedValue == .list,
              "\(binding.wrappedValue)")
        check("菜单图标跟着模式变（列表）",
              ViewOptionsMenu.symbolName(for: tab.viewMode) == "list.bullet",
              ViewOptionsMenu.symbolName(for: tab.viewMode))

        binding.wrappedValue = .icons
        check("通过菜单切回图标，标签页跟着变", tab.viewMode == .icons, "\(tab.viewMode)")
        check("菜单选择被记住（下次启动沿用）",
              Prefs.shared.string("viewMode") == ViewMode.icons.rawValue,
              Prefs.shared.string("viewMode") ?? "nil")

        tab.viewMode = .list
        check("切回列表后菜单图标也变", ViewOptionsMenu.symbolName(for: tab.viewMode) == "list.bullet")
        check("两种模式的菜单文字", ViewOptionsMenu.label(for: .icons) == "图标"
              && ViewOptionsMenu.label(for: .list) == "列表")

        // 排序菜单同样的坑：sortKey 也是 FolderTab 上的 @Published
        let sortBinding = SortOptionsMenu.sortKeyBinding(for: tab)
        sortBinding.wrappedValue = .size
        check("排序菜单能改到标签页", tab.sortKey == .size, "\(tab.sortKey)")
        check("排序菜单读到当前排序", sortBinding.wrappedValue == .size)
    }
}

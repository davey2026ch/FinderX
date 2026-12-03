import AppKit
import SwiftUI
import PDFKit
import AVKit

// MARK: - 选择：全选 / Shift 连选 / 框选 / 右键作用于整组 / 取消选中

extension SelfTests {
    /// testSelectionModes
    func testSelectionModes() {
        print("\n=== 12t. 复选：全选 / Shift 连选 / 框选 ===")
        do {
            let t = FolderTab(directory: tmp)
            t.reload(force: true)
            waitForLoad(t)
            let names = t.displayed.map { $0.name }
            let ordered = t.displayed.map { $0.url }
            t.selectAll()
            check("全选选中全部项", t.selectedURLs.count == ordered.count,
                  "\(t.selectedURLs.count)/\(ordered.count)")

            // 普通点第 1 个 → 锚点落在第 1 个；Shift 点最后 1 个 → 整段全选
            if ordered.count >= 3 {
                t.clickSelect(ordered[0], command: false)
                check("单击锚点正确", t.selectionAnchor == ordered[0])
                t.shiftSelect(to: ordered[ordered.count - 1])
                check("Shift 选首尾 = 全部", t.selectedURLs.count == ordered.count,
                      "\(t.selectedURLs.count)/\(ordered.count)")

                // Shift 选中间一段
                t.clickSelect(ordered[1], command: false)
                t.shiftSelect(to: ordered[ordered.count - 2])
                let expect = Set(ordered[1...(ordered.count - 2)])
                check("Shift 选中间段", t.selectedURLs == expect,
                      "got \(t.selectedURLs.count) expect \(expect.count)")

                // ⌘ 点逐个增减，且锚点跟着更新
                t.selectedURLs = []
                t.clickSelect(ordered[0], command: true)
                t.clickSelect(ordered[2], command: true)
                check("⌘ 点两个", t.selectedURLs == Set([ordered[0], ordered[2]]))
                check("⌘ 点后锚点是最后点的", t.selectionAnchor == ordered[2])
            } else {
                check("测试目录有至少 3 项", false, "\(names)")
            }

            // 框选：构造每个单元格的位置，矩形只覆盖第 1 项
            var frames: [URL: CGRect] = [:]
            for (i, u) in ordered.enumerated() {
                frames[u] = CGRect(x: 0, y: CGFloat(i * 30), width: 100, height: 26)
            }
            if let first = ordered.first, let frame = frames[first] {
                t.select(in: frame, frames: frames, additive: false)
                check("框选只命中矩形内的项", t.selectedURLs == [first],
                      "got \(t.selectedURLs.count)")
                // 框选矩形覆盖前两项
                let two = CGRect(x: 0, y: 0, width: 100, height: 56)
                t.select(in: two, frames: frames, additive: false)
                check("框选覆盖前两项", t.selectedURLs == Set(ordered.prefix(2)),
                      "got \(t.selectedURLs.count)")
                // Shift 框选：保留已有选中再叠加
                if ordered.count > 2 {
                    t.select(in: frames[ordered[2]]!, frames: frames, additive: true)
                    check("Shift 框选保留已选中", t.selectedURLs.contains(ordered[0]) && t.selectedURLs.contains(ordered[2]))
                }
            } else {
                check("框选测试有坐标数据", false)
            }
        }
    }

    /// testActionTargetsGroup
    func testActionTargetsGroup() {
        print("\n=== 12n. 右键作用于「整组选中项」而不是被点的那一个 ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-batch-cut-\(UUID().uuidString)")
            let src = base.appendingPathComponent("src")
            let dst = base.appendingPathComponent("dst")
            try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
            for i in 1...4 {
                try? "x".write(to: src.appendingPathComponent("f\(i).txt"), atomically: true, encoding: .utf8)
            }
            let t = FolderTab(directory: src)
            waitForLoad(t)
            let ordered = t.displayed.map { $0.url }
            if ordered.count != 4 {
                check("整组剪切测试有 4 个文件", false, "got \(ordered.count)")
            } else {

            // 框选前三项（模拟用户框选），然后对着其中第二项"右键"
            t.selectedURLs = Set(ordered.prefix(3))
            let rightClicked = t.displayed.first { $0.url == ordered[1] }!
            let targets = t.actionTargets(for: rightClicked)
            check("右键已选中的项 → 作用于整组 3 项", targets.count == 3, "got \(targets.count)")
            check("整组包含被右键的那一项", targets.contains(ordered[1]))

            // 真正执行剪切，然后检查三个都变灰
            FileActions.cutFileURLs(targets)
            let greyed = ordered.prefix(3).filter { FileActions.isPendingCut($0) }
            check("框选 3 项剪切后 3 项都置灰", greyed.count == 3, "got \(greyed.count)")
            check("未被选中的第 4 项不置灰", !FileActions.isPendingCut(ordered[3]))

            // 粘贴到目标目录：三个都应该被搬过去
            FileActions.paste(into: dst, copy: false)
            let moved = (1...3).filter {
                FileManager.default.fileExists(atPath: dst.appendingPathComponent("f\($0).txt").path)
            }
            check("粘贴后 3 个文件都移动到目标目录", moved.count == 3, "got \(moved.count)")
            let left = (1...3).filter {
                FileManager.default.fileExists(atPath: src.appendingPathComponent("f\($0).txt").path)
            }
            check("粘贴后源目录不再有这 3 个文件", left.isEmpty, "还剩 \(left)")
            check("没被选中的第 4 个文件仍在源目录",
                  FileManager.default.fileExists(atPath: src.appendingPathComponent("f4.txt").path))

            // 右键一个「没被选中」的项 → 只作用于它自己
            t.selectedURLs = [ordered[0]]
            let other = t.displayed.first { $0.url == ordered[3] }!
            let single = t.actionTargets(for: other)
            check("右键未选中的项 → 只作用于它自己", single == [ordered[3]], "got \(single.count)")

            // ⚠️ 关键回归测试：actionTargets 必须是**纯读**的。
            // 它会被 SwiftUI 的 contextMenu 构造过程反复调用（每个格子一次、每帧一次），
            // 一旦在里面写 @Published 就会无限重绘把整个应用卡死（2026-12-03 真实事故）。
            t.selectedURLs = [ordered[0]]
            _ = t.actionTargets(for: other)
            check("读 actionTargets 不会改动选中状态（防渲染期写状态卡死）",
                  t.selectedURLs == [ordered[0]], "got \(t.selectedURLs.count)")

            // 连调 50 次也不能变（模拟 SwiftUI 反复构造菜单）
            for _ in 0..<50 { _ = t.actionTargets(for: other) }
            check("反复读 actionTargets 50 次仍不改选中状态",
                  t.selectedURLs == [ordered[0]], "got \(t.selectedURLs.count)")

            // 真正的用户操作（开始拖动）才允许对齐选中
            t.syncSelectionForAction(other)
            check("syncSelectionForAction 会把没选中的项设为唯一选中",
                  t.selectedURLs == [ordered[3]])

            FileActions.clearCutState()
            try? FileManager.default.removeItem(at: base)
            }
        }
    }

    /// testClearSelection
    func testClearSelection() {
        print("\n=== 12x. 取消选中要干净（含选择锚点） ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-clear-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            for i in 1...5 {
                try? "x".write(to: base.appendingPathComponent("k\(i).txt"), atomically: true, encoding: .utf8)
            }
            let t = FolderTab(directory: base)
            waitForLoad(t)
            let all = t.displayed.map { $0.url }
            if all.count == 5 {
                // 先选一批，并让锚点有值
                t.selectedURLs = Set(all.prefix(3))
                t.selectionAnchor = all[1]
                t.clearSelection()
                check("取消选中后没有选中项", t.selectedURLs.isEmpty, "got \(t.selectedURLs.count)")
                check("取消选中后选择锚点也清空（否则 Shift 点会连选一大片）",
                      t.selectionAnchor == nil)

                // 空集合时重复调用不应出问题
                t.clearSelection()
                check("重复取消选中不出错", t.selectedURLs.isEmpty)

                // 取消后 Shift 点一下，应只选中这一项（锚点已清）
                t.shiftSelect(to: all[3])
                check("取消选中后 Shift 点只选一项（不连选）",
                      t.selectedURLs == [all[3]], "got \(t.selectedURLs.count)")
            } else {
                check("取消选中测试有 5 个文件", false, "got \(all.count)")
            }
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testMarqueeCleanup
    func testMarqueeCleanup() {
        print("\n=== 12aa. 框选结束后不能残留框线 ===")
        do {
            // 用户反馈：同一窗口内框选时，有概率留下一个蓝色矩形框不消失。
            // 根因是抬起事件可能被吞（itemFrames 短暂为空 / 鼠标在窗口外松开等），
            // rect 没被清掉。
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-marquee-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            for i in 1...4 {
                try? "x".write(to: base.appendingPathComponent("m\(i).txt"), atomically: true, encoding: .utf8)
            }
            let t = FolderTab(directory: base)
            waitForLoad(t)
            let urls = t.displayed.map { $0.url }
            if urls.count == 4 {
                let frames: [URL: CGRect] = Dictionary(uniqueKeysWithValues:
                    urls.enumerated().map { ($0.element, CGRect(x: CGFloat($0.offset * 100), y: 0, width: 90, height: 80)) })
                let m = MarqueeController()
                m.attach(t)
                m.update(itemFrames: frames, viewOrigin: .zero,
                         area: CGRect(x: 0, y: 0, width: 500, height: 600))

                // 模拟：按下（空白处）→ 拖动 → 抬起丢失
                m.simulateForTest(.down, at: CGPoint(x: 250, y: 300))
                m.simulateForTest(.dragged, at: CGPoint(x: 400, y: 380))
                check("框选过程中会画出矩形框", m.rect != nil)

                // 抬起事件正常送达 → 必须清掉
                m.simulateForTest(.up, at: CGPoint(x: 400, y: 380))
                check("抬起后框线立即消失", m.rect == nil)

                // 再模拟一次，这次不给抬起事件，靠兜底清理
                m.simulateForTest(.down, at: CGPoint(x: 250, y: 300))
                m.simulateForTest(.dragged, at: CGPoint(x: 420, y: 400))
                check("第二次框选又出现框线", m.rect != nil)
                m.forceCleanupForTest()
                check("抬起事件丢失时，兜底清理也能收掉框线", m.rect == nil)

                m.uninstall()
            } else {
                check("框选残留测试有 4 个文件", false, "got \(urls.count)")
            }
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testListMarquee
    func testListMarquee() {
        print("\n=== 22. 列表视图里拖文件不该被当成框选（兜底路径） ===")
        // 这一节测的是"视图还没上报可交互区"时的兜底规则：
        // 列表行只有 26pt 高，按在行上按拖文件处理，不能起框选。
        // 真实界面走的是 ItemHitRectsKey 上报的精确区域（见 25 节）。
        let rowA = tmp.appendingPathComponent("行A.txt")
        let rowB = tmp.appendingPathComponent("行B.txt")
        try? "a".write(to: rowA, atomically: true, encoding: .utf8)
        try? "b".write(to: rowB, atomically: true, encoding: .utf8)
        let listMarquee = MarqueeController()
        listMarquee.update(itemFrames: [
            rowA: CGRect(x: 0, y: 100, width: 600, height: 26),
            rowB: CGRect(x: 0, y: 126, width: 600, height: 26),
        ], viewOrigin: .zero, area: CGRect(x: 0, y: 0, width: 600, height: 500))
        listMarquee.simulateForTest(.down, at: CGPoint(x: 300, y: 113))
        listMarquee.simulateForTest(.dragged, at: CGPoint(x: 320, y: 140))
        check("按在列表行上不会起框选", listMarquee.rect == nil)
        listMarquee.simulateForTest(.up, at: CGPoint(x: 320, y: 140))

        // 图标格 120×138：格子中间的缝隙仍可起框（保持原行为）
        let iconMarquee = MarqueeController()
        iconMarquee.update(itemFrames: [
            rowA: CGRect(x: 0, y: 0, width: 120, height: 138),
        ], viewOrigin: .zero, area: CGRect(x: 0, y: 0, width: 600, height: 500))
        iconMarquee.simulateForTest(.down, at: CGPoint(x: 200, y: 300))   // 空白处
        iconMarquee.simulateForTest(.dragged, at: CGPoint(x: 300, y: 400))
        check("图标视图的空白处仍可起框选", iconMarquee.rect != nil)
        iconMarquee.simulateForTest(.up, at: CGPoint(x: 300, y: 400))
    }

    /// testMarqueeHitRegions
    func testMarqueeHitRegions() {
        print("\n=== 25. 框选取点：可拖动区不抢框，其余空白都能起框 ===")
        // 用户反馈：「鼠标要离文件很远才能框选，稍稍靠近就框不住」。
        // 根因是"判定按在文件上"的区域和"真正可拖动"的区域错开了十几像素：
        // 落在那条缝里时框选和拖拽同时启动，拖拽一接管，框选就断。
        // 现在两者用同一份几何（ItemHitRectsKey），这里直接验证边界。
        let dir = tmp.appendingPathComponent("marquee-hit")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...4 {
            try? "x".write(to: dir.appendingPathComponent("m\(i).txt"), atomically: true, encoding: .utf8)
        }
        let t = FolderTab(directory: dir)
        waitForLoad(t)
        let urls = t.displayed.map { $0.url }
        guard urls.count == 4 else {
            check("框选取点测试有 4 个文件", false, "got \(urls.count)")
            return
        }

        // ---- 图标视图：格子 120×138，可拖区 = 图标（82×75）+ 文件名（96×32） ----
        var iconFrames: [URL: CGRect] = [:]
        for (i, u) in urls.enumerated() {
            iconFrames[u] = CGRect(x: CGFloat(i % 2) * 120, y: CGFloat(i / 2) * 138,
                                   width: 120, height: 138)
        }
        var iconHits: [CGRect] = []
        for cell in iconFrames.values {
            iconHits.append(CGRect(x: cell.midX - 41, y: cell.minY + 6, width: 82, height: 75))
            iconHits.append(CGRect(x: cell.minX + 12, y: cell.minY + 85, width: 96, height: 32))
        }
        let m = MarqueeController()
        m.attach(t)
        let area = CGRect(x: 0, y: 0, width: 700, height: 500)
        m.update(itemFrames: iconFrames, hitRects: iconHits, viewOrigin: .zero, area: area)

        func dragStarts(from p: CGPoint) -> Bool {
            m.simulateForTest(.down, at: p)
            m.simulateForTest(.dragged, at: CGPoint(x: p.x + 30, y: p.y + 30))
            let started = m.rect != nil
            m.simulateForTest(.up, at: CGPoint(x: p.x + 30, y: p.y + 30))
            return started
        }

        check("按在图标正中 → 不起框（这是拖文件）", !dragStarts(from: CGPoint(x: 60, y: 40)))
        check("按在文件名上 → 不起框", !dragStarts(from: CGPoint(x: 60, y: 100)))
        // 图标右边缘外 5pt：以前这条缝里框选和拖拽会同时启动，现在必须稳定起框
        check("紧贴图标右侧（5pt 外）→ 能起框", dragStarts(from: CGPoint(x: 106, y: 40)))
        check("图标上方 3pt → 能起框", dragStarts(from: CGPoint(x: 60, y: 3)))
        check("两列之间的空白 → 能起框", dragStarts(from: CGPoint(x: 118, y: 70)))

        // 用户截图里的那个位置：最后一行图标**下方、仍属于该格子的留白**。
        // 格子 120×138，但「图标 + 文件名」只到 128 高 —— 最后那段留白老逻辑当成"按在文件上"，
        // 于是这块看着最空的地方反而起不了框。
        let cell0 = CGRect(x: 0, y: 0, width: 120, height: 138)
        m.update(itemFrames: [urls[0]: cell0],
                 hitRects: [CGRect(x: 18, y: 6, width: 82, height: 74),
                            CGRect(x: 5, y: 84, width: 110, height: 30)],
                 viewOrigin: .zero, area: area)
        check("按在名字下方的格子留白 → 能起框（用户截图的位置）",
              dragStarts(from: CGPoint(x: 60, y: 133)))
        check("按在名字上 → 仍然不起框", !dragStarts(from: CGPoint(x: 60, y: 100)))

        // ---- 列表视图：行 600×26，可交互区只有左侧「图标 + 名字」 ----
        var rowFrames: [URL: CGRect] = [:]
        for (i, u) in urls.enumerated() {
            rowFrames[u] = CGRect(x: 0, y: CGFloat(i) * 26, width: 600, height: 26)
        }
        let rowHits: [CGRect] = rowFrames.values.map {
            CGRect(x: $0.minX + 8, y: $0.minY + 3, width: 160, height: 20)
        }
        m.update(itemFrames: rowFrames, hitRects: rowHits, viewOrigin: .zero, area: area)

        check("按在行的文件名上 → 不起框", !dragStarts(from: CGPoint(x: 80, y: 13)))
        // 同一行的右侧（日期 / 种类 / 大小列）：以前整行都算"按在文件上"，
        // 于是列表视图里几乎没地方能起框；现在这些地方都能起框。
        check("按在行的右侧空白 → 能起框", dragStarts(from: CGPoint(x: 450, y: 13)))
        check("按在两行之间 → 能起框", dragStarts(from: CGPoint(x: 300, y: 52)))

        // 框选仍然要能真的选中：从图标下方空白拖过第二行
        m.simulateForTest(.down, at: CGPoint(x: 350, y: 28))
        m.simulateForTest(.dragged, at: CGPoint(x: 350, y: 50))
        check("从行的空白处往下拖能选中该行", t.selectedURLs == [urls[1]], "\(t.selectedURLs.map { $0.lastPathComponent })")
        m.simulateForTest(.up, at: CGPoint(x: 350, y: 50))
    }

    /// testIconCellHugsContent
    func testIconCellHugsContent() {
        print("\n=== 30. 图标格子高度贴着内容（底部不再留一条空带） ===")
        // 用户截图反馈：文件名下面还有一大条空白，格子像是"下半部分是空的"，
        // 想从那里起框选却按到了文件上。
        // 这里拿真实窗口上报的几何量：格子矩形 vs 文件名（可拖区）矩形，量出底部还剩多少。
        let dir = tmp.appendingPathComponent("cell-fit")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // 一半长名字（两行）、一半短名字（一行）：既量底部空带，也量同一行图标是否齐平
        for i in 1...4 {
            let base = "Smartbi软件产品订货单_东风_华东区域_二期 2 \(i).docx"
            let name = i <= 2 ? base : "短\(i).docx"
            try? "x".write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        MarqueeProbe.enabled = true
        MarqueeProbe.reset()
        defer { MarqueeProbe.enabled = false }

        let wc = FolderWindowController(paths: [dir], selectedIndex: 0)
        guard let win = wc.window else {
            check("能创建真实窗口", false)
            return
        }
        let tab = wc.state.tabs[0]
        win.orderFront(nil)
        pump(1.2)
        waitForLoad(tab)

        let frames = MarqueeProbe.itemFrames
        guard frames.count == 4 else {
            check("4 个文件都上报了格子", false, "got \(frames.count)")
            win.orderOut(nil)
            return
        }

        // 每格里有「图标」「文件名」两个命中区，按格子分组取出来
        struct CellGeo { let frame: CGRect; let icon: CGRect; let name: CGRect }
        let hits = MarqueeProbe.hitRects
        var geos: [CellGeo] = []
        for f in frames.values {
            let inside = hits.filter { $0.midX >= f.minX && $0.midX <= f.maxX
                                       && $0.midY >= f.minY && $0.midY <= f.maxY }
            guard inside.count >= 2,
                  let icon = inside.min(by: { $0.minY < $1.minY }),
                  let name = inside.max(by: { $0.minY < $1.minY }) else { continue }
            geos.append(CellGeo(frame: f, icon: icon, name: name))
        }
        guard geos.count == 4, let longCell = geos.max(by: { $0.name.height < $1.name.height }) else {
            check("每格都上报了「图标 + 文件名」", false, "got \(geos.count)")
            win.orderOut(nil)
            return
        }

        // 修之前：格子高 138、两行文字到 112，底部空 26pt（正好是用户圈出来的那条）。
        let bottomGap = longCell.frame.maxY - longCell.name.maxY
        check("两行名字的格子，下沿离文字不超过 10pt", bottomGap <= 10,
              "实际 \(String(format: "%.1f", bottomGap))pt")
        check("格子高度按内容算（96pt 图标 ≈ 121pt，不再是 138pt）",
              longCell.frame.height < 130, "实际 \(String(format: "%.1f", longCell.frame.height))pt")

        // 同一行里图标必须齐平：短名字（一行）不能把图标压低或抬高
        let rows = Dictionary(grouping: geos) { Int(($0.frame.minY / 10).rounded()) }
        let aligned = rows.values.allSatisfy { cells in
            cells.allSatisfy { abs($0.icon.minY - cells[0].icon.minY) < 1 }
        }
        check("同一行图标齐平（一行 / 两行名字都对齐）", aligned,
              rows.values.map { cells in cells.map { String(format: "%.1f", $0.icon.minY) }.joined(separator: "/") }
                  .joined(separator: " | "))

        // 长名字格子名字下方那条（现在的）内边距：既不能拖出文件，也要能起框选
        func toWindow(_ g: CGPoint) -> NSPoint {
            let area = MarqueeProbe.viewFrame, wr = MarqueeProbe.viewWindowRect
            guard area.width > 1, wr.width > 1 else { return NSPoint(x: g.x, y: g.y) }
            return NSPoint(x: wr.minX + (g.x - area.minX), y: wr.minY + (area.maxY - g.y))
        }
        let iconPoint = CGPoint(x: longCell.icon.midX, y: longCell.icon.midY)
        let padPoint = CGPoint(x: longCell.frame.midX, y: longCell.frame.maxY - 2)

        check("图标上有拖拽区（拖文件正常）",
              DragTrigger.shared.hasRegionForTest(at: toWindow(iconPoint), in: win))
        check("名字下方留白没有拖拽区（不会拖出幽灵文件）",
              !DragTrigger.shared.hasRegionForTest(at: toWindow(padPoint), in: win))

        if let ctrl = MarqueeProbe.controller(for: win) {
            ctrl.simulateForTest(.down, at: padPoint)
            ctrl.simulateForTest(.dragged, at: CGPoint(x: padPoint.x, y: padPoint.y + 20))
            check("从名字下方留白能起框选", ctrl.rect != nil)
            ctrl.simulateForTest(.up, at: CGPoint(x: padPoint.x, y: padPoint.y + 20))
        } else {
            check("能拿到真实窗口的框选控制器", false)
        }

        // 用户看到的"一大片空白"：最后一行下方的空白也不能有拖拽区
        let lastRowBottom = frames.values.map { $0.maxY }.max() ?? longCell.frame.maxY
        let below = CGPoint(x: longCell.frame.midX, y: lastRowBottom + 30)
        if below.y < MarqueeProbe.viewFrame.maxY - 10 {
            check("最后一行下方的空白没有拖拽区",
                  !DragTrigger.shared.hasRegionForTest(at: toWindow(below), in: win))
            if let ctrl = MarqueeProbe.controller(for: win) {
                ctrl.simulateForTest(.down, at: below)
                ctrl.simulateForTest(.dragged, at: CGPoint(x: below.x + 20, y: below.y + 20))
                check("最后一行下方的大片空白能起框选", ctrl.rect != nil)
                ctrl.simulateForTest(.up, at: CGPoint(x: below.x + 20, y: below.y + 20))
            }
        }

        // 排障用渲染图：换目录之前先存一张（此时还看得见 4 列图标）
        dumpRender(win, to: ProcessInfo.processInfo.environment["FX_RENDER_OUT"])

        // 端到端：换到一个只有 1 个文件的目录 —— 原来第 4 格的位置应该彻底变回空白。
        // （这正是用户踩到的场景：浏览过一堆文件的目录之后，空白处一拖就冒出一个文件夹）
        let few = tmp.appendingPathComponent("cell-fit-few")
        try? fm.createDirectory(at: few, withIntermediateDirectories: true)
        try? "y".write(to: few.appendingPathComponent("only.txt"), atomically: true, encoding: .utf8)
        let ordered = frames.values.sorted(by: { ($0.minY, $0.minX) < ($1.minY, $1.minX) })
        let fourthCell = ordered[3]
        tab.navigate(to: few)
        pump(1.0)
        waitForLoad(tab)
        let oldFourth = CGPoint(x: fourthCell.midX, y: fourthCell.midY)
        check("换目录后，原来第 4 格的位置没有拖拽区（不会凭空拖出文件）",
              !DragTrigger.shared.hasRegionForTest(at: toWindow(oldFourth), in: win))

        win.orderOut(nil)
    }
}
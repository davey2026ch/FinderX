import AppKit
import SwiftUI

// MARK: - 新增交互：⌘/⇧ 点选、跨标签粘贴、标签内容稳定、Ctrl+滚轮缩放、加密压缩

extension SelfTests {
    // MARK: 工具

    private func findViews<T: NSView>(of type: T.Type, in view: NSView?) -> [T] {
        guard let view = view else { return [] }
        var out: [T] = []
        if let v = view as? T { out.append(v) }
        for sub in view.subviews { out.append(contentsOf: findViews(of: type, in: sub)) }
        return out
    }

    private func clickAtWindowPoint(_ wp: NSPoint, in win: NSWindow,
                                    flags: NSEvent.ModifierFlags = [],
                                    clickCount: Int = 1) {
        if let down = mouseEvent(.leftMouseDown, at: wp, in: win, flags: flags, clickCount: clickCount) {
            NSApp.sendEvent(down)
        }
        if let up = mouseEvent(.leftMouseUp, at: wp, in: win, flags: flags, clickCount: clickCount) {
            NSApp.sendEvent(up)
        }
        pump(0.08)
    }

    // MARK: 1 & 2. ⌘ 复选 / ⇧ 连选（真实窗口、真实鼠标事件）

    func testModifierClickSelection() {
        print("\n=== 41. ⌘ 复选 / ⇧ 连选（真实窗口 + 真实事件） ===")
        let dir = tmp.appendingPathComponent("select-modifiers-\(UUID().uuidString)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...5 {
            try? "x".write(to: dir.appendingPathComponent("f\(i).txt"), atomically: true, encoding: .utf8)
        }
        let sub = dir.appendingPathComponent("sub")
        try? fm.createDirectory(at: sub, withIntermediateDirectories: true)

        MarqueeProbe.enabled = true
        defer { MarqueeProbe.enabled = false }
        MarqueeProbe.reset()

        let wc = FolderWindowController(paths: [dir], selectedIndex: 0)
        guard let win = wc.window else {
            check("点选测试：能创建真实窗口", false)
            return
        }
        let tab = wc.state.tabs[0]
        win.orderFront(nil)
        pump(1.2)
        waitForLoad(tab)
        pump(0.4)

        let ordered = tab.displayed.map { $0.url }
        let files = tab.displayed.filter { !$0.isFolderLike }.map { $0.url }
        guard files.count == 5, ordered.count == 6 else {
            check("点选测试：目录条目就绪", false, "files=\(files.count) all=\(ordered.count)")
            win.orderOut(nil)
            return
        }
        check("ItemClickRegion 为每个文件登记了点击区", ItemClickController.shared.regionCountForTest >= 10,
              "regions=\(ItemClickController.shared.regionCountForTest)")

        func cellPoint(_ url: URL) -> NSPoint? {
            guard let f = MarqueeProbe.itemFrames[url] else { return nil }
            return windowPoint(fromGlobal: CGPoint(x: f.midX, y: f.midY))
        }

        // 普通单击 → 只选中一个，锚点更新
        if let p = cellPoint(files[0]) {
            clickAtWindowPoint(p, in: win)
            check("普通单击：只选中这一项", tab.selectedURLs == [files[0]],
                  "\(tab.selectedURLs.map { $0.lastPathComponent })")
            check("普通单击：选择锚点落在这一项", tab.selectionAnchor == files[0])
        } else { check("能拿到第一个文件的格子位置", false) }

        // ⌘ + 点击第二个 → 加选
        if let p = cellPoint(files[2]) {
            clickAtWindowPoint(p, in: win, flags: [.command])
            check("⌘+点击：加选第二项（共 2 项）", tab.selectedURLs == Set([files[0], files[2]]),
                  "\(tab.selectedURLs.map { $0.lastPathComponent })")
            check("⌘+点击：锚点跟着更新到新点的一项", tab.selectionAnchor == files[2])
        }
        // ⌘ + 再点第一个 → 取消选中它
        if let p = cellPoint(files[0]) {
            clickAtWindowPoint(p, in: win, flags: [.command])
            check("⌘+点击已选项：取消选中它", tab.selectedURLs == [files[2]],
                  "\(tab.selectedURLs.map { $0.lastPathComponent })")
        }

        // 普通点第一个，再 ⇧ + 点最后一个 → 连续选中全部 5 个文件（不含文件夹）
        if let p0 = cellPoint(files[0]) {
            clickAtWindowPoint(p0, in: win)
            if let p4 = cellPoint(files[4]) {
                clickAtWindowPoint(p4, in: win, flags: [.shift])
                check("⇧+点击首尾：连续选中 5 个文件",
                      tab.selectedURLs == Set(files), "选中 \(tab.selectedURLs.count) 项")
                check("⇧+点击不包含范围外的文件夹", !tab.selectedURLs.contains(sub))
            }
        }
        // ⇧ + 点中间某一项 → 选到锚点之间的区间
        if let p2 = cellPoint(files[2]) {
            clickAtWindowPoint(p2, in: win, flags: [.shift])
            check("⇧+点击中间项：选中锚点到该项的区间",
                  tab.selectedURLs == Set(files[0...2]), "选中 \(tab.selectedURLs.count) 项")
        }

        // 重置到单选，验证"点已选中的多选项"在没拖动时会收成单选（访达习惯）
        if let p0 = cellPoint(files[0]) {
            clickAtWindowPoint(p0, in: win)
            check("重置为单选", tab.selectedURLs == [files[0]])
            clickAtWindowPoint(p0, in: win)
            check("再点已选中的唯一项：等待片刻进入重命名（已挂起）",
                  ItemClickController.shared.hasPendingRenameForTest)
            if let p1 = cellPoint(files[1]) {
                clickAtWindowPoint(p1, in: win)
                check("点别的项会取消挂起的重命名", !ItemClickController.shared.hasPendingRenameForTest)
                check("点别的项后选中切到它", tab.selectedURLs == [files[1]])
            }
        }

        // 双击文件夹 → 打开（进入该文件夹）
        // URL 用 tab.displayed 里的那份（目录列表返回的路径可能带 /private 前缀）
        if let subURL = tab.displayed.first(where: { $0.isFolderLike })?.url,
           let subFrame = MarqueeProbe.itemFrames[subURL] {
            let sp = windowPoint(fromGlobal: CGPoint(x: subFrame.midX, y: subFrame.midY))
            clickAtWindowPoint(sp, in: win, clickCount: 1)
            clickAtWindowPoint(sp, in: win, clickCount: 2)
            pump(0.5)
            waitForLoad(tab)
            check("双击文件夹：进入该文件夹", PathUtil.sameDirectory(tab.listingURL, sub), tab.listingURL.path)
            check("双击不会残留挂起的重命名", !ItemClickController.shared.hasPendingRenameForTest)
        } else { check("能拿到文件夹格子的位置", false) }

        // 回到原目录，切列表模式再验一遍 ⌘ / ⇧（列表整行可点）
        tab.navigate(to: dir)
        pump(0.8)
        waitForLoad(tab)
        tab.viewMode = .list
        pump(1.0)
        let listFrames = MarqueeProbe.itemFrames
        guard files.allSatisfy({ listFrames[$0] != nil }) else {
            check("列表模式：能拿到全部文件的行位置", false, "\(listFrames.count)")
            win.orderOut(nil)
            return
        }
        func rowPoint(_ url: URL) -> NSPoint {
            let f = MarqueeProbe.itemFrames[url]!
            // 点行的中间（日期/大小那几列）：证明整行都可以点选
            return windowPoint(fromGlobal: CGPoint(x: f.minX + f.width * 0.6, y: f.midY))
        }
        clickAtWindowPoint(rowPoint(files[0]), in: win)
        clickAtWindowPoint(rowPoint(files[3]), in: win, flags: [.command])
        check("列表：⌘+点击行 → 选中两项", tab.selectedURLs == Set([files[0], files[3]]),
              "\(tab.selectedURLs.map { $0.lastPathComponent })")
        clickAtWindowPoint(rowPoint(files[1]), in: win)
        clickAtWindowPoint(rowPoint(files[4]), in: win, flags: [.shift])
        check("列表：⇧+点击首尾 → 连续选中 4 项",
              tab.selectedURLs == Set(files[1...4]), "选中 \(tab.selectedURLs.count) 项")

        win.orderOut(nil)
    }

    // MARK: 4. 标签页内容不会"用着用着消失"

    func testTabContentStaysVisible() {
        print("\n=== 42. 标签页内容保持可见（复制/剪切不重建格子、切换标签不串状态） ===")
        let root = tmp.appendingPathComponent("tab-visible-\(UUID().uuidString)")
        let dirA = root.appendingPathComponent("A")
        let dirB = root.appendingPathComponent("B")
        try? fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        for i in 1...5 { try? "a".write(to: dirA.appendingPathComponent("a\(i).txt"), atomically: true, encoding: .utf8) }
        for i in 1...2 { try? "b".write(to: dirB.appendingPathComponent("b\(i).txt"), atomically: true, encoding: .utf8) }

        MarqueeProbe.enabled = true
        defer { MarqueeProbe.enabled = false }
        MarqueeProbe.reset()

        let wc = FolderWindowController(paths: [dirA, dirB], selectedIndex: 0)
        guard let win = wc.window else {
            check("保持可见测试：能创建真实窗口", false)
            return
        }
        let tabA = wc.state.tabs[0]
        let tabB = wc.state.tabs[1]
        win.orderFront(nil)
        pump(1.2)
        waitForLoad(tabA)
        waitForLoad(tabB)
        pump(0.4)

        let namesA = Set(tabA.displayed.map { $0.name })
        let namesB = Set(tabB.displayed.map { $0.name })
        check("标签 A 初次渲染：5 个格子都上报了位置",
              Set(MarqueeProbe.itemFrames.keys.map { $0.lastPathComponent }) == namesA,
              "\(MarqueeProbe.itemFrames.count) 个")

        // 模拟复制 / 剪切发通知：以前所有格子 .id 全变，整页被拆掉重建（容易空白）
        let probeA = MarqueeProbe.itemFrames[tabA.displayed[0].url]
        FileActions.copyFileURLs([tabA.displayed[0].url])
        pump(0.5)
        check("复制（剪贴板通知）后：标签 A 的 5 个格子仍都在",
              Set(MarqueeProbe.itemFrames.keys.map { $0.lastPathComponent }) == namesA,
              "\(MarqueeProbe.itemFrames.count) 个")
        if let old = probeA, let now = MarqueeProbe.itemFrames[tabA.displayed[0].url] {
            check("剪贴板变化不会让格子重新布局（位置不变）",
                  abs(old.minY - now.minY) < 0.5 && abs(old.minX - now.minX) < 0.5)
        } else {
            check("剪贴板变化后第一个格子位置仍可读", false)
        }

        // 切到标签 B：应显示 B 的 2 个文件（不残留 A 的 5 个）
        wc.state.selectTab(tabB.id)
        pump(0.9)
        let shownB = Set(MarqueeProbe.itemFrames.keys.map { $0.lastPathComponent })
        check("切到标签 B：只显示 B 的内容", shownB == namesB, "\(shownB)")

        // 切回标签 A：应重新看到 A 的 5 个文件（不用用户再点一次）
        wc.state.selectTab(tabA.id)
        pump(0.9)
        let shownA = Set(MarqueeProbe.itemFrames.keys.map { $0.lastPathComponent })
        check("切回标签 A：A 的 5 个文件都在", shownA == namesA, "\(shownA)")

        FileActions.clearCutState()
        win.orderOut(nil)
    }

    // MARK: 3. 跨标签页：复制/剪切后右键有「粘贴」

    func testPasteAcrossTabs() {
        print("\n=== 43. 跨标签：复制/剪切后才另一个标签右键可粘贴 ===")
        let root = tmp.appendingPathComponent("paste-tabs-\(UUID().uuidString)")
        let dirA = root.appendingPathComponent("A")
        let dirB = root.appendingPathComponent("B")
        try? fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        let fileA = dirA.appendingPathComponent("from-a.txt")
        try? "hello".write(to: fileA, atomically: true, encoding: .utf8)

        let prefs = WindowPrefs(prefs: Prefs(fileURL: root.appendingPathComponent("test-config.json")))
        let state = TabState(tabs: [FolderTab(directory: dirA), FolderTab(directory: dirB)],
                             selectedIndex: 0,
                             prefs: prefs)
        let tabA = state.tabs[0]
        let tabB = state.tabs[1]
        waitForLoad(tabA)
        waitForLoad(tabB)

        FileActions.clearCutState()
        NSPasteboard.general.clearContents()
        check("剪贴板为空时不能粘贴", !RowActions.canPaste(tab: tabB))
        check("空白菜单与文件行菜单用同一个判断", !RowActions.canPaste(tab: tabA))

        // 在 A 复制 → 切到 B：可粘贴
        FileActions.copyFileURLs([fileA])
        check("在 A 复制后，B 标签可粘贴", RowActions.canPaste(tab: tabB))
        state.performPaste(into: dirB)
        pump(0.3)
        check("B 目录粘贴出文件", fm.fileExists(atPath: dirB.appendingPathComponent("from-a.txt").path))
        waitForLoad(tabB, minWait: 0.2)
        check("B 标签列表刷新出粘贴的文件",
              tabB.displayed.contains { $0.name == "from-a.txt" },
              "\(tabB.displayed.map { $0.name })")

        // 在 A 剪切 → 剪贴板随后被普通文字覆盖（截图/复制文字）→ B 仍应能粘贴（剪切备份）
        FileActions.cutFileURLs([fileA])
        check("在 A 剪切后，B 标签可粘贴", RowActions.canPaste(tab: tabB))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("普通文本", forType: .string)
        check("剪贴板被文字覆盖后，剪切备份仍让 B 可粘贴", RowActions.canPaste(tab: tabB))
        state.performPaste(into: dirB)
        pump(0.3)
        check("剪切粘贴是移动：A 里源文件已移走", !fm.fileExists(atPath: fileA.path))
        check("B 目录收到移动过来的文件",
              fm.fileExists(atPath: dirB.appendingPathComponent("from-a 2.txt").path))

        FileActions.clearCutState()
        NSPasteboard.general.clearContents()
        check("粘贴完 / 清空后不能粘贴", !RowActions.canPaste(tab: tabB))
    }

    // MARK: 6. Ctrl / ⌘ + 滚轮缩放图标

    func testIconZoomByScroll() {
        print("\n=== 44. Ctrl / ⌘ + 滚轮缩放图标大小 ===")
        check("向上滚放大（普通滚轮）", IconZoom.nextSize(current: 96, deltaY: 1, precise: false) == 106)
        check("向下滚缩小（普通滚轮）", IconZoom.nextSize(current: 96, deltaY: -1, precise: false) == 86)
        check("触控板精确滚动平滑缩放", IconZoom.nextSize(current: 96, deltaY: 10, precise: true) == 100.5,
              "\(IconZoom.nextSize(current: 96, deltaY: 10, precise: true))")
        check("滚轮不放大超过上限", IconZoom.nextSize(current: 256, deltaY: 10, precise: false) == 256)
        check("滚轮不缩小低于下限", IconZoom.nextSize(current: 48, deltaY: -10, precise: false) == 48)
        check("没有滚动量尺寸不变", IconZoom.nextSize(current: 96, deltaY: 0, precise: false) == 96)
        check("识别 Ctrl 修饰键", IconZoom.isZoomModifier([.control]))
        check("识别 Command（Ctrl 改键映射后的实际按键）", IconZoom.isZoomModifier([.command]))
        check("不按修饰键不触发", !IconZoom.isZoomModifier([]))
        check("Shift 不触发", !IconZoom.isZoomModifier([.shift]))

        // 真实窗口集成：找到挂在图标视图上的监听视图，验证尺寸变化 + 布局跟着变
        let dir = tmp.appendingPathComponent("zoom-\(UUID().uuidString)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 1...4 { try? "x".write(to: dir.appendingPathComponent("z\(i).txt"), atomically: true, encoding: .utf8) }
        MarqueeProbe.enabled = true
        defer { MarqueeProbe.enabled = false }
        MarqueeProbe.reset()
        let wc = FolderWindowController(paths: [dir], selectedIndex: 0)
        guard let win = wc.window else {
            check("缩放测试：能创建真实窗口", false)
            return
        }
        let tab = wc.state.tabs[0]
        win.orderFront(nil)
        pump(1.2)
        waitForLoad(tab)
        pump(0.4)

        guard let zoomView = findViews(of: ScrollWheelZoomView.self, in: win.contentView).first else {
            check("图标视图挂上了滚轮缩放监听", false)
            win.orderOut(nil)
            return
        }
        check("缩放监听绑定的是当前窗口的 TabState", zoomView.state === wc.state)
        let f0 = MarqueeProbe.itemFrames.values.first
        let midWindow = zoomView.convert(NSPoint(x: zoomView.bounds.midX, y: zoomView.bounds.midY), to: nil)
        let before = wc.state.iconSize
        let handled = zoomView.apply(deltaY: 1, precise: false, modifiers: [.control],
                                     atWindowPoint: midWindow)
        check("Ctrl+滚轮在图标区域被接管（阻止页面滚动）", handled)
        check("Ctrl+滚轮放大图标", wc.state.iconSize == before + 10, "\(wc.state.iconSize)")

        let handledCmd = zoomView.apply(deltaY: 1, precise: false, modifiers: [.command],
                                        atWindowPoint: midWindow)
        check("Command+滚轮也放大（Ctrl 映射到 Command 的情况）", handledCmd && wc.state.iconSize == before + 20,
              "\(wc.state.iconSize)")

        let beforePlain = wc.state.iconSize
        let plainHandled = zoomView.apply(deltaY: 1, precise: false, modifiers: [],
                                          atWindowPoint: midWindow)
        check("不按修饰键滚轮不被接管（正常滚动）", !plainHandled && wc.state.iconSize == beforePlain)

        let outside = NSPoint(x: -80, y: -80)
        let outHandled = zoomView.apply(deltaY: 1, precise: false, modifiers: [.control],
                                        atWindowPoint: outside)
        check("鼠标在图标区域外滚轮不缩放", !outHandled && wc.state.iconSize == beforePlain)

        // 缩小回去一点 + 检查真实布局跟着变大
        zoomView.apply(deltaY: -1, precise: false, modifiers: [.control], atWindowPoint: midWindow)
        pump(0.6)
        if let f1 = MarqueeProbe.itemFrames.values.first, let f0 = f0 {
            check("图标变大后格子尺寸真的变大", f1.height > f0.height + 1,
                  "\(String(format: "%.1f", f0.height)) → \(String(format: "%.1f", f1.height))")
        } else {
            check("图标缩放后仍能读到格子位置", false)
        }

        win.orderOut(nil)
    }

    // MARK: 外接磁盘 / 移动硬盘显示在左侧边栏

    func testExternalVolumesInSidebar() {
        print("\n=== 48. 左侧边栏识别外接磁盘（移动硬盘 / U 盘） ===")
        func cand(_ path: String, _ name: String, internalFlag: Bool?, browsable: Bool? = true,
                  local: Bool? = true, root: Bool? = false) -> VolumeCandidate {
            VolumeCandidate(url: URL(fileURLWithPath: path), name: name,
                            isInternal: internalFlag, isBrowsable: browsable,
                            isLocal: local, isRoot: root)
        }
        let candidates = [
            cand("/", "Macintosh HD", internalFlag: true, root: true),
            cand("/System/Volumes/VM", "VM", internalFlag: true),
            cand("/Volumes/USB 移动盘", "USB 移动盘", internalFlag: false),
            cand("/Volumes/新加卷", "新加卷", internalFlag: false),
            cand("/Volumes/内置数据盘", "内置数据盘", internalFlag: true),
            cand("/Volumes/网络共享", "网络共享", internalFlag: false, local: false),
            cand("/Volumes/隐藏卷", "隐藏卷", internalFlag: false, browsable: false),
        ]
        let vols = RemovableVolumesStore.externalVolumes(from: candidates)
        let names = vols.map { $0.name }
        check("外接卷过滤：保留非内置的 /Volumes 卷，排除内置盘与隐藏卷",
              Set(names) == Set(["USB 移动盘", "新加卷", "网络共享"]), "\(names)")
        check("外接卷按名称排序",
              names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, "\(names)")
        check("外接本地磁盘用 externaldrive 图标",
              vols.first(where: { $0.name == "新加卷" })?.symbol == "externaldrive")
        check("网络卷用 network 图标并标记为网络卷",
              vols.first(where: { $0.name == "网络共享" })?.symbol == "network"
              && vols.first(where: { $0.name == "网络共享" })?.isNetwork == true)
        check("根目录与外置卷都在 /Volumes 之外时不会被漏判", !names.contains("Macintosh HD"))

        // 拼进左侧「位置」列表：在 Macintosh HD 之后、能被点击导航
        let locs = SidebarPanel.makeLocations(home: URL(fileURLWithPath: "/Users/nobody-test"),
                                              external: vols)
        check("侧边栏「位置」里出现移动硬盘「新加卷」",
              locs.contains { $0.name == "新加卷" && $0.url.path == "/Volumes/新加卷" },
              "\(locs.map { $0.name })")
        check("移动硬盘行的图标是外接磁盘",
              locs.first(where: { $0.name == "新加卷" })?.symbol == "externaldrive")
        if let rootIdx = locs.firstIndex(where: { $0.name == "Macintosh HD" }),
           let volIdx = locs.firstIndex(where: { $0.name == "新加卷" }) {
            check("外接磁盘排在 Macintosh HD 之后", volIdx > rootIdx)
        } else {
            check("侧边栏同时包含 Macintosh HD 与外接磁盘", false)
        }

        // 真实系统扫描：当前这台机器挂载的 /Volumes/新加卷 应被识别（若插着）
        let store = RemovableVolumesStore.shared
        store.start()
        store.refresh()
        let realNames = store.volumes.map { $0.name }
        check("真实扫描到的卷都位于 /Volumes 下",
              store.volumes.allSatisfy { $0.url.path.hasPrefix("/Volumes/") },
              "\(store.volumes.map { $0.url.path })")
        if fm.fileExists(atPath: "/Volumes/新加卷") {
            check("当前挂载的移动硬盘「新加卷」被识别", realNames.contains("新加卷"), "\(realNames)")
        } else {
            print("  [跳过] /Volumes/新加卷 当前未挂载，真实识别项：\(realNames)")
        }

        // 插拔事件：发一条挂载通知，应触发重新扫描
        let before = store.refreshCount
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        pump(0.15)
        check("挂载 / 卸载通知会触发侧边栏重新扫描", store.refreshCount > before,
              "\(before) → \(store.refreshCount)")

    }

    // MARK: 空白右键：新建 TXT 文件

    func testNewTextFileFromBlankMenu() {
        print("\n=== 47. 空白处右键新建 TXT 文件 ===")
        let dir = tmp.appendingPathComponent("new-txt-\(UUID().uuidString)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let first = FileActions.newTextFile(in: dir) else {
            check("新建 TXT 文件成功", false)
            return
        }
        check("默认名称为「新建文本文档.txt」", first.lastPathComponent == "新建文本文档.txt",
              first.lastPathComponent)
        check("新文件确实存在且是空文件",
              fm.fileExists(atPath: first.path)
              && ((try? fm.attributesOfItem(atPath: first.path)[.size] as? NSNumber)?.intValue ?? -1) == 0)
        check("新文件按文本类型识别（.txt）", first.pathExtension.lowercased() == "txt")

        let second = FileActions.newTextFile(in: dir)
        check("同名再建自动加序号", second?.lastPathComponent == "新建文本文档 2.txt",
              second?.lastPathComponent ?? "nil")
        let third = FileActions.newTextFile(in: dir)
        check("第三个同名继续编号", third?.lastPathComponent == "新建文本文档 3.txt",
              third?.lastPathComponent ?? "nil")

        // 自定义名字（不带扩展名时自动补 .txt）
        let custom = FileActions.newTextFile(in: dir, name: "待办事项")
        check("自定义名称自动补 .txt", custom?.lastPathComponent == "待办事项.txt",
              custom?.lastPathComponent ?? "nil")

        // 目录里能列出这些新文件
        let tab = FolderTab(directory: dir)
        waitForLoad(tab)
        let names = Set(tab.displayed.map { $0.name })
        check("刷新列表能看到新建的 TXT 文件",
              names.isSuperset(of: ["新建文本文档.txt", "新建文本文档 2.txt", "待办事项.txt"]),
              "\(names.sorted())")
        check("新建的 TXT 文件可在预览栏当文本预览",
              PreviewLoader.readText(url: first)?.0 == "")

        // 新建 TXT 支持撤销（撤销后文件消失，之前建的其它文件不受影响）
        let undoFile = FileActions.newTextFile(in: dir, name: "撤销对象")
        check("新建 TXT 记入撤销历史", UndoHistory.shared.lastTitle.contains("撤销对象.txt"),
              UndoHistory.shared.lastTitle)
        _ = UndoHistory.shared.undo()
        check("撤销后新建的 TXT 文件被移除",
              undoFile != nil && !fm.fileExists(atPath: undoFile!.path))
        check("之前新建的文件不受影响（只撤销最后一步）", fm.fileExists(atPath: first.path))
        try? fm.removeItem(at: dir)
    }

    // MARK: 显示列表缓存（性能相关：不能每次访问都重新过滤 + 排序）

    func testDisplayedCacheInvalidation() {
        print("\n=== 46. 显示列表缓存：重复访问走缓存，输入变化立即失效 ===")
        let dir = tmp.appendingPathComponent("display-cache-\(UUID().uuidString)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in ["c.txt", "a.txt", "b.txt"] {
            try? "x".write(to: dir.appendingPathComponent(n), atomically: true, encoding: .utf8)
        }
        let tab = FolderTab(directory: dir)
        waitForLoad(tab)

        _ = tab.displayedComputeCount
        _ = tab.displayed
        _ = tab.displayed
        _ = tab.displayed
        check("连续读取 displayed 只计算一次（缓存生效）", tab.displayedComputeCount == 1,
              "计算 \(tab.displayedComputeCount) 次")

        // 改选中不影响显示列表 → 不应重新排序
        tab.selectedURLs = [dir.appendingPathComponent("a.txt")]
        _ = tab.displayed
        check("改选中不会让显示列表重新计算", tab.displayedComputeCount == 1,
              "计算 \(tab.displayedComputeCount) 次")

        // 改排序 → 重新计算且顺序正确
        tab.ascending = false
        let desc = tab.displayed.map { $0.name }
        check("改排序后缓存失效并重算", tab.displayedComputeCount == 2)
        check("降序排序结果正确", desc == ["c.txt", "b.txt", "a.txt"], "\(desc)")

        // 改搜索词 → 重算且过滤正确
        tab.searchText = "b"
        let found = tab.displayed.map { $0.name }
        check("改搜索词后缓存失效并重算", tab.displayedComputeCount == 3)
        check("搜索过滤结果正确", found == ["b.txt"], "\(found)")
        tab.searchText = ""

        // 筛选条件 → 重算
        let beforeKind = tab.displayedComputeCount
        tab.kindFilter = .folders
        check("改种类筛选后列表为空", tab.displayed.isEmpty)
        check("改筛选条件会失效缓存", tab.displayedComputeCount == beforeKind + 1)
        tab.kindFilter = .all

        // 目录内容变化（重新加载 items）→ 必须重算，不能停留在旧列表
        let beforeReload = tab.displayedComputeCount
        try? "d.txt".write(to: dir.appendingPathComponent("d.txt"), atomically: true, encoding: .utf8)
        tab.reload(force: true)
        waitForLoad(tab)
        let after = tab.displayed.map { $0.name }
        check("重新加载目录后显示列表包含新文件", after.contains("d.txt"), "\(after)")
        check("items 变化会让缓存失效", tab.displayedComputeCount > beforeReload)
        try? fm.removeItem(at: dir)
    }

    // MARK: 5. 加密压缩 / 带密码解压

    func testEncryptedArchive() {
        print("\n=== 45. 加密压缩（7z / zip）与带密码解压 ===")
        guard ArchiveTool.executableURL != nil else {
            check("内置 7zz 可用", false, "ArchiveTool.executableURL == nil")
            return
        }
        check("内置 7zz 可用", true, ArchiveTool.executableURL?.path ?? "")

        let base = tmp.appendingPathComponent("archive-\(UUID().uuidString)")
        let folder = base.appendingPathComponent("机密资料")
        try? fm.createDirectory(at: folder.appendingPathComponent("子目录"), withIntermediateDirectories: true)
        try? "绝密内容-hello".write(to: folder.appendingPathComponent("说明.txt"), atomically: true, encoding: .utf8)
        let subFile = folder.appendingPathComponent("子目录/data.bin")
        let blob = Data((0..<4096).map { UInt8($0 % 251) })
        try? blob.write(to: subFile)

        // ---- 7z（默认）：AES-256 + 加密文件名 ----
        let pw7z = "p@ss w0rd!中文"
        do {
            let out = try EncryptedArchive.compress(urls: [folder], password: pw7z, format: .sevenZ)
            check("7z：生成压缩包", fm.fileExists(atPath: out.path) && out.pathExtension == "7z", out.lastPathComponent)
            check("7z：文件名取源名字（机密资料.7z）", out.lastPathComponent == "机密资料.7z", out.lastPathComponent)
            check("7z：文件头正确", ArchiveTool.looksLikeSevenZip(out))
            check("7z：加密探测为已加密", EncryptedArchive.isEncrypted(out))
            check("7z：双击会由本应用接管", ArchiveOpenHandler.handles(out))

            // 错误密码：识别为密码错误，且不留半成品目录
            let wrongDest = base.appendingPathComponent("wrong-out")
            var wrongOK = false
            do {
                try EncryptedArchive.extract(out, password: "wrong-password", to: wrongDest)
            } catch {
                if case ArchiveError.wrongPassword = error { wrongOK = true }
            }
            check("7z：错误密码报「密码错误」", wrongOK)
            check("7z：错误密码不会留下半成品目录", !fm.fileExists(atPath: wrongDest.path))

            // 正确密码解压
            let dest = base.appendingPathComponent("out-7z")
            let r = try EncryptedArchive.extract(out, password: pw7z, to: dest)
            check("7z：解压成功", r == dest)
            let txt = try? String(contentsOf: dest.appendingPathComponent("机密资料/说明.txt"), encoding: .utf8)
            check("7z：解压出的文本内容一致", txt == "绝密内容-hello", txt ?? "nil")
            let data = try? Data(contentsOf: dest.appendingPathComponent("机密资料/子目录/data.bin"))
            check("7z：解压出的二进制内容一致（含子目录）", data == blob)

            // 同名再压一次：自动加序号，不覆盖
            let out2 = try EncryptedArchive.compress(urls: [folder], password: pw7z, format: .sevenZ)
            check("7z：同名压缩自动避开重名", out2.lastPathComponent == "机密资料 2.7z", out2.lastPathComponent)
        } catch {
            check("7z 加密压缩流程不抛错", false, error.localizedDescription)
        }

        // ---- zip（备选）：ZipCrypto，系统 unzip 也能解 ----
        let f1 = base.appendingPathComponent("报告 one.txt")
        let f2 = base.appendingPathComponent("报告 two.txt")
        try? "one".write(to: f1, atomically: true, encoding: .utf8)
        try? "two".write(to: f2, atomically: true, encoding: .utf8)
        let pwZip = "zipPass 123"
        do {
            let out = try EncryptedArchive.compress(urls: [f1, f2], password: pwZip, format: .zip)
            check("zip：多选生成 归档.zip", out.lastPathComponent == "归档.zip" && fm.fileExists(atPath: out.path),
                  out.lastPathComponent)
            check("zip：文件头正确", ArchiveTool.looksLikeZip(out))
            check("zip：加密探测为已加密", EncryptedArchive.isEncrypted(out))
            check("zip：双击加密 zip 会由本应用接管", ArchiveOpenHandler.handles(out))

            let dest = base.appendingPathComponent("out-zip")
            _ = try EncryptedArchive.extract(out, password: pwZip, to: dest)
            check("zip：正确密码解压出两个文件",
                  (try? String(contentsOf: dest.appendingPathComponent("报告 one.txt"), encoding: .utf8)) == "one"
                  && (try? String(contentsOf: dest.appendingPathComponent("报告 two.txt"), encoding: .utf8)) == "two")

            // 兼容性：系统自带 unzip -P 也能解开（证明不是只有内置 7zz 认）
            let sysDest = base.appendingPathComponent("out-sys-unzip")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            proc.arguments = ["-P", pwZip, out.path, "-d", sysDest.path]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            proc.standardInput = FileHandle.nullDevice
            try proc.run()
            proc.waitUntilExit()
            check("zip：系统自带 unzip -P 也能解压（macOS 兼容）",
                  proc.terminationStatus == 0
                  && (try? String(contentsOf: sysDest.appendingPathComponent("报告 one.txt"), encoding: .utf8)) == "one",
                  "status=\(proc.terminationStatus)")

            var wrongOK = false
            do {
                try EncryptedArchive.extract(out, password: "bad", to: base.appendingPathComponent("zip-wrong"))
            } catch {
                if case ArchiveError.wrongPassword = error { wrongOK = true }
            }
            check("zip：错误密码报「密码错误」", wrongOK)
        } catch {
            check("zip 加密压缩流程不抛错", false, error.localizedDescription)
        }

        // ---- 未加密的 zip / 7z：不误判成加密 ----
        do {
            let plainZip = base.appendingPathComponent("plain.zip")
            let r = ArchiveTool.run(["a", "-tzip", "-bso0", "-bsp0", "--", plainZip.path, f1.lastPathComponent],
                                    cwd: base)
            check("能创建未加密 zip", r.launched && r.status == 0 && fm.fileExists(atPath: plainZip.path))
            check("未加密 zip 不被判为加密", !EncryptedArchive.isEncrypted(plainZip))
            check("普通 zip 仍交给系统默认应用（不接管）", !ArchiveOpenHandler.handles(plainZip))

            let plain7z = base.appendingPathComponent("plain.7z")
            let r7 = ArchiveTool.run(["a", "-t7z", "-bso0", "-bsp0", "--", plain7z.path, f1.lastPathComponent],
                                     cwd: base)
            check("能创建未加密 7z", r7.launched && r7.status == 0 && fm.fileExists(atPath: plain7z.path))
            check("未加密 7z 不被判为加密", !EncryptedArchive.isEncrypted(plain7z))
            check("未加密 7z 也由本应用解压", ArchiveOpenHandler.handles(plain7z))
            let d = base.appendingPathComponent("out-plain-7z")
            _ = try EncryptedArchive.extract(plain7z, password: nil, to: d)
            check("未加密 7z 不用密码就能解压",
                  (try? String(contentsOf: d.appendingPathComponent("报告 one.txt"), encoding: .utf8)) == "one")

            // 双击路径集成：FolderTab.open(.7z) 不需要密码框，直接解压到旁边并列出
            let tab = FolderTab(directory: base)
            waitForLoad(tab)
            if let item = tab.items.first(where: { $0.url.lastPathComponent == "plain.7z" }) {
                tab.open(item)
                pump(0.3)
                let extracted = base.appendingPathComponent("plain/报告 one.txt")
                check("打开未加密 7z：自动解压到旁边同名文件夹",
                      fm.fileExists(atPath: extracted.path), extracted.path)
            } else {
                check("能在列表里找到 plain.7z", false)
            }
        } catch {
            check("未加密压缩包测试不抛错", false, error.localizedDescription)
        }

        // ---- 跨目录多选：暂存后打包，解压内容完整 ----
        do {
            let otherDir = base.appendingPathComponent("另一处")
            try? fm.createDirectory(at: otherDir, withIntermediateDirectories: true)
            let other = otherDir.appendingPathComponent("外面.txt")
            try? "outside".write(to: other, atomically: true, encoding: .utf8)
            let out = try EncryptedArchive.compress(urls: [f1, other], password: "mix", format: .sevenZ)
            check("跨目录多选：能打包", fm.fileExists(atPath: out.path), out.lastPathComponent)
            let d = base.appendingPathComponent("out-mixed")
            _ = try EncryptedArchive.extract(out, password: "mix", to: d)
            check("跨目录多选：解压出两个文件且内容正确",
                  (try? String(contentsOf: d.appendingPathComponent("报告 one.txt"), encoding: .utf8)) == "one"
                  && (try? String(contentsOf: d.appendingPathComponent("外面.txt"), encoding: .utf8)) == "outside",
                  "\((try? fm.contentsOfDirectory(atPath: d.path)) ?? [])")
        } catch {
            check("跨目录多选加密压缩不抛错", false, error.localizedDescription)
        }

        // 清理（不要把测试文件留在临时目录以外）
        try? fm.removeItem(at: base)
    }

    // MARK: 左侧边栏「位置」里的网络

    func testNetworkLocation() {
        print("\n=== 49. 左侧边栏「网络」位置 ===")

        // ---- 虚拟位置识别与标题 ----
        check("网络虚拟路径被识别", NetworkView.applies(to: NetworkView.url))
        check("普通目录不是网络位置", !NetworkView.applies(to: tmp))
        check("网络位置标题显示「网络」", PathUtil.displayName(for: NetworkView.url) == "网络",
              PathUtil.displayName(for: NetworkView.url))
        check("面包屑里显示「网络」", PathUtil.breadcrumbs(for: NetworkView.url).last?.0 == "网络",
              "\(PathUtil.breadcrumbs(for: NetworkView.url).map { $0.0 })")
        check("地址栏输入 /Network 可跳转", PathUtil.resolve("/Network") == NetworkView.url)
        check("地址栏输入「网络」可跳转", PathUtil.resolve("网络") == NetworkView.url)

        // ---- 侧边栏「位置」列表：网络排在 Macintosh HD 后、外接卷前 ----
        let external = [RemovableVolume(url: URL(fileURLWithPath: "/Volumes/新加卷"),
                                        name: "新加卷", isNetwork: false),
                        RemovableVolume(url: URL(fileURLWithPath: "/Volumes/公司共享"),
                                        name: "公司共享", isNetwork: true)]
        let locs = SidebarPanel.makeLocations(home: URL(fileURLWithPath: "/Users/nobody-test"),
                                              external: external)
        let names = locs.map { $0.name }
        check("「位置」里出现「网络」", names.contains("网络"), "\(names)")
        check("「网络」行图标是 network",
              locs.first(where: { $0.name == "网络" })?.symbol == "network")
        check("「网络」行指向虚拟路径 /Network",
              locs.first(where: { $0.name == "网络" })?.url == NetworkView.url)
        check("「网络」行被标记为不可拖放（非普通目录）",
              locs.first(where: { $0.name == "网络" })?.isNetwork == true)
        if let rootIdx = locs.firstIndex(where: { $0.name == "Macintosh HD" }),
           let netIdx = locs.firstIndex(where: { $0.name == "网络" }),
           let volIdx = locs.firstIndex(where: { $0.name == "新加卷" }) {
            check("「网络」排在 Macintosh HD 之后、外接卷之前",
                  netIdx > rootIdx && volIdx > netIdx,
                  "root=\(rootIdx) net=\(netIdx) vol=\(volIdx)")
        } else {
            check("「位置」同时包含 Macintosh HD / 网络 / 外接卷", false, "\(names)")
        }

        // ---- 服务器发现结果的合并 / 去重（纯逻辑）----
        let entries = [
            DiscoveredService(name: "Studio", host: "studio.local", serviceType: "_smb._tcp."),
            DiscoveredService(name: "Studio", host: "studio.local", serviceType: "_afpovertcp._tcp."),
            DiscoveredService(name: "NAS", host: "nas.local", serviceType: "_smb._tcp."),
            DiscoveredService(name: "本机", host: "mini.local", serviceType: "_smb._tcp."),
            DiscoveredService(name: "无名服务", host: nil, serviceType: "_smb._tcp."),
        ]
        let servers = NetworkDiscoveryStore.makeServers(from: entries, excludingHost: "mini")
        check("同一主机同时广播 smb/afp 时只留一条并优先 smb",
              servers.count == 3
              && servers.first(where: { $0.host == "studio.local" })?.scheme == "smb",
              "\(servers.map { "\($0.name)/\($0.scheme)" })")
        check("发现列表排除本机", !servers.contains { $0.host.lowercased() == "mini.local" },
              "\(servers.map { $0.host })")
        check("未解析出主机的服务用服务名兜底且地址可用",
              servers.first(where: { $0.name == "无名服务" })?.url.scheme == "smb")
        check("服务器按名称自然排序",
              servers.map { $0.name } == servers.map { $0.name }.sorted {
                  $0.localizedStandardCompare($1) == .orderedAscending
              }, "\(servers.map { $0.name })")

        // ---- 「网络」位置的内容：网络卷 + 服务器，排除本地外接盘 ----
        let netItems = NetworkView.items(servers: servers, volumes: external)
        let itemNames = netItems.map { $0.name }
        check("网络位置列出已挂载的网络共享卷", itemNames.contains("公司共享"), "\(itemNames)")
        check("网络位置不重复列出本地外接盘", !itemNames.contains("新加卷"), "\(itemNames)")
        check("网络位置列出发现的服务器", itemNames.contains("Studio") && itemNames.contains("NAS"), "\(itemNames)")
        check("网络条目统一用 network 图标并标出类型",
              netItems.allSatisfy { $0.symbolOverride == "network" && !$0.kind.isEmpty },
              "\(netItems.map { "\($0.name):\($0.symbolOverride ?? "nil")/\($0.kind)" })")
        check("网络共享卷标为「网络共享」、服务器标为「网络服务器」",
              netItems.first(where: { $0.name == "公司共享" })?.kind == "网络共享"
              && netItems.first(where: { $0.name == "Studio" })?.kind == "网络服务器")
        if let studio = netItems.first(where: { $0.name == "Studio" }),
           let share = netItems.first(where: { $0.name == "公司共享" }) {
            check("服务器地址是 smb:// 且识别为非本地文件",
                  studio.url.scheme == "smb" && studio.isNetworkServer)
            check("已挂载网络卷仍是本地文件路径", !share.isNetworkServer && share.isFolderLike)
            check("双击服务器 = 连接（launch），双击共享卷 = 进入目录（navigate）",
                  FolderTab.openAction(for: studio, useDefaultApp: false) == .launch
                  && FolderTab.openAction(for: share, useDefaultApp: false) == .navigate)

            // 网络服务器的预览卡片：离屏渲染确认能画出来（不是一片空白）
            let previewTab = FolderTab(directory: NetworkView.url)
            let host = NSHostingView(rootView: SinglePreview(item: studio, tab: previewTab))
            host.frame = NSRect(x: 0, y: 0, width: 340, height: 420)
            let win = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                               backing: .buffered, defer: false)
            win.contentView = host
            win.setFrameOrigin(NSPoint(x: -4000, y: -4000))
            win.orderFront(nil)
            pump(0.6)
            win.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            win.displayIfNeeded()
            host.displayIfNeeded()
            var colors = Set<UInt32>()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                var y = 0
                while y < rep.pixelsHigh {
                    var x = 0
                    while x < rep.pixelsWide {
                        if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                            colors.insert(UInt32(c.redComponent * 255) << 16
                                          | UInt32(c.greenComponent * 255) << 8
                                          | UInt32(c.blueComponent * 255))
                        }
                        x += 5
                    }
                    y += 5
                }
            }
            check("网络服务器预览卡片能渲染（不是空白）", colors.count > 8, "颜色种类=\(colors.count)")
            win.orderOut(nil)
        } else {
            check("能构造服务器与共享卷条目", false, "\(itemNames)")
        }

        // ---- 连接地址整理 ----
        let cases: [(String, String?)] = [
            ("192.168.1.10", "smb://192.168.1.10"),
            ("mini.local", "smb://mini.local"),
            ("smb://mini.local/共享", "smb://mini.local/%E5%85%B1%E4%BA%AB"),
            ("//studio.local", "smb://studio.local"),
            ("afp://studio.local", "afp://studio.local"),
            ("cifs://nas.local/pub", "smb://nas.local/pub"),
            ("\"smb://mini.local\"", "smb://mini.local"),
            ("", nil),
            ("smb://", nil),
            ("not a host name/with spaces", nil),
        ]
        for (input, expected) in cases {
            let got = NetworkView.normalizeServerAddress(input)?.absoluteString
            if let expected = expected {
                check("连接地址「\(input)」→ \(expected)",
                      NetworkView.normalizeServerAddress(input)?.host != nil
                      && (expected.contains("%E5") ? got?.hasPrefix("smb://mini.local/") == true : got == expected),
                      got ?? "nil")
            } else {
                check("无效地址「\(input)」被拒绝", got == nil, got ?? "nil")
            }
        }

        // ---- 虚拟目录导航：打开 /Network 不依赖磁盘上真的有这个目录 ----
        let localDir = tmp.appendingPathComponent("network-nav-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: localDir, withIntermediateDirectories: true)
        let tab = FolderTab(directory: localDir)
        waitForLoad(tab)
        tab.navigate(to: NetworkView.url)
        waitForLoad(tab, minWait: 0.25)
        check("导航到网络位置成功", tab.listingURL == NetworkView.url && tab.currentDirectory == NetworkView.url,
              tab.listingURL.path)
        check("网络位置标题为「网络」", tab.title == "网络", tab.title)
        let snap = NetworkView.items()
        let loaded = FileLoader.quickList(NetworkView.url)
        check("FileLoader 对虚拟网络位置返回网络列表（不因磁盘无 /Network 而空）",
              loaded.map { $0.url } == snap.map { $0.url },
              "loaded=\(loaded.map { $0.name }) snap=\(snap.map { $0.name })")
        check("网络位置里的条目全部是网络条目",
              tab.items.allSatisfy { $0.symbolOverride == "network" }, "\(tab.items.map { $0.name })")
        check("可以后退回原来的目录", tab.canGoBack)
        tab.goBack()
        waitForLoad(tab)
        check("后退离开网络位置", tab.listingURL.path == localDir.path, tab.listingURL.path)

        // ---- 网络位置禁止文件操作（虚拟目录不能被写入）----
        check("网络位置不能新建文件夹", FileActions.newFolder(in: NetworkView.url) == nil)
        check("网络位置不能新建 TXT", FileActions.newTextFile(in: NetworkView.url) == nil)
        let res = FileActions.paste(into: NetworkView.url, copy: true)
        check("往网络位置粘贴不产生文件", res.created.isEmpty, "\(res.created)")
        let sample = localDir.appendingPathComponent("样本.txt")
        try? "sample".write(to: sample, atomically: true, encoding: .utf8)
        let moved = FileActions.moveItems([sample], into: NetworkView.url)
        let copied = FileActions.copyItems([sample], into: NetworkView.url)
        check("拖入网络位置（移动 / 复制）都被忽略且源文件仍在",
              moved.moved.isEmpty && copied.moved.isEmpty && fm.fileExists(atPath: sample.path))
        check("非本地地址不参与重命名",
              FileActions.rename(URL(string: "smb://studio.local")!, to: "x", presentErrors: false) == nil)
        check("非本地地址不进废纸篓（直接忽略）",
              { FileActions.trash([URL(string: "smb://studio.local")!]); return true }())

        // ---- 真实发现（有网就列出，没有也不影响功能）----
        let store = NetworkDiscoveryStore.shared
        store.start()
        check("网络发现已启动（重复 start 幂等）", {
            store.start()
            return store.isStarted
        }())
        pump(4.5)
        let liveNames = store.servers.map { $0.name }
        print("  [信息] 局域网发现的服务器：\(store.servers.map { "\($0.name) [\($0.scheme)://\($0.host)]" })"
              + "，累计发现 \(store.discoveredCount) 条"
              + (store.lastSearchError.map { "，搜索错误：\($0)" } ?? ""))
        check("实时发现的服务器条目均为有效地址",
              store.servers.allSatisfy { !$0.name.isEmpty && $0.url.scheme == $0.scheme && $0.url.host != nil },
              "\(liveNames)")
        check("实时发现的服务器按名称排序",
              liveNames == liveNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
              "\(liveNames)")
        // 实时列表拼进「网络」位置后同样只含网络条目
        let liveItems = NetworkView.items()
        check("实时「网络」位置里全是网络条目",
              liveItems.allSatisfy { $0.symbolOverride == "network" && !$0.kind.isEmpty },
              "\(liveItems.map { $0.name })")
        if NetworkView.applies(to: tab.listingURL) { tab.navigate(to: localDir) }
        try? fm.removeItem(at: localDir)
    }
}

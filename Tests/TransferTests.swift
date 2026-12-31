import AppKit
import Combine
import SwiftUI
import Darwin

// MARK: - 传输进度 / 速度 / 完成提示 / 自动刷新

extension SelfTests {
    func testTransferProgressAndRefresh() {
        print("\n=== 48. 传输进度 / 速度 / 完成提示 / 自动刷新 ===")
        let fm = FileManager.default
        let root = tmp.appendingPathComponent("transfer-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // --- 格式化 ---
        check("字节格式化 B", TransferFormat.bytes(512) == "512 B", TransferFormat.bytes(512))
        check("字节格式化 KB", TransferFormat.bytes(1536) == "1.5 KB", TransferFormat.bytes(1536))
        check("字节格式化 MB", TransferFormat.bytes(5 * 1024 * 1024) == "5.0 MB",
              TransferFormat.bytes(5 * 1024 * 1024))
        check("速度格式化", TransferFormat.speed(12 * 1024 * 1024) == "12.0 MB/s",
              TransferFormat.speed(12 * 1024 * 1024))
        check("百分比格式化", TransferFormat.percent(0.256) == "26%", TransferFormat.percent(0.256))
        check("耗时格式化（秒）", TransferFormat.duration(1.24) == "1.2 秒", TransferFormat.duration(1.24))
        check("耗时格式化（分）", TransferFormat.duration(65) == "1 分 5 秒", TransferFormat.duration(65))

        // --- 测速器 ---
        var meter = SpeedMeter(window: 1)
        check("测速器初始为 0", meter.record(time: 100, bytes: 0) == 0)
        let s1 = meter.record(time: 101, bytes: 10_000_000)
        check("测速器按字节/时间算速度", abs(s1 - 10_000_000) < 1, "\(s1)")
        let s2 = meter.record(time: 102, bytes: 30_000_000)
        check("测速器按窗口滑动到近 1 秒", abs(s2 - 20_000_000) < 1, "\(s2)")

        // --- 进度状态（纯模型） ---
        var jstate = TransferJobState(title: "正在复制 3 项", operation: .copy)
        check("初始进度为 0", jstate.fraction == 0 && jstate.percentText == "0%")
        check("空总量不算出 NaN", !jstate.fraction.isNaN)
        jstate.totalBytes = 1000
        jstate.completedBytes = 250
        check("按字节算进度", abs(jstate.fraction - 0.25) < 0.0001 && jstate.percentText == "25%")
        var jstate2 = TransferJobState(title: "正在移动", operation: .move)
        jstate2.totalItems = 4
        jstate2.completedItems = 1
        check("全是空文件时按条目算进度", abs(jstate2.fraction - 0.25) < 0.0001, "\(jstate2.fraction)")
        let job = TransferJob(operation: .copy, itemCount: 1, singleName: "a.txt")
        job.apply(TransferProgressUpdate(totalBytes: 2000, totalItems: 1, completedBytes: 500,
                                         completedItems: 0, currentName: "a.txt", bytesPerSecond: 1234))
        check("任务标题带操作与名字", job.state.title == "正在复制「a.txt」", job.state.title)
        check("任务收到进度后进入运行态",
              job.state.phase == .running && abs(job.state.fraction - 0.25) < 0.0001)
        check("任务保存速度值", job.state.bytesPerSecond == 1234)
        var jobChanged = false
        let sub = job.objectWillChange.sink { jobChanged = true }
        job.apply(TransferProgressUpdate(totalBytes: 3000, totalItems: 1, completedBytes: 1000,
                                         completedItems: 0, currentName: "b.txt", bytesPerSecond: 2000))
        _ = sub
        check("任务进度更新会通知界面重绘（进度条不会停在 0%）", jobChanged)

        // --- 引擎：分块复制（关掉 clone 强制走读写路径，验证进度上报） ---
        let chunkSrc = root.appendingPathComponent("big.bin")
        let chunkDst = root.appendingPathComponent("big-copy.bin")
        let payload = Data(repeating: 0x5A, count: 3_300_000)
        fm.createFile(atPath: chunkSrc.path, contents: payload,
                      attributes: [.posixPermissions: 0o640])
        let xattrName = "com.finderx.transfer.test"
        let xattrVal = Data("keep-me".utf8)
        _ = xattrName.withCString { n in
            xattrVal.withUnsafeBytes { setxattr(chunkSrc.path, n, $0.baseAddress, xattrVal.count, 0, 0) }
        }
        TransferEngine.allowClone = false
        var reports: [TransferProgressUpdate] = []
        let tracker = TransferProgressTracker(urls: [chunkSrc], throttle: 0, callback: { reports.append($0) })
        do {
            try TransferEngine.copyItem(from: chunkSrc, to: chunkDst, reporter: tracker)
        } catch {
            check("分块复制不报错", false, error.localizedDescription)
        }
        tracker.finish()
        check("分块复制：产出多帧进度", reports.count >= 4, "\(reports.count) 帧")
        check("分块复制：进度单调不减",
              zip(reports, reports.dropFirst()).allSatisfy { $0.completedBytes <= $1.completedBytes })
        check("分块复制：最终字节数等于文件大小",
              reports.last?.completedBytes == Int64(payload.count),
              "\(reports.last?.completedBytes ?? -1) / \(payload.count)")
        check("分块复制：有非零速度上报", reports.contains { $0.bytesPerSecond > 0 })
        check("分块复制：总字节等于文件大小", reports.first?.totalBytes == Int64(payload.count))
        check("分块复制：内容一致", (try? Data(contentsOf: chunkDst)) == payload)
        check("分块复制：保留权限",
              ((try? fm.attributesOfItem(atPath: chunkDst.path))?[.posixPermissions] as? Int) == 0o640,
              "\(String(describing: (try? fm.attributesOfItem(atPath: chunkDst.path))?[.posixPermissions]))")
        let gotXattr = xattrName.withCString { n in getxattr(chunkDst.path, n, nil, 0, 0, 0) }
        check("分块复制：保留扩展属性", gotXattr == xattrVal.count, "\(gotXattr)")

        // --- 引擎：整棵目录复制（分块路径 + clone 路径） ---
        let dirSrc = root.appendingPathComponent("tree-src")
        try? fm.createDirectory(at: dirSrc.appendingPathComponent("sub/empty"),
                                withIntermediateDirectories: true)
        try? Data(repeating: 0x11, count: 1_200_000)
            .write(to: dirSrc.appendingPathComponent("sub/one.dat"))
        try? "hello".write(to: dirSrc.appendingPathComponent("note.txt"),
                           atomically: true, encoding: .utf8)
        let dirDstChunk = root.appendingPathComponent("tree-chunk")
        var dirReports: [TransferProgressUpdate] = []
        let dirTracker = TransferProgressTracker(urls: [dirSrc], throttle: 0, callback: { dirReports.append($0) })
        do {
            try TransferEngine.copyItem(from: dirSrc, to: dirDstChunk, reporter: dirTracker)
        } catch {
            check("分块复制目录不报错", false, error.localizedDescription)
        }
        dirTracker.finish()
        check("分块复制目录：子文件在",
              fm.fileExists(atPath: dirDstChunk.appendingPathComponent("sub/one.dat").path))
        check("分块复制目录：空目录也在",
              fm.fileExists(atPath: dirDstChunk.appendingPathComponent("sub/empty").path))
        check("分块复制目录：内容一致",
              (try? Data(contentsOf: dirDstChunk.appendingPathComponent("sub/one.dat")))
                == (try? Data(contentsOf: dirSrc.appendingPathComponent("sub/one.dat"))))
        let dirMeasured = TransferEngine.measure([dirSrc])
        check("目录计量：字节/条目",
              dirMeasured.bytes == 1_200_005 && dirMeasured.items == 5, "\(dirMeasured)")
        check("分块复制目录：进度到总量",
              dirReports.last?.completedBytes == dirMeasured.bytes
                && dirReports.last?.completedItems == dirMeasured.items,
              "\(String(describing: dirReports.last)) vs \(dirMeasured)")
        TransferEngine.allowClone = true
        let dirDstClone = root.appendingPathComponent("tree-clone")
        do {
            try TransferEngine.copyItem(from: dirSrc, to: dirDstClone, reporter: nil)
        } catch {
            check("clone 复制目录不报错", false, error.localizedDescription)
        }
        check("clone 复制目录：内容一致",
              (try? Data(contentsOf: dirDstClone.appendingPathComponent("sub/one.dat")))
                == (try? Data(contentsOf: dirSrc.appendingPathComponent("sub/one.dat"))))

        // --- 引擎：同卷移动 ---
        let mvSrc = root.appendingPathComponent("move-me.txt")
        let mvDst = root.appendingPathComponent("moved.txt")
        try? "move".write(to: mvSrc, atomically: true, encoding: .utf8)
        var mvReports: [TransferProgressUpdate] = []
        let mvTracker = TransferProgressTracker(urls: [mvSrc], throttle: 0, callback: { mvReports.append($0) })
        do {
            try TransferEngine.moveItem(from: mvSrc, to: mvDst, reporter: mvTracker)
        } catch {
            check("移动不报错", false, error.localizedDescription)
        }
        mvTracker.finish()
        check("移动：源消失目标出现",
              !fm.fileExists(atPath: mvSrc.path) && fm.fileExists(atPath: mvDst.path))
        check("移动：进度完成到总量",
              mvReports.last?.completedBytes == 4 && mvReports.last?.completedItems == 1)

        // --- 核心粘贴带进度回调（同步） ---
        let pSrc = root.appendingPathComponent("paste-src")
        let pDst = root.appendingPathComponent("paste-dst")
        try? fm.createDirectory(at: pSrc, withIntermediateDirectories: true)
        try? fm.createDirectory(at: pDst, withIntermediateDirectories: true)
        let pf = pSrc.appendingPathComponent("doc.txt")
        try? "doc".write(to: pf, atomically: true, encoding: .utf8)
        var pasteReports: [TransferProgressUpdate] = []
        let pr = FileActions.executePaste(plan: FileActions.PastePlan(urls: [pf], copy: true),
                                          into: pDst, presentErrors: false,
                                          progress: { pasteReports.append($0) })
        check("同步粘贴：带进度回调产出数据", !pasteReports.isEmpty && pr.created.count == 1)
        check("同步粘贴：进度含总量", pasteReports.first?.totalBytes == 3,
              "\(String(describing: pasteReports.first))")
        check("同步粘贴：结果记录搬运字节", pr.bytesMoved == 3, "\(pr.bytesMoved)")

        // --- 取消令牌：分块复制中途取消（清理半成品、源文件不动） ---
        let cancel = TransferCancellation()
        check("取消令牌初始未取消", !cancel.isCancelled)
        let cancelSrc = root.appendingPathComponent("cancel-src.bin")
        let cancelDst = root.appendingPathComponent("cancel-dst.bin")
        let cancelSize = 4_200_000
        fm.createFile(atPath: cancelSrc.path, contents: Data(repeating: 0x7A, count: cancelSize))
        TransferEngine.allowClone = false
        var cancelUpdates: [TransferProgressUpdate] = []
        let cancelTracker = TransferProgressTracker(urls: [cancelSrc], throttle: 0, cancellation: cancel,
                                                    callback: { update in
            cancelUpdates.append(update)
            if update.completedBytes > 0 { cancel.cancel() }
        })
        var gotCancelledError = false
        do {
            try TransferEngine.copyItem(from: cancelSrc, to: cancelDst,
                                        reporter: cancelTracker, cancellation: cancel)
        } catch is TransferCancelledError {
            gotCancelledError = true
        } catch {
            check("中途取消不报其它错误", false, error.localizedDescription)
        }
        cancelTracker.finish()
        TransferEngine.allowClone = true
        check("取消令牌置位后 isCancelled=true", cancel.isCancelled)
        check("分块复制可在中途取消", gotCancelledError)
        check("中途取消后目标不留半成品", !fm.fileExists(atPath: cancelDst.path))
        check("中途取消后源文件完好", fm.fileExists(atPath: cancelSrc.path)
              && ((try? fm.attributesOfItem(atPath: cancelSrc.path))?[.size] as? Int) == cancelSize)
        check("中途取消前已上报过部分进度",
              cancelUpdates.contains { $0.completedBytes > 0 && $0.completedBytes < Int64(cancelSize) })

        // --- 预取消：核心粘贴直接返回 cancelled、不动磁盘 ---
        let preCancel = TransferCancellation()
        preCancel.cancel()
        let preSrc = root.appendingPathComponent("pre-cancel.txt")
        let preDst = root.appendingPathComponent("pre-cancel-dst")
        try? fm.createDirectory(at: preDst, withIntermediateDirectories: true)
        try? "keep".write(to: preSrc, atomically: true, encoding: .utf8)
        let preResult = FileActions.executePaste(plan: FileActions.PastePlan(urls: [preSrc], copy: true),
                                                 into: preDst, presentErrors: false,
                                                 progress: nil, cancellation: preCancel)
        check("已取消的粘贴直接返回 cancelled", preResult.cancelled && preResult.created.isEmpty)
        check("已取消的粘贴不产生任何文件",
              ((try? fm.contentsOfDirectory(atPath: preDst.path))?.isEmpty ?? false)
              && fm.fileExists(atPath: preSrc.path))

        // --- 任务对象取消状态 ---
        let cancelJob = TransferJob(operation: .copy, itemCount: 1, singleName: "x.bin")
        check("任务初始不是取消中", !cancelJob.state.isCancelling && !cancelJob.cancellation.isCancelled)
        cancelJob.cancel()
        check("点取消后任务进入取消中", cancelJob.state.isCancelling && cancelJob.cancellation.isCancelled)

        // --- 传输中心：复制粘贴 → 任务结束 + 完成提示 + 目标标签自动刷新 ---
        let center = TransferCenter.shared
        center.runSynchronouslyForTest = true
        defer {
            center.runSynchronouslyForTest = false
            center.resetForTest()
            FileActions.clearCutState()
            NSPasteboard.general.clearContents()
        }
        center.resetForTest()
        FileActions.clearCutState()

        let dirA = root.appendingPathComponent("A")
        let dirB = root.appendingPathComponent("B")
        try? fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        let fileA = dirA.appendingPathComponent("from-a.txt")
        try? "hello transfer".write(to: fileA, atomically: true, encoding: .utf8)
        let prefs = WindowPrefs(prefs: Prefs(fileURL: root.appendingPathComponent("cfg.json")))
        let tabA = FolderTab(directory: dirA)
        let tabB = FolderTab(directory: dirB)
        waitForLoad(tabA, minWait: 0.2)
        waitForLoad(tabB, minWait: 0.2)
        let state = TabState(tabs: [tabA, tabB], selectedIndex: 1, prefs: prefs)
        check("准备：B 标签初始为空", tabB.displayed.isEmpty)

        FileActions.copyFileURLs([fileA])
        let copyJob = state.performPasteInteractive(into: dirB)
        check("复制粘贴：创建了传输任务", copyJob != nil)
        check("复制粘贴：完成后任务列表清空", center.jobs.isEmpty)
        check("复制粘贴：目标文件已写入",
              fm.fileExists(atPath: dirB.appendingPathComponent("from-a.txt").path))
        check("复制粘贴：目标标签自动刷新出新文件",
              tabB.displayed.contains { $0.name == "from-a.txt" },
              tabB.displayed.map { $0.name }.joined(separator: ","))
        if let n = center.notices.last {
            check("复制粘贴：弹出成功提示", n.style == .success && n.title.contains("已复制"), n.title)
            check("复制粘贴：提示含大小与耗时", n.detail.contains("14 B") && n.detail.contains("秒"), n.detail)
        } else {
            check("复制粘贴：弹出成功提示", false, "没有提示")
        }

        // --- 剪切粘贴 → 目标刷新 + 源刷新 + 剪切状态清空 ---
        center.resetForTest()
        let fileA2 = dirA.appendingPathComponent("cut-me.txt")
        try? "cut".write(to: fileA2, atomically: true, encoding: .utf8)
        tabA.reload(force: true)
        pump(0.1)
        check("准备：A 标签能看到待剪切文件", tabA.displayed.contains { $0.name == "cut-me.txt" })
        FileActions.cutFileURLs([fileA2])
        check("准备：剪切后是待移动状态", FileActions.isPendingCut(fileA2))
        let cutJob = state.performPasteInteractive(into: dirB)
        check("剪切粘贴：创建了传输任务", cutJob != nil)
        check("剪切粘贴：源文件已移走", !fm.fileExists(atPath: fileA2.path))
        check("剪切粘贴：目标文件出现",
              fm.fileExists(atPath: dirB.appendingPathComponent("cut-me.txt").path))
        check("剪切粘贴：目标标签自动刷新",
              tabB.displayed.contains { $0.name == "cut-me.txt" },
              tabB.displayed.map { $0.name }.joined(separator: ","))
        check("剪切粘贴：源标签自动刷新（不再显示被移走的文件）",
              !tabA.displayed.contains { $0.name == "cut-me.txt" },
              tabA.displayed.map { $0.name }.joined(separator: ","))
        check("剪切粘贴：待移动状态已清空",
              !FileActions.hasLivePendingCut() && !FileActions.isPendingCut(fileA2))
        check("剪切粘贴：完成提示是移动", center.notices.last?.title.contains("已移动") == true,
              center.notices.last?.title ?? "无")

        // --- 拖动移动 → 目标标签刷新 + 完成提示 + 回调收到结果 ---
        center.resetForTest()
        let dragSrcDir = root.appendingPathComponent("drag-src")
        let dragDstDir = root.appendingPathComponent("drag-dst")
        try? fm.createDirectory(at: dragSrcDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dragDstDir, withIntermediateDirectories: true)
        let dragFile = dragSrcDir.appendingPathComponent("drag-me.txt")
        try? "drag".write(to: dragFile, atomically: true, encoding: .utf8)
        let dragTabSrc = FolderTab(directory: dragSrcDir)
        let dragTabDst = FolderTab(directory: dragDstDir)
        waitForLoad(dragTabSrc, minWait: 0.2)
        waitForLoad(dragTabDst, minWait: 0.2)
        let dragState = TabState(tabs: [dragTabSrc, dragTabDst], selectedIndex: 1, prefs: prefs)
        var callbackResult: FileActions.DropResult?
        let dragJob = center.startDrop(urls: [dragFile], into: dragDstDir, copying: false,
                                       owner: dragState) { result in callbackResult = result }
        check("拖动移动：创建了传输任务", dragJob != nil)
        check("拖动移动：源文件已移走", !fm.fileExists(atPath: dragFile.path))
        check("拖动移动：目标标签自动刷新",
              dragTabDst.displayed.contains { $0.name == "drag-me.txt" },
              dragTabDst.displayed.map { $0.name }.joined(separator: ","))
        check("拖动移动：源标签自动刷新",
              !dragTabSrc.displayed.contains { $0.name == "drag-me.txt" },
              dragTabSrc.displayed.map { $0.name }.joined(separator: ","))
        check("拖动移动：完成回调收到结果", callbackResult?.moved.count == 1)
        check("拖动移动：完成提示是移动", center.notices.last?.title.contains("已移动") == true,
              center.notices.last?.title ?? "无")

        // --- 拖入复制 + 失败提示 ---
        center.resetForTest()
        let dropCopyTab = FolderTab(directory: dirB)
        waitForLoad(dropCopyTab, minWait: 0.2)
        let dropCopyState = TabState(tabs: [dropCopyTab], selectedIndex: 0, prefs: prefs)
        let extFile = root.appendingPathComponent("external.txt")
        try? "ext".write(to: extFile, atomically: true, encoding: .utf8)
        _ = center.startDrop(urls: [extFile], into: dirB, copying: true, owner: dropCopyState)
        check("拖入复制：目标标签刷新出文件",
              dropCopyTab.displayed.contains { $0.name == "external.txt" },
              dropCopyTab.displayed.map { $0.name }.joined(separator: ","))
        check("拖入复制：提示为已复制", center.notices.last?.title.contains("已复制") == true,
              center.notices.last?.title ?? "无")

        center.resetForTest()
        let missing = root.appendingPathComponent("no-such-file.txt")
        _ = center.startDrop(urls: [missing], into: dirB, copying: true, owner: dropCopyState)
        check("失败传输：弹出失败提示", center.notices.last?.style == .failure,
              center.notices.last?.title ?? "无")

        // --- 传输中心取消：任务清理 + 取消提示 + 不产生文件 ---
        center.resetForTest()
        let cancelDropFile = root.appendingPathComponent("cancel-drop.txt")
        try? "cancel me".write(to: cancelDropFile, atomically: true, encoding: .utf8)
        center.onJobCreatedForTest = { job in job.cancel() }
        let cancelDropJob = center.startDrop(urls: [cancelDropFile], into: dirB,
                                             copying: true, owner: dropCopyState)
        center.onJobCreatedForTest = nil
        check("取消：创建了任务", cancelDropJob != nil)
        check("取消：任务从进行中列表移除", center.jobs.isEmpty)
        check("取消：目标没有产生文件",
              !fm.fileExists(atPath: dirB.appendingPathComponent("cancel-drop.txt").path))
        check("取消：源文件保持原样", fm.fileExists(atPath: cancelDropFile.path))
        if let cn = center.notices.last {
            check("取消：弹出取消提示", cn.style == .cancelled && cn.title.contains("已取消"),
                  "\(cn.style) / \(cn.title)")
        } else {
            check("取消：弹出取消提示", false, "没有提示")
        }

        // --- 提示可关闭 ---
        if let notice = center.notices.last {
            center.dismissNotice(notice.id)
            check("提示可被关闭", center.notices.isEmpty)
        }

        // --- 离屏渲染：进度卡 / 完成提示真的能画出来 ---
        let card = TransferJobCard(state: TransferJobState(
            title: "正在复制 3 项", operation: .copy, phase: .running,
            totalBytes: 3_000_000, completedBytes: 1_500_000,
            totalItems: 3, completedItems: 1, currentName: "big-file.bin",
            bytesPerSecond: 12_000_000), onCancel: {})
        let host = NSHostingView(rootView: VStack(spacing: 8) {
            card
            TransferNoticeBanner(notice: TransferNotice(title: "已复制 1 项「a.txt」",
                                                        detail: "1.5 MB · 0.50 秒", style: .success),
                                 onDismiss: {})
        }.padding(10))
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                           backing: .buffered, defer: false)
        win.contentView = host
        win.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        win.orderFront(nil)
        pump(0.4)
        win.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        win.displayIfNeeded()
        host.displayIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            var colors = Set<UInt32>()
            var accentPixels = 0
            var greenPixels = 0
            var y = 0
            while y < rep.pixelsHigh {
                var x = 0
                while x < rep.pixelsWide {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                        let r = UInt32(c.redComponent * 255)
                        let g = UInt32(c.greenComponent * 255)
                        let b = UInt32(c.blueComponent * 255)
                        colors.insert(r << 16 | g << 8 | b)
                        if b > r + 30 && b > 120 { accentPixels += 1 }
                        if g > r + 30 && g > 120 { greenPixels += 1 }
                    }
                    x += 2
                }
                y += 2
            }
            check("进度卡离屏渲染出多种颜色（不是空白）", colors.count > 20, "\(colors.count) 色")
            check("进度卡上画出了主题蓝（进度条/图标）", accentPixels > 20, "\(accentPixels) px")
            check("完成提示上画出了绿色勾", greenPixels > 10, "\(greenPixels) px")
            if let out = ProcessInfo.processInfo.environment["FX_TRANSFER_PNG"], !out.isEmpty {
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: out))
                    print("  📷 传输进度卡渲染图已存: \(out)")
                }
            }
        } else {
            check("进度卡离屏渲染能拿到位图", false)
        }
        win.orderOut(nil)
    }
}

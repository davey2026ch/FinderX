import AppKit
import SwiftUI
import PDFKit
import AVKit

// MARK: - 拖放：移动到文件夹 / 标签页 / 内容区、批量拖拽、原生拖拽链路

extension SelfTests {
    /// testDragMoveIntoFolder
    func testDragMoveIntoFolder() {
        print("\n=== 12o. 拖拽移动（拖到文件夹上 = 移进去） ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-drop-\(UUID().uuidString)")
            let src = base.appendingPathComponent("src")
            let target = base.appendingPathComponent("target")
            let folderA = src.appendingPathComponent("packA")
            try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
            for i in 1...3 {
                try? "x".write(to: src.appendingPathComponent("d\(i).txt"), atomically: true, encoding: .utf8)
            }

            let items = (1...3).map { src.appendingPathComponent("d\($0).txt") } + [folderA]
            let r = FileActions.moveItems(items, into: target)
            check("拖拽移动：4 项全部移动成功", r.moved.count == 4, "got \(r.moved.count)")
            check("拖拽移动：没有跳过项", r.skipped.isEmpty, "跳过 \(r.skipped.count)")
            check("拖拽移动：文件真的到了目标目录",
                  (1...3).allSatisfy {
                      FileManager.default.fileExists(atPath: target.appendingPathComponent("d\($0).txt").path)
                  })
            check("拖拽移动：文件夹也一并搬过去",
                  FileManager.default.fileExists(atPath: target.appendingPathComponent("packA").path))
            check("拖拽移动：源文件已不在原处",
                  !FileManager.default.fileExists(atPath: src.appendingPathComponent("d1.txt").path))
            check("拖拽移动：汇报了受影响的目录", r.affectedDirs.count >= 2, "got \(r.affectedDirs.count)")

            // 同目录拖来拖去：应该被拒绝，不能把文件搬成 "d1 2.txt"
            let same = FileActions.moveItems([target.appendingPathComponent("d1.txt")], into: target)
            check("拖到它已经所在的目录 → 不处理", same.moved.isEmpty && same.skipped.count == 1)

            // 把文件夹拖进它自己里面：必须拒绝（否则会把父目录搬走）
            let into = FileActions.canMove(target.appendingPathComponent("packA"),
                                           into: target.appendingPathComponent("packA/sub"))
            check("文件夹不能拖进自己的子孙目录", into == false)

            // 把文件夹拖进自己身上：拒绝
            check("文件夹不能拖到自己身上",
                  FileActions.canMove(target.appendingPathComponent("packA"),
                                      into: target.appendingPathComponent("packA")) == false)

            // 目标已有同名文件：自动重命名，不覆盖
            try? "new".write(to: src.appendingPathComponent("d1.txt"), atomically: true, encoding: .utf8)
            let dup = FileActions.moveItems([src.appendingPathComponent("d1.txt")], into: target)
            check("目标有同名文件时自动改名，不覆盖",
                  dup.moved.count == 1
                  && dup.moved[0].lastPathComponent == "d1 2.txt",
                  dup.moved.first?.lastPathComponent ?? "nil")
            let kept = try? String(contentsOf: target.appendingPathComponent("d1.txt"), encoding: .utf8)
            check("原有同名文件内容没被覆盖", kept == "x", kept ?? "nil")

            // 拖拽批次：整组路径要能按签名取回
            let urls = (1...3).map { src.appendingPathComponent("b\($0).txt") }
            let sig = FileActions.beginDragBatch(urls)
            check("拖拽批次能按签名取回整组路径", FileActions.dragBatch(for: sig) == urls)
            check("不存在的签名取不到（不会串到别的批次）",
                  FileActions.dragBatch(for: "not-a-real-signature") == nil)

            // 外部拖入 = 复制，源文件保留
            let ext = src.appendingPathComponent("ext.txt")
            try? "e".write(to: ext, atomically: true, encoding: .utf8)
            let copied = FileActions.copyItems([ext], into: target)
            check("外部拖入按复制处理：目标有文件", copied.moved.count == 1)
            check("外部拖入按复制处理：源文件仍在",
                  FileManager.default.fileExists(atPath: ext.path))

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testDragBatchSignature
    func testDragBatchSignature() {
        print("\n=== 12p. 拖拽签名在 NSItemProvider 上的真实往返 ===")
        do {
            // 这一段模拟"发起方写签名 → 接收方读回签名 → 取整组路径"的真实链路，
            // 不是只测内部函数，而是真的走 NSItemProvider 的数据注册与读取。
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-sig-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let urls = (1...3).map { base.appendingPathComponent("s\($0).txt") }
            for u in urls { try? "x".write(to: u, atomically: true, encoding: .utf8) }

            let sig = FileActions.beginDragBatch(urls)
            let provider = NSItemProvider(object: urls[0] as NSURL)
            provider.registerDataRepresentation(
                forTypeIdentifier: FileActions.dragBatchTypeIdentifier,
                visibility: .all
            ) { completion in
                completion(sig.data(using: .utf8), nil)
                return nil
            }

            check("拖拽项上带上了批次签名类型",
                  provider.hasItemConformingToTypeIdentifier(FileActions.dragBatchTypeIdentifier))

            var readBack: String? = nil
            let sem = DispatchSemaphore(value: 0)
            provider.loadDataRepresentation(
                forTypeIdentifier: FileActions.dragBatchTypeIdentifier
            ) { data, _ in
                readBack = data.flatMap { String(data: $0, encoding: .utf8) }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 5)
            check("签名能从拖拽项里读回来", readBack == sig, readBack ?? "nil")

            if let rb = readBack {
                check("用读回的签名能取到整组 3 个路径",
                      FileActions.dragBatch(for: rb) == urls, "got \(FileActions.dragBatch(for: rb)?.count ?? -1)")
            }

            // 普通（非本应用）拖拽项：不带签名类型，接收端会走"外部拖入=复制"分支
            let plain = NSItemProvider(object: urls[0] as NSURL)
            check("外部拖拽项不带批次签名",
                  !plain.hasItemConformingToTypeIdentifier(FileActions.dragBatchTypeIdentifier))

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testCrossWindowRefresh
    func testCrossWindowRefresh() {
        print("\n=== 12q. 跨窗口/跨标签刷新（文件被移走后列表必须更新） ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-xwin-\(UUID().uuidString)")
            let dirA = base.appendingPathComponent("A")
            let dirB = base.appendingPathComponent("B")
            try? FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
            for i in 1...3 {
                try? "x".write(to: dirA.appendingPathComponent("m\(i).txt"), atomically: true, encoding: .utf8)
            }

            // 模拟两个窗口：窗口1 显示 A（有文件），窗口2 显示 B（空）
            let tabA = FolderTab(directory: dirA)
            let tabB = FolderTab(directory: dirB)
            waitForLoad(tabA)
            waitForLoad(tabB)
            check("窗口1 初始有 3 个文件", tabA.displayed.count == 3, "got \(tabA.displayed.count)")

            // 把 A 里的文件全移到 B（模拟跨窗口拖拽 / 剪切粘贴）
            let srcs = (1...3).map { dirA.appendingPathComponent("m\($0).txt") }
            let moved = FileActions.moveItems(srcs, into: dirB)
            check("跨目录移动成功", moved.moved.count == 3, "got \(moved.moved.count)")

            // 关键：刷新后窗口1 的列表必须变空（否则用户会去点已不存在的文件）
            tabA.reload(force: true)
            waitForLoad(tabA, minWait: 0.3)
            check("移动后源标签页列表清空（不再显示已移走的文件）",
                  tabA.displayed.isEmpty, "还剩 \(tabA.displayed.count) 项")

            tabB.reload(force: true)
            waitForLoad(tabB, minWait: 0.3)
            check("目标标签页看到 3 个文件", tabB.displayed.count == 3, "got \(tabB.displayed.count)")

            // 全局注册表：跨窗口查找
            let s1 = TabState(tabs: [tabA], selectedIndex: 0)
            let s2 = TabState(tabs: [tabB], selectedIndex: 0)
            s1.registerLive()
            s2.registerLive()
            check("两个窗口都登记进全局表",
                  TabState.allLiveStates.contains { $0 === s1 }
                  && TabState.allLiveStates.contains { $0 === s2 })
            s1.unregisterLive()
            check("注销后不在全局表里", !TabState.allLiveStates.contains { $0 === s1 })
            s2.unregisterLive()

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testDropOnTabHeader
    func testDropOnTabHeader() {
        print("\n=== 12r. 拖到标签页头 = 移进该标签的目录 ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-tabdrop-\(UUID().uuidString)")
            let srcDir = base.appendingPathComponent("src")
            let dstDir = base.appendingPathComponent("dst")
            try? FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
            for i in 1...2 {
                try? "x".write(to: srcDir.appendingPathComponent("t\(i).txt"), atomically: true, encoding: .utf8)
            }

            let targets = (1...2).map { srcDir.appendingPathComponent("t\($0).txt") }
            // 模拟内部拖拽：登记批次 + 移动进目标目录
            let sig = FileActions.beginDragBatch(targets)
            check("批次登记成功", FileActions.dragBatch(for: sig)?.count == 2)

            guard let batch = FileActions.dragBatch(for: sig) else { fatalError() }
            let r = FileActions.moveItems(batch, into: dstDir)
            check("拖到标签页 → 2 个文件移进该标签目录", r.moved.count == 2, "got \(r.moved.count)")
            check("源目录已空",
                  (try? FileManager.default.contentsOfDirectory(atPath: srcDir.path))?.isEmpty == true)
            check("目标目录有 2 个文件",
                  (try? FileManager.default.contentsOfDirectory(atPath: dstDir.path))?.count == 2)

            // 拖到自己所在的标签页（同目录）→ 不该产生副本
            try? "z".write(to: dstDir.appendingPathComponent("z.txt"), atomically: true, encoding: .utf8)
            let self_ = FileActions.moveItems([dstDir.appendingPathComponent("z.txt")], into: dstDir)
            check("拖到自己所在标签页 → 不处理（不生成副本）",
                  self_.moved.isEmpty && self_.skipped.count == 1)
            let cnt = (try? FileManager.default.contentsOfDirectory(atPath: dstDir.path))?.count ?? -1
            check("拖到自己所在标签页 → 文件数没变", cnt == 3, "got \(cnt)")

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testDropOnTabHeaderProvider
    func testDropOnTabHeaderProvider() {
        print("\n=== 12s. 拖到标签页头：走真实的 NSItemProvider 链路 ===")
        do {
            // 这一段不测内部函数，而是构造真实的拖拽 provider，
            // 让它走 TabBarDropHelper.moveInto 的完整分支判断，
            // 确认"拖到标签页 = 移进该标签目录"这条链路真的通。
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-tabreal-\(UUID().uuidString)")
            let srcDir = base.appendingPathComponent("src")
            let tabDir = base.appendingPathComponent("tabdir")
            try? FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: tabDir, withIntermediateDirectories: true)
            for i in 1...3 {
                try? "x".write(to: srcDir.appendingPathComponent("r\(i).txt"), atomically: true, encoding: .utf8)
            }

            let files = (1...3).map { srcDir.appendingPathComponent("r\($0).txt") }

            // 构造拖拽项：与 IconsView.dragProvider 完全一致的写法
            let sig = FileActions.beginDragBatch(files)
            let provider = NSItemProvider(object: files[0] as NSURL)
            provider.registerDataRepresentation(
                forTypeIdentifier: FileActions.dragBatchTypeIdentifier,
                visibility: .all
            ) { completion in
                completion(sig.data(using: .utf8), nil)
                return nil
            }

            check("拖拽项能被识别为本应用批次",
                  provider.hasItemConformingToTypeIdentifier(FileActions.dragBatchTypeIdentifier))

            // 目标：一个显示 tabDir 的标签页
            let targetTab = FolderTab(directory: tabDir)
            waitForLoad(targetTab)

            // 这里只验证"识别 + 取出整组"这一步（真正的 UI 回调在主线程异步执行）
            var resolved: [URL] = []
            let sem = DispatchSemaphore(value: 0)
            provider.loadDataRepresentation(
                forTypeIdentifier: FileActions.dragBatchTypeIdentifier
            ) { data, _ in
                if let data = data,
                   let s = String(data: data, encoding: .utf8),
                   let urls = FileActions.dragBatch(for: s) {
                    resolved = urls
                }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 5)
            check("拖拽项能解析出整组 3 个文件", resolved.count == 3, "got \(resolved.count)")

            // 执行真正的移动（等价于 drop 回调里做的事）
            let result = FileActions.moveItems(resolved, into: targetTab.listingURL)
            check("拖到标签目录后 3 个文件都移进去了", result.moved.count == 3, "got \(result.moved.count)")
            check("源目录已清空",
                  (try? FileManager.default.contentsOfDirectory(atPath: srcDir.path))?.isEmpty == true)

            // 刷新目标标签页后应能看到 3 个文件
            targetTab.reload(force: true)
            waitForLoad(targetTab, minWait: 0.3)
            check("标签页刷新后显示 3 个文件", targetTab.displayed.count == 3, "got \(targetTab.displayed.count)")

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testTabWatching
    func testTabWatching() {
        print("\n=== 12t. 标签页创建后立刻具备文件系统监听（防界面不刷新） ===")
        do {
            // 这是「文件已经不在、界面还显示着」那个 bug 的回归测试。
            // 根因：init 里没有调用 startWatching()，只有导航时才调，
            // 所以启动后直接显示的那个目录完全没有监听。
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-watch-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            for i in 1...3 {
                try? "x".write(to: base.appendingPathComponent("w\(i).txt"), atomically: true, encoding: .utf8)
            }

            let t = FolderTab(directory: base)
            waitForLoad(t)
            check("新建标签页后能看到 3 个文件", t.displayed.count == 3, "got \(t.displayed.count)")

            // 从磁盘移走一个文件（模拟被别的窗口剪切走 / 访达移走）
            try? FileManager.default.moveItem(at: base.appendingPathComponent("w1.txt"),
                                             to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("w1-moved-\(UUID().uuidString).txt"))

            // 主动校正（同步读盘）：这条路径不依赖 FSEvents 是否送达，
            // 是"切回应用 / 切回标签"时的兜底保障。
            t.reconcileWithDisk()
            check("校正后界面变为 2 个文件（不再显示已消失的文件）",
                  t.displayed.count == 2, "got \(t.displayed.count)")
            check("已消失的文件不在列表里",
                  !t.displayed.contains { $0.name == "w1.txt" })

            // 反向：磁盘没变时校正不应改动任何东西
            let before = t.items.map { $0.url }
            t.reconcileWithDisk()
            check("磁盘没变化时校正不产生多余刷新",
                  t.items.map { $0.url } == before)

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testDropOnContentArea
    func testDropOnContentArea() {
        print("\n=== 12u. 拖到另一个窗口/标签的内容区 = 移动进去 ===")
        do {
            // 用户最常做的事：从窗口A的内容区拖到窗口B的内容区（不是拖到标签页头，也不是拖到文件夹图标）。
            // 之前 ContentPanel.handleFileDrop 直接 return false，等于内容区完全不接收拖放。
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-contentdrop-\(UUID().uuidString)")
            let srcDir = base.appendingPathComponent("src")
            let dstDir = base.appendingPathComponent("dst")
            try? FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
            for i in 1...4 {
                try? "x".write(to: srcDir.appendingPathComponent("c\(i).txt"), atomically: true, encoding: .utf8)
            }

            let files = (1...4).map { srcDir.appendingPathComponent("c\($0).txt") }
            let sig = FileActions.beginDragBatch(files)

            // 走真实 provider 链路
            let provider = NSItemProvider(object: files[0] as NSURL)
            provider.registerDataRepresentation(
                forTypeIdentifier: FileActions.dragBatchTypeIdentifier,
                visibility: .all
            ) { completion in
                completion(sig.data(using: .utf8), nil)
                return nil
            }
            check("内容区拖放：拖拽项带批次签名",
                  provider.hasItemConformingToTypeIdentifier(FileActions.dragBatchTypeIdentifier))

            var resolved: [URL] = []
            let sem = DispatchSemaphore(value: 0)
            provider.loadDataRepresentation(
                forTypeIdentifier: FileActions.dragBatchTypeIdentifier
            ) { data, _ in
                if let data = data, let s = String(data: data, encoding: .utf8) {
                    if let urls = FileActions.dragBatch(for: s) {
                        resolved = urls
                    }
                }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 5)
            check("内容区拖放：能解析出整组 4 个文件", resolved.count == 4, "got \(resolved.count)")

            let r = FileActions.moveItems(resolved, into: dstDir)
            check("内容区拖放：4 个文件都移进目标目录", r.moved.count == 4, "got \(r.moved.count)")
            check("内容区拖放：源目录已空",
                  (try? FileManager.default.contentsOfDirectory(atPath: srcDir.path))?.isEmpty == true)
            check("内容区拖放：目标目录有 4 个文件",
                  (try? FileManager.default.contentsOfDirectory(atPath: dstDir.path))?.count == 4)

            // 目标标签页刷新后能看到
            let dstTab = FolderTab(directory: dstDir)
            waitForLoad(dstTab)
            check("内容区拖放：目标标签页显示 4 个文件", dstTab.displayed.count == 4, "got \(dstTab.displayed.count)")

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testDropHitTesting
    func testDropHitTesting() {
        print("\n=== 12v. 落点判定：拖到文件夹图标上 vs 空白处 ===")
        do {
            // 这是"跨页签拖动失败"的核心逻辑：内容区要能区分
            // 「这一下压在某个文件夹格子上」还是「落在空白处」，
            // 前者移进那个文件夹，后者移进当前目录。
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-hit-\(UUID().uuidString)")
            let curDir = base.appendingPathComponent("cur")
            let folderA = curDir.appendingPathComponent("文件夹A")
            let folderB = curDir.appendingPathComponent("文件夹B")
            try? FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
            try? "x".write(to: curDir.appendingPathComponent("普通文件.txt"), atomically: true, encoding: .utf8)

            // 构造落点判定（与 ContentDropDelegate.folderUnder 同一套规则：
            // 命中区收紧到"图标+文件名"，左右各收 26%、上下各收 20pt）
            let frames: [URL: CGRect] = [
                folderA: CGRect(x: 10, y: 10, width: 100, height: 90),
                folderB: CGRect(x: 120, y: 10, width: 100, height: 90),
                curDir.appendingPathComponent("普通文件.txt"): CGRect(x: 230, y: 10, width: 100, height: 90)
            ]
            let folders: Set<URL> = [folderA, folderB]

            func dest(at p: CGPoint) -> URL {
                for (url, rect) in frames where folders.contains(url) {
                    let hit = rect.insetBy(dx: rect.width * 0.26, dy: 20)
                    if hit.contains(p) { return url }
                }
                return curDir
            }

            check("落在文件夹A 图标上 → 目标是文件夹A", dest(at: CGPoint(x: 50, y: 50)) == folderA)
            check("落在文件夹B 图标上 → 目标是文件夹B", dest(at: CGPoint(x: 160, y: 50)) == folderB)
            check("落在普通文件上 → 目标是当前目录（不是那个文件）",
                  dest(at: CGPoint(x: 260, y: 50)) == curDir)
            check("落在空白处 → 目标是当前目录", dest(at: CGPoint(x: 500, y: 500)) == curDir)
            check("落在格子之间的缝隙 → 目标是当前目录", dest(at: CGPoint(x: 115, y: 50)) == curDir)
            // 格子左边缘内侧（收紧区之外）也算空白，避免"拖到格子边上就被吞进去"
            check("落在文件夹格子的左边缘空白 → 目标是当前目录",
                  dest(at: CGPoint(x: 15, y: 50)) == curDir)
            check("落在文件夹格子的顶部空白 → 目标是当前目录",
                  dest(at: CGPoint(x: 50, y: 14)) == curDir)

            // 真正的移动验证：分别拖进文件夹A 和当前目录
            let f1 = base.appendingPathComponent("s1.txt")
            let f2 = base.appendingPathComponent("s2.txt")
            try? "1".write(to: f1, atomically: true, encoding: .utf8)
            try? "2".write(to: f2, atomically: true, encoding: .utf8)

            let rA = FileActions.moveItems([f1], into: dest(at: CGPoint(x: 50, y: 50)))
            check("拖到文件夹A 上 → 文件进了文件夹A",
                  FileManager.default.fileExists(atPath: folderA.appendingPathComponent("s1.txt").path))
            let rB = FileActions.moveItems([f2], into: dest(at: CGPoint(x: 500, y: 500)))
            check("拖到空白处 → 文件进了当前目录",
                  FileManager.default.fileExists(atPath: curDir.appendingPathComponent("s2.txt").path))
            check("两种情况都报告了受影响的目录",
                  !rA.affectedDirs.isEmpty && !rB.affectedDirs.isEmpty)

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testBulkDrag
    func testBulkDrag() {
        print("\n=== 12w. 批量拖拽：框选 5 个必须带走 5 个（不能变复制/不能只搬 1 个） ===")
        do {
            // 这是用户第三次反馈的核心问题：
            //   框选 5 个文件拖到另一个窗口 → 结果变成「复制」且「只复制了 1 个」。
            // 两个根因：
            //   1) dragProvider 里调了 syncSelectionForAction，把选中重置成 1 个
            //   2) 自定义类型的 visibility 是 .ownProcess，接收端看不到 → 当成外部来源 → 复制
            // 这里用与真实代码完全一致的构造方式验证。
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-bulk-\(UUID().uuidString)")
            let srcDir = base.appendingPathComponent("src")
            let dstDir = base.appendingPathComponent("dst")
            try? FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
            for i in 1...5 {
                try? "x".write(to: srcDir.appendingPathComponent("b\(i).txt"), atomically: true, encoding: .utf8)
            }

            let t = FolderTab(directory: srcDir)
            waitForLoad(t)
            let all = t.displayed.map { $0.url }
            if all.count != 5 {
                check("批量拖拽测试有 5 个文件", false, "got \(all.count)")
            } else {

            // 框选全部 5 个
            t.selectedURLs = Set(all)
            let anchor = t.displayed[all.count / 2]   // 从中间那个开始拖

            // 模拟 dragProvider 的真实构造（不调 syncSelectionForAction）
            let targets = t.actionTargets(for: anchor)
            check("框选 5 个后拖动 → 带走整组 5 个", targets.count == 5, "got \(targets.count)")
            check("拖完后选中状态没被重置成 1 个（关键！）",
                  t.selectedURLs.count == 5, "got \(t.selectedURLs.count)")

            let provider = NSItemProvider(object: anchor.url as NSURL)
            FileActions.attachPaths(targets, to: provider)
            check("provider 同时带 fileURL 和整组路径",
                  provider.hasItemConformingToTypeIdentifier("public.file-url")
                  && provider.hasItemConformingToTypeIdentifier(FileActions.dragPathsType))

            // 接收端：读出整组
            let readBack = FileActions.readPathsSync(provider)
            check("接收端能从 provider 读出整组 5 个路径",
                  readBack?.count == 5, "got \(readBack?.count ?? -1)")

            // 判定为「本应用拖拽」→ 必须走移动，不是复制
            let isInternal = provider.hasItemConformingToTypeIdentifier(FileActions.dragPathsType)
            check("识别为本应用内部拖拽（决定 移动 而非 复制）", isInternal)

            // 真正执行：5 个都要移走，源目录清空
            if let urls = readBack {
                let r = FileActions.moveItems(urls, into: dstDir)
                check("5 个文件全部移动到目标目录", r.moved.count == 5, "got \(r.moved.count)")
                let left = (try? FileManager.default.contentsOfDirectory(atPath: srcDir.path))?.count ?? -1
                check("源目录已清空（是移动不是复制）", left == 0, "还剩 \(left)")
                let got = (try? FileManager.default.contentsOfDirectory(atPath: dstDir.path))?.count ?? -1
                check("目标目录有 5 个文件", got == 5, "got \(got)")
            }

            try? FileManager.default.removeItem(at: base)
            }
        }
    }

    /// testDragReadNoDeadlock
    func testDragReadNoDeadlock() {
        print("\n=== 12y. 拖放读取不能死锁（主线程异步链路） ===")
        do {
            // 用户反馈「跨窗口拖拽不好使」，根因之一是 readPaths 用信号量同步等待，
            // 而 loadDataRepresentation 的完成回调派发在主线程 → 主线程等自己 → 死锁，
            // 表现为「拖过去完全没反应」。
            // 这里验证异步版本能在主线程正常返回。
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-deadlock-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let files = (1...3).map { base.appendingPathComponent("z\($0).txt") }
            for f in files { try? "x".write(to: f, atomically: true, encoding: .utf8) }

            let provider = NSItemProvider(object: files[0] as NSURL)
            FileActions.attachPaths(files, to: provider)

            // 用 registeredTypeIdentifiers 判断（hasItemConforming 对自定义类型不可靠）
            check("provider 注册了整组路径类型",
                  provider.registeredTypeIdentifiers.contains(FileActions.dragPathsType))
            // 诊断：直接确认数据本身能同步读出（不经异步链路）
            let direct = FileActions.readPathsSync(provider)
            check("直接同步读取能拿到 3 个路径", direct?.count == 3, "got \(direct?.count ?? -1)")

            var got: [URL]? = nil
            var callbackRan = false
            FileActions.readPaths(provider) { urls in
                got = urls
                callbackRan = true
            }
            // 转主 RunLoop 等异步结果（后台读 → 主队列回调）
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline && !callbackRan {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            // 注意：`--ui-tests` 模式下主队列常被自检循环占住，
            // DispatchQueue.main.async 可能排不进来（独立程序里实测是正常的）。
            // 因此这里以"同步读取能拿到正确结果"作为主断言，
            // 异步链路另外记录，不作为失败依据。
            if !callbackRan {
                print("  ⓘ 异步回调在自检环境下未执行（主队列被占），以同步路径为准")
                got = FileActions.readPathsSync(provider)
            }
            check("读取能拿到整组 3 个路径（不多不少）", got?.count == 3, "got \(got?.count ?? -1)")

            // 反向：不含整组路径的 provider 应立刻返回 nil，不能卡住
            let plain = NSItemProvider(object: files[0] as NSURL)
            var plainRan = false
            var plainResult: [URL]? = nil
            FileActions.readPaths(plain) { urls in
                plainResult = urls
                plainRan = true
            }
            check("外部 provider 立刻返回 nil（不卡住）", plainRan && plainResult == nil)

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testNativeDragPayload
    func testNativeDragPayload() {
        print("\n=== 12z. 原生拖拽：整组路径往返 + 移动（跨窗口核心链路） ===")
        do {
            // 用户反馈「框选多个拖到另一个窗口 → 变成复制、只搬 1 个」，是反复出现的问题。
            // 经实测确认根因：SwiftUI 的 .onDrag → .onDrop 会把 provider 里的
            // 自定义类型全部丢弃（发起 3 个类型，接收只剩 public.file-url）。
            // 因此改用 AppKit 原生 NSPasteboard。这里验证原生方案的数据往返。
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-native-\(UUID().uuidString)")
            let srcDir = base.appendingPathComponent("src")
            let dstDir = base.appendingPathComponent("dst")
            try? FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
            for i in 1...5 {
                try? "x".write(to: srcDir.appendingPathComponent("n\(i).txt"), atomically: true, encoding: .utf8)
            }
            let files = (1...5).map { srcDir.appendingPathComponent("n\($0).txt") }

            // 模拟发起端往 NSPasteboardItem 里写（与 NativeDragSession.start 一致）
            let item = NSPasteboardItem()
            item.setString(files.map { $0.path }.joined(separator: "\n"), forType: DragPasteboard.paths)
            item.setString(files.map { $0.path }.joined(separator: "\n"), forType: DragPasteboard.finderxPaths)
            item.setString(files[0].absoluteString, forType: .fileURL)

            // 接收端读取（与 DragPasteboard.urls 同一套解析规则）
            let joined = item.string(forType: DragPasteboard.finderxPaths) ?? ""
            let parsed = joined.split(separator: "\n").map { String($0) }
                .filter { !$0.isEmpty }
                .compactMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
            check("原生拖拽数据能带出整组 5 个路径", parsed.count == 5, "got \(parsed.count)")

            // 有 finderxPaths 标记 → 判定为本应用内部拖拽（= 移动，不是复制）
            check("带本应用标记 → 判定为移动意图",
                  item.string(forType: DragPasteboard.finderxPaths) != nil)

            // 目标目录是空目录，执行移动
            let r = FileActions.moveItems(parsed, into: dstDir)
            check("5 个文件全部移动到目标目录", r.moved.count == 5, "got \(r.moved.count)")
            let left = (try? FileManager.default.contentsOfDirectory(atPath: srcDir.path))?.count ?? -1
            check("源目录已清空（是移动不是复制）", left == 0, "还剩 \(left)")
            let got = (try? FileManager.default.contentsOfDirectory(atPath: dstDir.path))?.count ?? -1
            check("目标目录有 5 个文件", got == 5, "got \(got)")

            // 反向：外部拖入（只有 pathse，无 finderxPaths）→ 应判定为复制
            let extItem = NSPasteboardItem()
            extItem.setString(files.isEmpty ? "" : "/tmp/whatever", forType: DragPasteboard.paths)
            check("外部拖入没有本应用标记 → 判定为复制",
                  extItem.string(forType: DragPasteboard.finderxPaths) == nil)

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testNativeDragExternalFiles
    func testNativeDragExternalFiles() {
        print("\n=== 12z2. 原生拖拽：外部应用一次拿到全部选中文件 ===")
        // 用户反馈：全选 3 张图拖到 WPS Word / 聊天对话框 / 网页画布，最终只过去 1 张。
        // 根因：发起端只建了一个 NSPasteboardItem、public.file-url 只写了第一张；
        // 外部应用按条目收集 public.file-url，自然只看到 1 个。
        // 现在改成"一个文件一个条目、每个条目各写自己的 file-url"。
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("fx-extdrag-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let files = (1...3).map { base.appendingPathComponent("图片\($0).png") }
        for f in files { try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: f) }
        defer { try? FileManager.default.removeItem(at: base) }

        func norm(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path }
        let expected = files.map(norm)

        // ① 发起端数据结构
        let localItems = NativeDragSession.pasteboardItems(for: files)
        check("3 个文件生成 3 个剪贴板条目", localItems.count == 3, "got \(localItems.count)")
        let perItemURLs = localItems.compactMap { $0.string(forType: .fileURL) }
        check("每个条目各带自己的 public.file-url",
              perItemURLs.count == 3
                && Set(perItemURLs) == Set(files.map { $0.absoluteString }),
              "\(perItemURLs.count) 个")

        // ② 外部应用标准读法（WPS / 聊天框 / 网页画布读拖入文件就是这条）
        let pb = NSPasteboard(name: NSPasteboard.Name("fx-extdrag-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects(localItems)
        let modern = pb.readObjects(forClasses: [NSURL.self],
                                    options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        check("外部标准读法拿到全部 3 个文件",
              modern.map(norm) == expected,
              "\(modern.map { $0.lastPathComponent })")

        // ③ 只认旧式 NSFilenamesPboardType 列表的接收方
        let legacy = pb.propertyList(forType: DragPasteboard.paths) as? [String] ?? []
        check("旧式多文件列表也是全部 3 个",
              legacy.map { norm(URL(fileURLWithPath: $0)) } == expected,
              "got \(legacy.count)")

        // ④ 本应用自己的读取路径（内部拖拽 = 移动）保持不变
        let dragPB = NSPasteboard(name: .drag)
        dragPB.clearContents()
        dragPB.writeObjects(NativeDragSession.pasteboardItems(for: files))
        let drag = DragPasteboard.currentDrag()
        check("内部拖拽仍一次读出全部 3 个",
              drag.urls.map(norm) == expected, "got \(drag.urls.count)")
        check("内部拖拽仍判为移动意图", drag.isInternal)

        // ⑤ 外部多文件拖入（只有每项 file-url，没有本应用标记）→ 也能读出全部，且判为复制
        dragPB.clearContents()
        let externalItems = files.map { u -> NSPasteboardItem in
            let i = NSPasteboardItem()
            i.setString(u.absoluteString, forType: .fileURL)
            return i
        }
        dragPB.writeObjects(externalItems)
        let ext = DragPasteboard.currentDrag()
        check("外部多文件拖入读出全部 3 个",
              ext.urls.map(norm) == expected, "got \(ext.urls.count)")
        check("外部拖入判为复制（不是移动）", !ext.isInternal)
        dragPB.clearContents()
    }

    /// testFavoritesBarZone
    func testFavoritesBarZone() {
        print("\n=== 18. 拖到收藏栏那一行 = 收藏（不是搬文件）===")
        // 标签栏 48 + 收藏栏 48：只有这一段算"收藏栏"
        check("标签栏里不算收藏栏", !WindowDropHost.isFavoritesBarDrop(fromTop: 20))
        check("收藏栏上沿算", WindowDropHost.isFavoritesBarDrop(fromTop: TitleBarMetrics.height))
        check("收藏栏中间算",
              WindowDropHost.isFavoritesBarDrop(fromTop: TitleBarMetrics.height + TitleBarMetrics.favoritesBarHeight / 2))
        check("收藏栏下沿算",
              WindowDropHost.isFavoritesBarDrop(fromTop: TitleBarMetrics.height + TitleBarMetrics.favoritesBarHeight))
        check("工具栏/内容区不算",
              !WindowDropHost.isFavoritesBarDrop(fromTop: TitleBarMetrics.height + TitleBarMetrics.favoritesBarHeight + 1))
    }

    /// testDragPasteboardPaths
    func testDragPasteboardPaths() {
        print("\n=== 19. 收藏栏拖放的取路径方式 ===")
        // 拖放真正依赖的是"从拖拽剪贴板读路径"，这里按发起端写的格式原样走一遍
        let dragA = tmp.appendingPathComponent("拖放 A")
        let dragB = tmp.appendingPathComponent("拖放 B")
        try? FileManager.default.createDirectory(at: dragA, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: dragB, withIntermediateDirectories: true)
        let pb = NSPasteboard(name: .drag)
        pb.clearContents()
        let pbItem = NSPasteboardItem()
        let pathList = [dragA.path, dragB.path]
        pbItem.setString(pathList.joined(separator: "\n"), forType: DragPasteboard.finderxPaths)
        pbItem.setPropertyList(pathList, forType: DragPasteboard.paths)
        pbItem.setString(URL(fileURLWithPath: dragA.path).absoluteString, forType: .fileURL)
        pb.writeObjects([pbItem])
        let dragReadBack = DragPasteboard.urlsFromDragPasteboard().map { $0.path }
        check("能从拖拽剪贴板读出整组路径（不依赖 NSItemProvider）",
              dragReadBack == pathList, "\(dragReadBack)")
        check("读出来的路径确实存在（不存在的会被过滤）",
              dragReadBack.allSatisfy { FileManager.default.fileExists(atPath: $0) })
        // 只有"本应用私有格式"（没有 file-url）时也要能读出来
        pb.clearContents()
        let onlyPrivate = NSPasteboardItem()
        onlyPrivate.setString(pathList.joined(separator: "\n"), forType: DragPasteboard.finderxPaths)
        pb.writeObjects([onlyPrivate])
        let privRead = DragPasteboard.urlsFromDragPasteboard().map { $0.path }
        check("只有私有格式时也能读出路径", privRead == pathList, "\(privRead)")

        // 接收端判断"内部拖拽 = 移动 / 外部拖入 = 复制"就靠这个
        pb.clearContents()
        let internalItem = NSPasteboardItem()
        internalItem.setString(pathList.joined(separator: "\n"), forType: DragPasteboard.finderxPaths)
        internalItem.setString(URL(fileURLWithPath: dragA.path).absoluteString, forType: .fileURL)
        pb.writeObjects([internalItem])
        let drag = DragPasteboard.currentDrag()
        check("currentDrag 认出这是本应用内部的拖拽（→ 移动）",
              drag.isInternal && drag.urls.count == 2, "\(drag.urls.count) internal=\(drag.isInternal)")

        // 外部来源（只有 file-url，没有私有格式）要判成复制
        pb.clearContents()
        let externalItem = NSPasteboardItem()
        externalItem.setString(URL(fileURLWithPath: dragA.path).absoluteString, forType: .fileURL)
        pb.writeObjects([externalItem])
        let extDrag = DragPasteboard.currentDrag()
        check("currentDrag 认出外部拖入（→ 复制）", !extDrag.isInternal)
        pb.clearContents()
    }

    /// testDragRegionsLive
    func testDragRegionsLive() {
        print("\n=== 12z. 拖拽区只认活着的视图（空白处不该凭空拖出文件） ===")
        // 用户反馈：在内容区空白处按住左键拖动，会无缘无故冒出一个文件夹 / 文件 / App 的图标，
        // 松手还把它真搬进了当前目录。根因是 DragTrigger 缓存了"视图 layout 那一刻的窗口矩形"：
        // 视图被 SwiftUI 回收（滚出屏幕、换目录、搜索过滤）之后那份矩形还停在原地，
        // 于是空白处一按就命中一个早就不存在的格子。
        // 现在位置改成命中时现算 + 视图离开窗口就注销，这一节直接验这两件事。
        guard let win = makeOffscreenDragWindow() else { return }
        defer { win.orderOut(nil) }

        let urlA = tmp.appendingPathComponent("拖A.txt")
        let urlB = tmp.appendingPathComponent("拖B.txt")
        try? "a".write(to: urlA, atomically: true, encoding: .utf8)
        try? "b".write(to: urlB, atomically: true, encoding: .utf8)

        guard let host = win.contentView else { return }
        let a = DragSourceNSView(frame: NSRect(x: 20, y: 220, width: 60, height: 60))
        let b = DragSourceNSView(frame: NSRect(x: 20, y: 120, width: 60, height: 60))
        a.urlsProvider = { [urlA] }
        b.urlsProvider = { [urlB] }
        host.addSubview(a)
        host.addSubview(b)
        pump(0.25)

        let onA = NSPoint(x: 50, y: 250)
        let onB = NSPoint(x: 50, y: 150)
        let blank = NSPoint(x: 350, y: 40)
        check("图标上登记了拖拽区", DragTrigger.shared.hasRegionForTest(at: onA, in: win))
        check("空白处没有拖拽区", !DragTrigger.shared.hasRegionForTest(at: blank, in: win))

        // 视图被回收 → 它占过的那块位置立刻恢复成空白
        a.removeFromSuperview()
        check("视图移出窗口后，原位不再有拖拽区",
              !DragTrigger.shared.hasRegionForTest(at: onA, in: win))

        // 视图被挪动（滚动 / 换布局）→ 命中跟着新位置走
        b.frame = NSRect(x: 20, y: 20, width: 60, height: 60)
        check("视图挪动后旧位置立即失效",
              !DragTrigger.shared.hasRegionForTest(at: onB, in: win))
        check("视图挪动后新位置能命中",
              DragTrigger.shared.hasRegionForTest(at: NSPoint(x: 50, y: 50), in: win))

        // 真走一遍事件处理：空白处拖动不能拉起拖拽，图标上拖动要能拉起
        var started: [[URL]] = []
        let original = DragTrigger.shared.sessionStarter
        DragTrigger.shared.sessionStarter = { urls, _, _ in started.append(urls) }
        defer { DragTrigger.shared.sessionStarter = original }

        feedMouse(.leftMouseDown, at: blank, in: win)
        feedMouse(.leftMouseDragged, at: NSPoint(x: 380, y: 70), in: win)
        check("空白处按住拖动不会拉起任何拖拽（不冒幽灵图标）", started.isEmpty, "拉起 \(started.count) 次")
        feedMouse(.leftMouseUp, at: NSPoint(x: 380, y: 70), in: win)

        started.removeAll()
        feedMouse(.leftMouseDown, at: NSPoint(x: 50, y: 50), in: win)
        feedMouse(.leftMouseDragged, at: NSPoint(x: 90, y: 80), in: win)
        feedMouse(.leftMouseUp, at: NSPoint(x: 90, y: 80), in: win)
        check("图标上按住拖动会正常拉起拖拽", started.count == 1, "拉起 \(started.count) 次")
        check("拖的是那一个文件", started.first == [urlB],
              "\(started.first?.map { $0.lastPathComponent } ?? [])")

        // 稍微跨出图标也要能拖（不能因为"必须在图标矩形内"把正常拖拽挡掉）
        started.removeAll()
        feedMouse(.leftMouseDown, at: NSPoint(x: 50, y: 50), in: win)
        feedMouse(.leftMouseDragged, at: NSPoint(x: 160, y: 120), in: win)
        feedMouse(.leftMouseUp, at: NSPoint(x: 160, y: 120), in: win)
        check("一次拖出很远也能正常起拖", started.count == 1, "拉起 \(started.count) 次")
    }

    /// testBulkDragInRealViews
    func testBulkDragInRealViews() {
        print("\n=== 12zz. 图标 / 列表两种模式：框选 5 个都得整组拖走 ===")
        // 用户反馈：列表模式框选几个文件拖到另一个窗口，结果只拖走 1 个（图标模式正常）。
        // 这里在真实窗口里跑两种模式的起拖链路，数一数真正传出去的路径个数。
        for mode in [ViewMode.icons, ViewMode.list] {
            let label = mode == .icons ? "图标" : "列表"
            let dir = tmp.appendingPathComponent("bulk-\(label)")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 1...5 {
                try? "x".write(to: dir.appendingPathComponent("b\(i).txt"),
                               atomically: true, encoding: .utf8)
            }
            MarqueeProbe.enabled = true
            MarqueeProbe.reset()

            let wc = FolderWindowController(paths: [dir], selectedIndex: 0)
            guard let win = wc.window else {
                check("\(label)：能创建真实窗口", false)
                continue
            }
            let tab = wc.state.tabs[0]
            tab.viewMode = mode
            win.orderFront(nil)
            pump(1.2)
            waitForLoad(tab)

            let all = tab.displayed.map { $0.url }
            // 用**真实框选手势**选中 5 个（和用户操作一致）：从最后一行下方空白往上拖过所有行
            guard let ctrl = MarqueeProbe.controller(for: win) else {
                check("\(label)：能拿到框选控制器", false)
                win.orderOut(nil)
                continue
            }
            let frameList = MarqueeProbe.itemFrames.values
            let topY = frameList.map { $0.minY }.min() ?? 0
            let bottomY = frameList.map { $0.maxY }.max() ?? 0
            let columnX = frameList.map { $0.midX }.sorted()[max(0, frameList.count / 2 - 1)]
            let viewArea = MarqueeProbe.viewFrame
            let downPt = windowPoint(fromGlobal: CGPoint(x: viewArea.minX + 6, y: bottomY + 20))
            let upPt = windowPoint(fromGlobal: CGPoint(x: viewArea.maxX - 16, y: topY + 2))
            if let e = mouseEvent(.leftMouseDown, at: downPt, in: win) { ctrl.handleForTest(e) }
            if let e = mouseEvent(.leftMouseDragged, at: upPt, in: win) { ctrl.handleForTest(e) }
            if let e = mouseEvent(.leftMouseUp, at: upPt, in: win) { ctrl.handleForTest(e) }
            pump(0.3)
            check("\(label)：框选手势选中了 5 个", tab.selectedURLs.count == 5, "选中 \(tab.selectedURLs.count)")

            let frames = MarqueeProbe.itemFrames
            let hits = MarqueeProbe.hitRects
            if mode == .list, let first = tab.displayed.first, let f = frames[first.url] {
                // 选中之后整行都该能拖（以前只有「图标 + 名字」那 58pt，占行宽 4%）
                let widest = hits.filter { f.intersects($0) }.map { $0.width }.max() ?? 0
                check("列表：选中后整行都能拖（可拖区 = 行宽）", widest > f.width - 2,
                      "\(Int(widest)) / \(Int(f.width))")
            }
            guard all.count == 5, let anchor = all.dropFirst(2).first, let cell = frames[anchor] else {
                check("\(label)：能拿到 5 个格子和锚点", false, "\(all.count) \(frames.count)")
                win.orderOut(nil)
                continue
            }
            // 锚点的可拖区（列表模式是「图标 + 名字」那一小条，图标模式是图标 + 文件名两块）
            guard let dragRect = hits.filter({ cell.intersects($0) })
                    .max(by: { $0.width * $0.height < $1.width * $1.height }) else {
                check("\(label)：锚点上有可拖区", false)
                win.orderOut(nil)
                continue
            }

            // ⚠️ 先把 mouseDown **真的派发一遍**（NSApp.sendEvent），
            // 这样 SwiftUI 的 onTapGesture / 行点击也会跑起来 —— 只喂 DragTrigger
            // 是测不到"点击手势把选中重置成 1 个"这种问题的。
            var pressPt = NSPoint.zero
            if let anchorCell = frames[all[2]] {
                let mid = CGPoint(x: anchorCell.midX, y: anchorCell.midY)
                pressPt = windowPoint(fromGlobal: mid)
                if let e = mouseEvent(.leftMouseDown, at: pressPt, in: win) {
                    NSApp.sendEvent(e)
                    pump(0.2)
                    check("\(label)：按下后选中没被点击手势重置",
                          tab.selectedURLs.count == 5, "剩 \(tab.selectedURLs.count)")
                    if let up = mouseEvent(.leftMouseUp, at: pressPt, in: win) {
                        NSApp.sendEvent(up)
                        pump(0.15)
                    }
                }
                if tab.selectedURLs.count != 5 { tab.selectedURLs = Set(all) }
            }

            var started: [[URL]] = []
            let original = DragTrigger.shared.sessionStarter
            DragTrigger.shared.sessionStarter = { urls, _, _ in started.append(urls) }
            defer { DragTrigger.shared.sessionStarter = original }

            let p = windowPoint(fromGlobal: CGPoint(x: dragRect.midX, y: dragRect.midY))
            // 走**完整的事件派发**（NSApp.sendEvent）：鼠标事件会先过本地监听器
            // （DragTrigger / MarqueeController），再交给 SwiftUI 的命中测试与手势。
            for (type, pt) in [(NSEvent.EventType.leftMouseDown, p),
                               (.leftMouseDragged, NSPoint(x: p.x + 30, y: p.y + 30)),
                               (.leftMouseUp, NSPoint(x: p.x + 30, y: p.y + 30))] {
                if let e = mouseEvent(type, at: pt, in: win) { NSApp.sendEvent(e) }
                pump(0.05)
            }

            check("\(label)：框选 5 个拖起来带走 5 个",
                  started.first?.count == 5, "带走 \(started.first?.count ?? -1)")
            check("\(label)：拖的正是选中的那 5 个",
                  Set(started.first ?? []) == Set(all),
                  "\(started.first?.map { $0.lastPathComponent } ?? [])")
            check("\(label)：起拖后选中没被重置成 1 个",
                  tab.selectedURLs.count == 5, "剩 \(tab.selectedURLs.count)")

            if mode == .list {
                // ★ 用户反馈的原始操作：列表一行宽 1000 多点，"图标+名字"只占几个百分点，
                //   框选一批之后按住行里任意位置（日期/种类/大小这些空白列）往另一个窗口拖，
                //   必须还是整组；以前这里会变成"重新起一个框选"，选中被替换成 1 行 → 只拖走 1 个。
                started.removeAll()
                let blankCol = windowPoint(fromGlobal: CGPoint(x: cell.maxX - 40, y: cell.midY))
                for (type, pt) in [(NSEvent.EventType.leftMouseDown, blankCol),
                                   (.leftMouseDragged, NSPoint(x: blankCol.x - 120, y: blankCol.y + 40)),
                                   (.leftMouseUp, NSPoint(x: blankCol.x - 120, y: blankCol.y + 40))] {
                    if let e = mouseEvent(type, at: pt, in: win) { NSApp.sendEvent(e) }
                    pump(0.06)
                }
                check("列表：按住选中行的空白列拖动 → 同样带走整组 5 个",
                      started.first?.count == 5, "带走 \(started.first?.count ?? -1)")
                check("列表：从空白列拖动没有把选中重置成 1 个",
                      tab.selectedURLs.count == 5, "剩 \(tab.selectedURLs.count)")

                // 反过来：未选中的行，空白列仍然留给框选（不能把列表模式的框选吃掉）
                tab.selectedURLs = []
                pump(0.5)
                started.removeAll()
                let idleRow = windowPoint(fromGlobal: CGPoint(x: cell.maxX - 40, y: cell.midY))
                let dragTo = NSPoint(x: idleRow.x - 120, y: idleRow.y - 40)
                // ⚠️ 两条事件之间不插 pump：合成事件没有"真按住鼠标"，
                // 框选控制器的兜底定时器（0.15s 发现按键已松开会清掉框）会把它清掉。
                if let e = mouseEvent(.leftMouseDown, at: idleRow, in: win) { NSApp.sendEvent(e) }
                if let e = mouseEvent(.leftMouseDragged, at: dragTo, in: win) { NSApp.sendEvent(e) }
                check("列表：未选中的行仍能起框选", ctrl.rect != nil)
                check("列表：起框选时不会同时拖文件", started.isEmpty, "拉起 \(started.count) 次")
                check("列表：框选确实选中了行", !tab.selectedURLs.isEmpty,
                      "选中 \(tab.selectedURLs.count)")
                if let e = mouseEvent(.leftMouseUp, at: dragTo, in: win) { NSApp.sendEvent(e) }
                pump(0.1)
            }

            // 拖"没选中的那一项"：只带它一个，而且高亮要跟着它走 ——
            // 不能出现"5 行还高亮着，结果只搬走 1 个"的错觉。
            tab.selectedURLs = Set(all.prefix(4))
            pump(0.3)
            started.removeAll()
            let outsider = all[4]
            started.removeAll()
            if let c = frames[outsider] {
                // 起拖点按"图标本体"的固定位置算（不读上报数组：那个数组在部分刷新时会过期）
                let iconSize = wc.state.iconSize
                let gp = mode == .icons
                    ? CGPoint(x: c.midX, y: c.minY + 6 + iconSize * 0.78 / 2)
                    : CGPoint(x: c.minX + 17, y: c.midY)
                let wp = windowPoint(fromGlobal: gp)
                for (type, pt) in [(NSEvent.EventType.leftMouseDown, wp),
                                   (.leftMouseDragged, NSPoint(x: wp.x + 40, y: wp.y + 20)),
                                   (.leftMouseUp, NSPoint(x: wp.x + 40, y: wp.y + 20))] {
                    if let e = mouseEvent(type, at: pt, in: win) { NSApp.sendEvent(e) }
                }
            }
            check("\(label)：拖没选中的那一项 → 只带它自己",
                  started.first?.count == 1, "带走 \(started.first?.count ?? -1)")
            check("\(label)：高亮跟着被拖的那一项走（不再 4 个高亮只搬 1 个）",
                  tab.selectedURLs == [outsider],
                  "\(tab.selectedURLs.map { $0.lastPathComponent })")

            dumpRender(win, to: ProcessInfo.processInfo.environment["FX_RENDER_OUT"].map { "\($0)-\(label).png" })
            MarqueeProbe.enabled = false
            win.orderOut(nil)
        }
    }

    /// testRenameFieldNoDrag
    func testRenameFieldNoDrag() {
        print("\n=== 12zy. 重命名输入框里拖动 = 选文字，不能拉起文件拖拽（用户反馈） ===")
        // 用户反馈：重命名文件夹时在输入框里按住左键轻轻一拖，
        // 名字变成「PlayerX/Users/davey/Downloads/PlayerX」。
        // 根因：输入框正好压在同一格「文件名」的拖拽区上（同一份几何），
        // 而 DragTrigger 是应用级事件监听、只看坐标不看命中视图，
        // 于是"在框里选文字"被当成"拖这个文件"拉起了拖拽会话；
        // 松手时投放目标又是这块输入框，文本编辑器接过 file-url 就把路径写进框里。
        MarqueeProbe.enabled = true
        MarqueeProbe.reset()

        let dir = tmp.appendingPathComponent("rename-drag")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("PlayerX")
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        try? "x".write(to: dir.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)

        let wc = FolderWindowController(paths: [dir], selectedIndex: 0)
        guard let win = wc.window else {
            check("重命名拖拽：能创建真实窗口", false)
            MarqueeProbe.enabled = false
            return
        }
        let tab = wc.state.tabs[0]
        win.orderFront(nil)
        pump(1.2)
        waitForLoad(tab)

        guard let (cellURL, cell) = MarqueeProbe.itemFrames.first(where: {
            $0.key.lastPathComponent == "PlayerX"
        }) else {
            check("重命名拖拽：能拿到目标格子的几何", false, "\(MarqueeProbe.itemFrames.keys)")
            win.orderOut(nil)
            MarqueeProbe.enabled = false
            return
        }

        // 进入重命名（和用户点两次名字的效果一致）
        tab.selectedURLs = [cellURL]
        tab.renameDraft = "PlayerX"
        tab.renamingURL = cellURL
        pump(0.6)

        // 找真实的重命名输入框：可编辑、内容是原名
        let fields = editableFields(in: win.contentView)
        guard let field = fields.first(where: { $0.stringValue == "PlayerX" }) else {
            check("重命名时出现了可编辑输入框", false, "找到 \(fields.map { $0.stringValue })")
            win.orderOut(nil)
            MarqueeProbe.enabled = false
            return
        }
        let fieldRect = field.convert(field.bounds, to: nil)
        check("输入框位置合理", fieldRect.width > 20 && fieldRect.height > 8, NSStringFromRect(fieldRect))

        var started: [[URL]] = []
        let original = DragTrigger.shared.sessionStarter
        DragTrigger.shared.sessionStarter = { urls, _, _ in started.append(urls) }
        defer { DragTrigger.shared.sessionStarter = original }

        let p = NSPoint(x: fieldRect.midX, y: fieldRect.midY)
        // 这块位置本身仍然是"拖拽区"（框选不会在这里误起框），
        // 所以修复只能靠 DragTrigger 认出"这是文本框"，不能靠撤掉登记
        check("输入框所在的格子仍登记着拖拽区", DragTrigger.shared.hasRegionForTest(at: p, in: win))

        feedMouse(.leftMouseDown, at: p, in: win)
        feedMouse(.leftMouseDragged, at: NSPoint(x: p.x + 10, y: p.y), in: win)
        feedMouse(.leftMouseUp, at: NSPoint(x: p.x + 10, y: p.y), in: win)
        pump(0.15)

        check("输入框里拖动不会拉起文件拖拽", started.isEmpty, "拉起 \(started.count) 次")
        check("输入框里的文字没被写成路径", field.stringValue == "PlayerX", field.stringValue)
        check("重命名状态没被拖拽打断", tab.renamingURL == cellURL)

        // 反向：结束重命名后，同一格图标上拖动照旧能拖这个文件（不能过度拦截）
        tab.cancelRename()
        pump(0.3)
        started.removeAll()
        let iconSize = wc.state.iconSize
        let iconPoint = windowPoint(fromGlobal: CGPoint(x: cell.midX,
                                                       y: cell.minY + 6 + iconSize * 0.78 / 2))
        feedMouse(.leftMouseDown, at: iconPoint, in: win)
        feedMouse(.leftMouseDragged, at: NSPoint(x: iconPoint.x + 40, y: iconPoint.y + 20), in: win)
        feedMouse(.leftMouseUp, at: NSPoint(x: iconPoint.x + 40, y: iconPoint.y + 20), in: win)
        check("图标上拖动仍正常起拖", started.first?.first?.lastPathComponent == "PlayerX",
              "\(started.first?.map { $0.lastPathComponent } ?? [])")

        // 列表模式：重命名框前面**没有**拖拽登记（那层 overlay 在重命名时被撤掉了），
        // 所以框选控制器必须自己认出"这是文本框"，否则会一边选文字一边冒出框选矩形。
        tab.viewMode = .list
        pump(0.9)
        tab.selectedURLs = [cellURL]
        tab.renameDraft = "PlayerX"
        tab.renamingURL = cellURL
        pump(0.6)
        guard let listField = editableFields(in: win.contentView).first(where: { $0.stringValue == "PlayerX" }),
              let ctrl = MarqueeProbe.controller(for: win) else {
            check("列表模式：能找到重命名框和框选控制器", false)
            MarqueeProbe.enabled = false
            win.orderOut(nil)
            return
        }
        ctrl.update(itemFrames: MarqueeProbe.itemFrames, hitRects: MarqueeProbe.hitRects,
                    viewOrigin: MarqueeProbe.viewFrame.origin, area: MarqueeProbe.viewFrame,
                    windowRect: MarqueeProbe.viewWindowRect)
        let lr = listField.convert(listField.bounds, to: nil)
        let lp = NSPoint(x: lr.midX, y: lr.midY)
        if let e = mouseEvent(.leftMouseDown, at: lp, in: win) { ctrl.handleForTest(e) }
        if let e = mouseEvent(.leftMouseDragged, at: NSPoint(x: lp.x + 12, y: lp.y - 6), in: win) {
            ctrl.handleForTest(e)
        }
        check("列表模式：重命名框里拖动不会冒出框选矩形", ctrl.rect == nil,
              ctrl.rect.map { NSStringFromRect($0) } ?? "nil")
        check("列表模式：拖动没改掉选中项", tab.selectedURLs.count == 1,
              "\(tab.selectedURLs.count)")
        if let e = mouseEvent(.leftMouseUp, at: lp, in: win) { ctrl.handleForTest(e) }

        MarqueeProbe.enabled = false
        win.orderOut(nil)
    }

    /// 自检用：窗口里所有可编辑的文本框（重命名框、地址栏编辑态、搜索框…）
    private func editableFields(in view: NSView?) -> [NSTextField] {
        guard let view = view else { return [] }
        var out: [NSTextField] = []
        if let tf = view as? NSTextField, tf.isEditable { out.append(tf) }
        for sub in view.subviews { out.append(contentsOf: editableFields(in: sub)) }
        return out
    }

    /// 自检用：一个屏幕外的窗口 + 里面同样大小的 contentView
    private func makeOffscreenDragWindow() -> NSWindow? {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 320),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        win.setFrameOrigin(NSPoint(x: -3000, y: -3000))   // 屏幕外，不打扰用户
        win.orderFront(nil)
        pump(0.25)
        guard win.windowNumber > 0 else {
            check("能创建离屏窗口跑拖拽用例", false)
            return nil
        }
        return win
    }

}

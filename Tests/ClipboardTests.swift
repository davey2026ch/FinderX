import AppKit
import SwiftUI
import PDFKit
import AVKit

// MARK: - 剪贴板：重命名交互、剪切 / 复制 / 粘贴、待移动状态的全部边界

extension SelfTests {
    /// testRenameInteraction
    func testRenameInteraction() {
        print("\n=== 12j. 重命名交互（访达式） ===")
        do {
            let d = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-rename2")
            try? FileManager.default.removeItem(at: d)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            for n in ["alpha.txt", "beta.txt"] {
                try? "x".write(to: d.appendingPathComponent(n), atomically: true, encoding: .utf8)
            }
            let t = FolderTab(directory: d)
            t.loadSynchronously()

            // 选中后调用 beginRenameSelected（⌘R / 菜单走这条）
            t.selectedURLs = [d.appendingPathComponent("alpha.txt")]
            t.beginRenameSelected()
            check("进入重命名状态", t.renamingURL?.lastPathComponent == "alpha.txt")
            check("草稿预填原名", t.renameDraft == "alpha.txt", t.renameDraft)

            // 改名并提交
            t.renameDraft = "gamma.txt"
            t.commitRename()
            check("重命名后状态清空", t.renamingURL == nil)
            check("新文件名已生效", FileManager.default.fileExists(atPath: d.appendingPathComponent("gamma.txt").path))
            check("旧文件名已不存在", !FileManager.default.fileExists(atPath: d.appendingPathComponent("alpha.txt").path))

            // 取消重命名
            t.selectedURLs = [d.appendingPathComponent("beta.txt")]
            t.beginRenameSelected()
            t.cancelRename()
            check("取消后状态清空", t.renamingURL == nil)
            check("取消不改名", FileManager.default.fileExists(atPath: d.appendingPathComponent("beta.txt").path))
            try? FileManager.default.removeItem(at: d)
        }
    }

    /// testCutCopyPaste
    func testCutCopyPaste() {
        print("\n=== 12k. 剪切 / 复制 / 粘贴 ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-cut")
            let src = base.appendingPathComponent("src")
            let dst = base.appendingPathComponent("dst")
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
            let f = src.appendingPathComponent("move-me.txt")
            try? "hello".write(to: f, atomically: true, encoding: .utf8)

            // 剪切 → 剪贴板应有隔离标记 + 文件URL
            FileActions.cutFileURLs([f])
            check("剪切后剪贴板有剪切标记", FileActions.pasteboardIsCut())
            let urls = FileActions.pasteboardURLs()
            check("剪贴板能读到文件URL", urls.count == 1, urls.first?.lastPathComponent ?? "nil")
            check("剪贴板含 NSPasteboard 文件名格式",
                  NSPasteboard.general.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) != nil)

            // 粘贴到目标目录（剪切 = 移动）
            FileActions.paste(into: dst, copy: false)
            check("剪切粘贴后文件出现在目标目录",
                  FileManager.default.fileExists(atPath: dst.appendingPathComponent("move-me.txt").path))
            check("剪切粘贴后源文件已移除",
                  !FileManager.default.fileExists(atPath: f.path))

            // 复制粘贴：源文件应保留
            let f2 = src.appendingPathComponent("copy-me.txt")
            try? "x".write(to: f2, atomically: true, encoding: .utf8)
            FileActions.copyFileURLs([f2])
            check("复制后无剪切标记", !FileActions.pasteboardIsCut())
            FileActions.paste(into: dst, copy: true)
            check("复制粘贴后目标有文件",
                  FileManager.default.fileExists(atPath: dst.appendingPathComponent("copy-me.txt").path))
            check("复制粘贴后源文件仍在", FileManager.default.fileExists(atPath: f2.path))

            // ---- 多选剪切：多个文件 + 文件夹混合 ----
            //
            // 用户明确要求「选中多个文件或文件夹组合，也要能剪切成功」。
            // 这里把 3 个文件 + 2 个文件夹一次性剪切到目标目录，
            // 要求全部真的移过去、源目录清空、文件夹里的内容也完好。
            let multiSrc = base.appendingPathComponent("multi-src")
            let multiDst = base.appendingPathComponent("multi-dst")
            try? FileManager.default.removeItem(at: multiSrc)
            try? FileManager.default.removeItem(at: multiDst)
            try? FileManager.default.createDirectory(at: multiSrc, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: multiDst, withIntermediateDirectories: true)

            var multiURLs: [URL] = []
            for i in 1...3 {
                let u = multiSrc.appendingPathComponent("多选文件\(i).txt")
                try? "multi \(i)".write(to: u, atomically: true, encoding: .utf8)
                multiURLs.append(u)
            }
            for name in ["文件夹甲", "文件夹乙"] {
                let dir = multiSrc.appendingPathComponent(name)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? "inner".write(to: dir.appendingPathComponent("inside.txt"),
                                   atomically: true, encoding: .utf8)
                multiURLs.append(dir)
            }

            FileActions.cutFileURLs(multiURLs)
            check("多选剪切：5 项都进了剪贴板",
                  FileActions.pasteboardURLs().count == 5,
                  "\(FileActions.pasteboardURLs().count) 项")
            check("多选剪切：磁盘上文件还在（只做标记）",
                  multiURLs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

            let multiResult = FileActions.paste(into: multiDst, copy: false)
            check("多选剪切：目标目录收到 5 项",
                  multiResult.created.count == 5, "\(multiResult.created.count) 项")
            check("多选剪切：3 个文件都在目标目录",
                  (1...3).allSatisfy {
                      FileManager.default.fileExists(
                        atPath: multiDst.appendingPathComponent("多选文件\($0).txt").path)
                  })
            check("多选剪切：2 个文件夹都在目标目录",
                  ["文件夹甲", "文件夹乙"].allSatisfy {
                      FileManager.default.fileExists(atPath: multiDst.appendingPathComponent($0).path)
                  })
            check("多选剪切：文件夹里的内容跟着过去了",
                  ["文件夹甲", "文件夹乙"].allSatisfy {
                      FileManager.default.fileExists(
                        atPath: multiDst.appendingPathComponent($0).appendingPathComponent("inside.txt").path)
                  })
            check("多选剪切：源目录已清空",
                  multiURLs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
            check("多选剪切：粘贴完成后不再处于待移动状态",
                  !FileActions.hasLivePendingCut())

            // ---- 与「剪切增强」互通 ----
            // FinderX 剪切写的标记，剪切增强要能认（item 上有 com.mrpu.cutpaste.cut）
            FileActions.cutFileURLs([f])
            let cpMarker = NSPasteboard.PasteboardType("com.mrpu.cutpaste.cut")
            let hasCPMarker = (NSPasteboard.general.pasteboardItems ?? []).contains { $0.types.contains(cpMarker) }
            check("FinderX 剪切写入剪切增强标记", hasCPMarker)
            check("FinderX 剪切写入 com.mrpu.cutpaste.paths",
                  (NSPasteboard.general.pasteboardItems ?? []).contains {
                      $0.types.contains(NSPasteboard.PasteboardType("com.mrpu.cutpaste.paths"))
                  })

            // 模拟剪切增强在访达剪切时写的剪贴板：fileURL + 换行分隔路径 + item 上的标记
            FileActions.clearPendingCut()
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([f as NSURL])
            let item = pb.pasteboardItems?.first
            item?.setString(ISO8601DateFormatter().string(from: Date()), forType: cpMarker)
            item?.setString(f.path, forType: NSPasteboard.PasteboardType("com.mrpu.cutpaste.paths"))
            check("识别剪切增强的剪切标记", FileActions.pasteboardIsCut())
            let cpURLs = FileActions.pasteboardURLs()
            check("读到剪切增强剪贴板的文件路径", cpURLs.count == 1, cpURLs.first?.lastPathComponent ?? "nil")

            // 多路径（每行一个）
            let f3 = src.appendingPathComponent("multi.txt")
            try? "m".write(to: f3, atomically: true, encoding: .utf8)
            pb.clearContents()
            pb.writeObjects([f as NSURL, f3 as NSURL])
            pb.setString("\(f.path)\n\(f3.path)", forType: .string)
            check("多路径字符串兜底读取", FileActions.pasteboardURLs().count == 2)

            // 真正的"访达剪切 → FinderX 粘贴"链路：按剪切增强格式写好剪贴板，
            // paste(copy:false) 应把文件**移动**到目标目录（源消失、目标出现）
            let moveMe = src.appendingPathComponent("from-finder.txt")
            try? "cross".write(to: moveMe, atomically: true, encoding: .utf8)
            pb.clearContents()
            pb.writeObjects([moveMe as NSURL])
            pb.pasteboardItems?.first?.setString(ISO8601DateFormatter().string(from: Date()), forType: cpMarker)
            check("访达格式判定为剪切", FileActions.pasteboardIsCut())
            FileActions.paste(into: dst, copy: false)
            check("访达剪切粘贴：目标出现文件",
                  FileManager.default.fileExists(atPath: dst.appendingPathComponent("from-finder.txt").path))
            check("访达剪切粘贴：源文件已移走",
                  !FileManager.default.fileExists(atPath: moveMe.path))

            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testWindowsStyleCut
    func testWindowsStyleCut() {
        print("\n=== 12l. 剪切（Windows 式：先标记，粘贴才移动） ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-cut2")
            let src = base.appendingPathComponent("src")
            let dst = base.appendingPathComponent("dst")
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
            let f = src.appendingPathComponent("pending.txt")
            try? "data".write(to: f, atomically: true, encoding: .utf8)

            FileActions.cutFileURLs([f])

            // 关键：剪切后源文件**必须还在**（Windows 式）
            check("剪切后源文件仍在原处（Windows 式）",
                  FileManager.default.fileExists(atPath: f.path))
            check("剪切后进入待移动状态", FileActions.isPendingCut(f))
            check("非剪切文件不在待移动状态",
                  !FileActions.isPendingCut(dst.appendingPathComponent("other.txt")))

            // 粘贴到别的目录 → 移动，源文件消失
            FileActions.paste(into: dst, copy: false)
            check("粘贴后文件出现在目标目录",
                  FileManager.default.fileExists(atPath: dst.appendingPathComponent("pending.txt").path))
            check("粘贴后源文件已移走", !FileManager.default.fileExists(atPath: f.path))
            check("粘贴后待移动状态已清空", !FileActions.isPendingCut(f))

            // 同目录粘贴 → 自动重命名副本，源文件保留
            let f2 = src.appendingPathComponent("same.txt")
            try? "x".write(to: f2, atomically: true, encoding: .utf8)
            FileActions.copyFileURLs([f2])
            FileActions.paste(into: src, copy: true)
            check("同目录粘贴生成副本 same 2.txt",
                  FileManager.default.fileExists(atPath: src.appendingPathComponent("same 2.txt").path))
            check("同目录粘贴源文件保留",
                  FileManager.default.fileExists(atPath: f2.path))
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testClipboardOverwrite
    func testClipboardOverwrite() {
        print("\n=== 12m. 剪贴板被覆盖后，剪切状态仍然可靠 ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-cut3")
            let src = base.appendingPathComponent("s")
            let dst = base.appendingPathComponent("d")
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
            let f = src.appendingPathComponent("keep.txt")
            try? "y".write(to: f, atomically: true, encoding: .utf8)

            FileActions.cutFileURLs([f])
            check("剪切后是待移动状态", FileActions.isPendingCut(f))

            // 模拟"剪贴板被截图覆盖"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("覆盖内容", forType: .string)

            check("剪贴板被覆盖后，仍认为是待移动", FileActions.isPendingCut(f))
            check("剪贴板被覆盖后，仍判定为剪切操作", FileActions.pasteboardIsCut())

            // 此时粘贴仍应移动（而不是复制）
            FileActions.paste(into: dst, copy: false)
            check("剪贴板被覆盖后粘贴仍能移动",
                  FileManager.default.fileExists(atPath: dst.appendingPathComponent("keep.txt").path)
                  && !FileManager.default.fileExists(atPath: f.path))
            check("移动完成后待移动状态清空", !FileActions.isPendingCut(f))
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testAffectedSourceDirs
    func testAffectedSourceDirs() {
        print("\n=== 12n. 移动后返回受影响的源目录 ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-cut4")
            let src = base.appendingPathComponent("s")
            let dst = base.appendingPathComponent("d")
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
            let f = src.appendingPathComponent("gone.txt")
            try? "z".write(to: f, atomically: true, encoding: .utf8)

            FileActions.cutFileURLs([f])
            let r = FileActions.paste(into: dst, copy: false)
            // /tmp 与 /private/tmp 有符号链接差异，按解析后的真实路径比较
            let want = src.resolvingSymlinksInPath().standardizedFileURL.path
            let got = r.affectedSourceDirs.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
            check("移动后返回了源目录", got.contains(want), got.joined(separator: ","))
            check("复制不返回源目录", {
                let f2 = src.appendingPathComponent("keep2.txt")
                try? "k".write(to: f2, atomically: true, encoding: .utf8)
                FileActions.copyFileURLs([f2])
                let r2 = FileActions.paste(into: dst, copy: true)
                return r2.affectedSourceDirs.isEmpty
            }())
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testCutPasteReturnToSource
    func testCutPasteReturnToSource() {
        print("\n=== 12o. 剪切→粘贴→返回源文件夹：文件必须消失（界面真实状态） ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-cut5")
            let src = base.appendingPathComponent("src")
            let dst = base.appendingPathComponent("dst")
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
            let f = src.appendingPathComponent("Product_A.docx")
            try? "doc".write(to: f, atomically: true, encoding: .utf8)

            // 源文件夹开一个标签页，剪切该文件
            let t = FolderTab(directory: src)
            // 挂到 TabState 上：粘贴后才会刷新"受影响"的目录（贴近真实使用）
            let state = TabState(tabs: [t], selectedIndex: 0)
            _ = state
            t.selectedURLs = [f]
            FileActions.cutFileURLs([f])
            check("剪切后源文件夹里仍能看到该文件（Windows 式）",
                  t.displayed.contains { $0.url.standardizedFileURL == f.standardizedFileURL })
            check("剪切后该文件显示为半透明", FileActions.isPendingCut(f))

            // 切到目标文件夹粘贴（模拟 ⌘V）
            t.navigate(to: dst)
            pump(1.0)
            _ = state.performPaste(into: dst)
            pump(1.0)
            check("粘贴后目标文件夹里有文件（✂️ 移走源文件后，留在源目录界面里的条目必须跟着消失）",
                  t.displayed.contains { $0.name == "Product_A.docx" },
                  "tab=\(t.listingURL.lastPathComponent) items=\(t.displayed.map { $0.name }.joined(separator: ",")) 文件系统=\(FileManager.default.fileExists(atPath: dst.appendingPathComponent("Product_A.docx").path))")

            // 返回源文件夹
            t.goBack()
            pump(0.8)
            check("返回源文件夹后列表里已没有该文件",
                  !t.displayed.contains { $0.name == "Product_A.docx" },
                  t.displayed.map { $0.name }.joined(separator: ","))
            check("返回源文件夹后没有残留的灰色待剪切状态",
                  t.displayed.allSatisfy { !FileActions.isPendingCut($0.url) })

            // 刷新一次也不应"复活"
            t.reload(force: true)
            pump(0.5)
            check("强制刷新后依然没有该文件",
                  !t.displayed.contains { $0.name == "Product_A.docx" })
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testKeyboardPaste
    func testKeyboardPaste() {
        print("\n=== 12p. 内容区按 ⌘V 粘贴（键盘快捷键这条路必须与菜单「粘贴」一致） ===")
        // ⌘V 现在走传输中心的后台任务；自检里主队列异步回调不可靠，
        // 切到同步测试模式跑完整条路径（搬运 + 提示 + 刷新），以便断言真实结果。
        let prevSync = TransferCenter.shared.runSynchronouslyForTest
        TransferCenter.shared.runSynchronouslyForTest = true
        TransferCenter.shared.resetForTest()
        defer {
            TransferCenter.shared.runSynchronouslyForTest = prevSync
            TransferCenter.shared.resetForTest()
        }
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-cut6")
            let src = base.appendingPathComponent("src")
            let dst = base.appendingPathComponent("dst")
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
            let f = src.appendingPathComponent("Smartbi订货单.doc")
            try? "doc".write(to: f, atomically: true, encoding: .utf8)
            let keep = src.appendingPathComponent(" untouched.txt")
            try? "k".write(to: keep, atomically: true, encoding: .utf8)

            let t = FolderTab(directory: src)
            let state = TabState(tabs: [t], selectedIndex: 0)
            t.selectedURLs = [f]
            FileActions.cutFileURLs([f])
            check("⌘V 用例：剪切后显示为灰色", FileActions.isPendingCut(f))

            // 用户真实操作：剪切 → 同一个标签进到别的文件夹 → 在内容区按 ⌘V
            t.navigate(to: dst)
            pump(0.8)
            let handled = KeyboardHandler.handleKeyEvent(cmdKey("v", keyCode: 9), state: state, tab: t)
            pump(0.8)
            check("⌘V 被内容区接住", handled)
            check("⌘V 剪切粘贴 = 移动：目标里有文件",
                  FileManager.default.fileExists(atPath: dst.appendingPathComponent("Smartbi订货单.doc").path))
            check("⌘V 剪切粘贴：源文件已移走", !FileManager.default.fileExists(atPath: f.path))
            check("⌘V 剪切粘贴：没有生成「xxx 2」副本",
                  !FileManager.default.fileExists(atPath: dst.appendingPathComponent("Smartbi订货单 2.doc").path)
                  && !FileManager.default.fileExists(atPath: src.appendingPathComponent("Smartbi订货单 2.doc").path))
            check("⌘V 剪切粘贴：灰色状态已清空", !FileActions.isPendingCut(f) && !FileActions.pasteboardIsCut())
            check("⌘V 之后仍停在目标文件夹", PathUtil.sameDirectory(t.listingURL, dst),
                  "\(t.listingURL.standardizedFileURL.path) vs \(dst.standardizedFileURL.path)")
            check("⌘V 之后目标列表里有文件", t.displayed.contains { $0.name == "Smartbi订货单.doc" })

            // 回到源文件夹：原文件必须消失，剩下的文件不能是灰的
            t.goBack()
            pump(0.8)
            check("⌘V 后返回源文件夹：原文件已不在列表里",
                  !t.displayed.contains { $0.name == "Smartbi订货单.doc" },
                  t.displayed.map { $0.name }.joined(separator: ","))
            check("⌘V 后返回源文件夹：其余文件正常显示（不是灰色）",
                  t.displayed.contains { $0.url.standardizedFileURL == keep.standardizedFileURL }
                  && t.displayed.allSatisfy { !FileActions.isPendingCut($0.url) })

            // 复制再按 ⌘V：源文件保留
            let g = src.appendingPathComponent("copyme.txt")
            try? "c".write(to: g, atomically: true, encoding: .utf8)
            t.reload(force: true)
            pump(0.5)
            t.selectedURLs = [g]
            FileActions.copyFileURLs([g])
            t.navigate(to: dst)
            pump(0.8)
            _ = KeyboardHandler.handleKeyEvent(cmdKey("v", keyCode: 9), state: state, tab: t)
            pump(0.8)
            let copyTarget = dst.appendingPathComponent("copyme.txt")
            let copyExists = FileManager.default.fileExists(atPath: copyTarget.path)
            check("⌘V 复制粘贴：目标里有文件", copyExists)
            check("⌘V 复制粘贴：源文件仍在", FileManager.default.fileExists(atPath: g.path))
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testPendingCutInvalidation
    func testPendingCutInvalidation() {
        print("\n=== 12q. 剪切后文件被别的程序移走：灰色状态要自动失效 ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-cut7")
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let f = base.appendingPathComponent("gone.txt")
            try? "g".write(to: f, atomically: true, encoding: .utf8)
            FileActions.cutFileURLs([f])
            check("剪切后处于待移动", FileActions.hasLivePendingCut())
            try? FileManager.default.removeItem(at: f)
            // 同一路径重新出现一个同名新文件（与剪切无关）
            try? "new".write(to: f, atomically: true, encoding: .utf8)
            check("原文件已不存在（哪怕同路径新建了同名文件）→ 不再算待移动",
                  !FileActions.hasLivePendingCut() && !FileActions.isPendingCut(f))
            check("此时粘贴不会再被当成剪切", !FileActions.pasteboardIsCut())
            FileActions.clearPendingCut()
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// testFinderPastedAway
    func testFinderPastedAway() {
        print("\n=== 12r. 访达粘走剪切文件后，FinderX 的灰色状态自动清除 ===")
        do {
            let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fx-cut8")
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let f = base.appendingPathComponent("to-finder.txt")
            try? "x".write(to: f, atomically: true, encoding: .utf8)
            FileActions.cutFileURLs([f])
            check("外部粘贴用例：剪切后置灰", FileActions.isPendingCut(f))
            FileActions.startPendingCutWatcher()
            // 模拟「剪切增强」在访达里完成粘贴：源文件被移走
            try? FileManager.default.removeItem(at: f)
            pump(1.4)
            check("源文件被外部移走后不再置灰", !FileActions.isPendingCut(f))
            check("源文件被外部移走后不再算剪切操作", !FileActions.pasteboardIsCut())
            check("失效的 FinderX 剪切标记已清掉",
                  NSPasteboard.general.string(forType: NSPasteboard.PasteboardType("com.finderx.cut")) == nil)
            FileActions.clearPendingCut()
            try? FileManager.default.removeItem(at: base)
        }
    }
}

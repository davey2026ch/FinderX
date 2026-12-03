import AppKit
import SwiftUI

// MARK: - 撤销（右键菜单 / ⌘Z）

extension SelfTests {
    /// testUndo
    func testUndo() {
        print("\n=== 26. 撤销：新建 / 重命名 / 删除 / 移动 / 复制 / 压缩 ===")
        UndoHistory.shared.clear()
        let dir = tmp.appendingPathComponent("undo")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // 新建文件夹 → 撤销后应消失
        let created = FileActions.newFolder(in: dir, name: "撤销测试")
        check("新建后文件夹存在", created != nil && fm.fileExists(atPath: created?.path ?? ""))
        check("新建后有可撤销记录", UndoHistory.shared.canUndo)
        check("撤销执行成功", UndoHistory.shared.undo())
        check("撤销后新建的文件夹消失", !fm.fileExists(atPath: created?.path ?? "/nonexistent"))
        check("撤销完就没有可撤销的步骤了", !UndoHistory.shared.canUndo)
        check("没有可撤销时再撤销返回 false", !UndoHistory.shared.undo())

        // 重命名 → 撤销回原名
        let original = dir.appendingPathComponent("原名.txt")
        try? "a".write(to: original, atomically: true, encoding: .utf8)
        let renamed = FileActions.rename(original, to: "新名字.txt", presentErrors: false)
        check("重命名成功", renamed != nil)
        check("重命名后旧名字不存在", !fm.fileExists(atPath: original.path))
        UndoHistory.shared.undo()
        check("撤销后回到原名",
              fm.fileExists(atPath: original.path)
              && !fm.fileExists(atPath: dir.appendingPathComponent("新名字.txt").path))

        // 移到废纸篓 → 撤销后从废纸篓搬回来
        let doomed = dir.appendingPathComponent("待删.txt")
        try? "x".write(to: doomed, atomically: true, encoding: .utf8)
        FileActions.trash([doomed])
        check("移到废纸篓后原位置已空", !fm.fileExists(atPath: doomed.path))
        check("删除后有可撤销记录", UndoHistory.shared.canUndo)
        UndoHistory.shared.undo()
        check("撤销后文件从废纸篓回来了", fm.fileExists(atPath: doomed.path))

        // 拖动移动 → 撤销后回到原目录
        let srcDir = dir.appendingPathComponent("src")
        let dstDir = dir.appendingPathComponent("dst")
        try? fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        let moving = srcDir.appendingPathComponent("搬走.txt")
        try? "m".write(to: moving, atomically: true, encoding: .utf8)
        let moved = FileActions.moveItems([moving], into: dstDir)
        check("拖动移动成功", moved.moved.count == 1 && !fm.fileExists(atPath: moving.path))
        UndoHistory.shared.undo()
        check("撤销后文件回到原目录",
              fm.fileExists(atPath: moving.path)
              && !fm.fileExists(atPath: dstDir.appendingPathComponent("搬走.txt").path))

        // 复制粘贴 → 只删掉粘贴出来的那份，源文件不动
        FileActions.copyFileURLs([moving])
        let pasted = FileActions.paste(into: dstDir, copy: true)
        check("粘贴成功", pasted.created.count == 1)
        UndoHistory.shared.undo()
        check("撤销后粘贴出来的副本消失",
              !fm.fileExists(atPath: dstDir.appendingPathComponent("搬走.txt").path))
        check("撤销不影响源文件", fm.fileExists(atPath: moving.path))

        // 压缩 → 撤销后压缩包消失
        FileActions.compress([moving])
        let zipURL = srcDir.appendingPathComponent("搬走.zip")
        check("压缩包已生成", fm.fileExists(atPath: zipURL.path))
        UndoHistory.shared.undo()
        check("撤销后压缩包消失", !fm.fileExists(atPath: zipURL.path))
        check("撤销不影响被压缩的文件", fm.fileExists(atPath: moving.path))

        // 历史长度有上限（不会无限增长）
        for i in 1...40 {
            let f = dir.appendingPathComponent("cap\(i).txt")
            try? "x".write(to: f, atomically: true, encoding: .utf8)
            _ = FileActions.rename(f, to: "cap\(i)-改.txt", presentErrors: false)
        }
        check("撤销历史有上限（不会无限长）", UndoHistory.shared.stack.count <= 30,
              "\(UndoHistory.shared.stack.count) 步")
        UndoHistory.shared.clear()

        // ---- 右键菜单那一行文字 ----
        check("没有可撤销项时菜单显示「撤销」", UndoHistory.shared.menuTitle == "撤销",
              UndoHistory.shared.menuTitle)
        UndoHistory.shared.record("重命名「报告.txt」") {}
        check("有可撤销项时菜单带上一步的名字",
              UndoHistory.shared.menuTitle == "撤销 重命名「报告.txt」",
              UndoHistory.shared.menuTitle)
        UndoHistory.shared.clear()

        // ---- ⌘Z 这条链路：菜单项确实指向 smartUndo，且真的会撤销 ----
        var fired = false
        UndoHistory.shared.record("测试动作") { fired = true }
        let delegate = AppDelegate()
        delegate.smartUndo(nil)
        check("⌘Z 的动作能撤销上一步", fired && !UndoHistory.shared.canUndo)

        // 菜单栏「编辑 › 撤销」必须绑到 smartUndo（绑错就会变成永远不生效）
        delegate.buildMainMenu()
        let editMenu = NSApp.mainMenu?.items.first { $0.submenu?.title == "编辑" }?.submenu
        let undoItem = editMenu?.items.first { $0.title == "撤销" }
        check("菜单栏有「撤销」项", undoItem != nil)
        check("「撤销」指向 smartUndo",
              undoItem?.action == #selector(AppDelegate.smartUndo),
              undoItem.map { NSStringFromSelector($0.action ?? NSSelectorFromString("")) } ?? "nil")
        check("「撤销」快捷键是 ⌘Z", undoItem?.keyEquivalent == "z"
              && undoItem?.keyEquivalentModifierMask == .command,
              undoItem?.keyEquivalent ?? "nil")
    }
}

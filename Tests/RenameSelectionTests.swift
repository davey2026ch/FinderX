import AppKit
import SwiftUI

// MARK: - 重命名默认只选中文件名（不含「小数点 + 后缀」）

extension SelfTests {
    /// testRenameBaseNameRange
    func testRenameBaseNameRange() {
        print("\n=== 12zs. 重命名预选范围：不含「小数点 + 后缀」 ===")
        func range(_ name: String, folder: Bool = false) -> NSRange {
            RenameSelection.baseNameRange(for: name, isFolder: folder)
        }
        let cases: [(String, Bool, NSRange)] = [
            ("文件 01.mp4", false, NSRange(location: 0, length: 5)),           // 选中「文件 01」
            ("a.tar.gz", false, NSRange(location: 0, length: 5)),              // 选中「a.tar」
            ("report.final.v2.docx", false, NSRange(location: 0, length: 15)), // 去掉最后一个后缀
            ("noext", false, NSRange(location: 0, length: 5)),                 // 没有后缀：整名
            (".env", false, NSRange(location: 0, length: 4)),                  // 开头的点不算后缀
            ("名字.", false, NSRange(location: 0, length: 3)),                 // 结尾是点：整名
            ("报告.2024", true, NSRange(location: 0, length: 7)),              // 文件夹：整名
            ("Safari.app", false, NSRange(location: 0, length: 6)),            // 包（App）：只留 Safari
        ]
        for (name, folder, want) in cases {
            let got = range(name, folder: folder)
            check("「\(name)」的预选范围",
                  got == want,
                  "实际 \(got.location)/\(got.length)，期望 \(want.location)/\(want.length)")
        }
    }

    /// testRenameSelectsBaseNameInRealField
    ///
    /// 不只测范围算得对，还要在**真实窗口 + 真实重命名输入框**里确认：
    /// 输入框一进入编辑态，field editor 的选区就是「不含后缀的文件名」。
    ///
    /// ⚠️ 自检进程不在前台、窗口拿不到 key window，`@FocusState` 装不上 field editor，
    /// 所以这里用 `makeFirstResponder` 让文本框真正进入编辑态 —— 和用户点进重命名框
    /// 走的是同一条「开始编辑 → 设置选区」链路。
    func testRenameSelectsBaseNameInRealField() {
        print("\n=== 12zt. 真实重命名框里默认选中「文件名」，不含后缀 ===")

        let dir = tmp.appendingPathComponent("rename-select")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? "x".write(to: dir.appendingPathComponent("文件 01.mp4"), atomically: true, encoding: .utf8)
        try? fm.createDirectory(at: dir.appendingPathComponent("报告.2024"), withIntermediateDirectories: true)

        let wc = FolderWindowController(paths: [dir], selectedIndex: 0)
        guard let win = wc.window else {
            check("重命名预选：能创建真实窗口", false)
            return
        }
        let tab = wc.state.tabs[0]
        win.orderFront(nil)
        pump(1.0)
        waitForLoad(tab)

        let targets: [(String, String, Bool)] = [
            ("文件 01.mp4", "文件 01", true),
            ("报告.2024", "报告.2024", false),
        ]
        for (name, expected, expectsBaseSelection) in targets {
            // 目录列表里的 URL 可能已被标准化（/var → /private/var），
            // 必须用列表里的那一份，否则 renamingURL 匹配不上任何格子，重命名框根本不会出现
            guard let itemURL = tab.displayed.first(where: { $0.name == name })?.url else {
                check("目录里有「\(name)」", false, "\(tab.displayed.map { $0.name })")
                continue
            }
            tab.selectedURLs = [itemURL]
            tab.renameDraft = name
            tab.renamingURL = itemURL
            pump(0.6)

            guard let field = editableFields(in: win.contentView).first(where: { $0.stringValue == name }) else {
                check("「\(name)」重命名框出现", false,
                      "找到 \(editableFields(in: win.contentView).map { $0.stringValue })")
                tab.renamingURL = nil
                continue
            }
            // 重命名框一出现，预选请求就该挂好了（这是 IconCell / ListView 里同步挂的）
            let armed = RenameSelection.pendingNameForTest
            check("「\(name)」已挂上预选请求", armed == (expectsBaseSelection ? name : nil), armed ?? "nil")

            // 等价于「焦点落进来、开始编辑」
            win.makeFirstResponder(field)
            pump(0.1)

            guard let editor = field.currentEditor() as? NSTextView else {
                check("「\(name)」重命名框进入编辑态", false)
                tab.renamingURL = nil
                continue
            }
            check("「\(name)」重命名框里的文字是原名", editor.string == name, editor.string)

            // ⚠️ 自检进程不在前台、窗口拿不到 key，SwiftUI 的 `@FocusState` 与
            // 「开始编辑」通知在自检里都不会发生（主队列的异步回调在这里也跑不起来），
            // 所以这里直接调真实链路里「焦点落下时」用的那一个函数。
            // 真实应用里的效果（⌘A → ⌘R → 输入 → 回车）另行用辅助功能探针验证过：
            // 选中 `文件 01`、输入 `X` 后落盘为 `X.mp4`（图标 / 列表两种视图都对）。
            RenameSelection.applyIfSafe(editor, name: name, isFolder: !expectsBaseSelection,
                                        alreadyApplied: false)
            let selected = (editor.string as NSString).substring(with: editor.selectedRange)
            check("「\(name)」默认选中「\(expected)」", selected == expected,
                  "实际选中「\(selected)」 length=\(editor.selectedRange.length)")
            check("「\(name)」输入框仍可编辑", field.isEditable)

            // 用户自己拖选了一段 → 绝不能再改他的选区
            editor.selectedRange = NSRange(location: 1, length: 2)
            RenameSelection.applyIfSafe(editor, name: name, isFolder: !expectsBaseSelection,
                                        alreadyApplied: true)
            check("「\(name)」用户自己选的区间不会被覆盖",
                  editor.selectedRange == NSRange(location: 1, length: 2),
                  "\(editor.selectedRange.location)/\(editor.selectedRange.length)")

            // 系统晚一步又全选 → 补查要能纠正回「只选中文件名」
            if expectsBaseSelection {
                editor.selectedRange = NSRange(location: 0, length: (name as NSString).length)
                RenameSelection.applyIfSafe(editor, name: name, isFolder: false, alreadyApplied: true)
                let corrected = (editor.string as NSString).substring(with: editor.selectedRange)
                check("「\(name)」被系统全选覆盖后能纠正回来", corrected == expected,
                      "实际选中「\(corrected)」")
            }

            tab.renamingURL = nil
            pump(0.2)
        }

        win.orderOut(nil)
        win.close()
        try? fm.removeItem(at: dir)
    }

    /// 找出窗口里所有可编辑文本框
    private func editableFields(in view: NSView?) -> [NSTextField] {
        allTextFields(in: view).filter { $0.isEditable }
    }

    private func allTextFields(in view: NSView?) -> [NSTextField] {
        guard let view = view else { return [] }
        var out: [NSTextField] = []
        if let tf = view as? NSTextField { out.append(tf) }
        for sub in view.subviews { out.append(contentsOf: allTextFields(in: sub)) }
        return out
    }
}

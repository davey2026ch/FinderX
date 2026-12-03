import AppKit
import SwiftUI
import PDFKit
import AVKit

// MARK: - 键盘焦点：什么时候算「正在编辑文本」

extension SelfTests {
    /// testAddressBarFocus
    func testAddressBarFocus() {
        print("\n=== 12s. 地址栏退出编辑后焦点不能「卡」在文本框里（⌘V 必须仍处理文件） ===")
        do {
            // 复现路径：剪切 → 点地址栏输入路径跳到别的文件夹 → 回车 → ⌘V。
            // 地址栏 NSTextField 退出编辑态后，它的 field editor（NSTextView）常常仍是 firstResponder；
            // 之前只要 firstResponder 是 NSTextView 就当成「正在编辑文本」，于是 ⌘V 被当成文本粘贴，
            // 文件根本没被移动 —— 用户回到源目录看到文件还是灰的、没被剪走。
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                                styleMask: [.titled], backing: .buffered, defer: false)
            let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
            field.isEditable = true
            field.isSelectable = true
            win.contentView?.addSubview(field)
            win.makeFirstResponder(field)
            // 进入编辑态：field editor 是 NSTextView，此时算「正在编辑」
            check("地址栏编辑态：识别为正在编辑文本", AppDelegate.isEditingText(win))
            // 用户回车导航：PathField.updateNSView 把 isEditable 置为 false，但 field editor 仍是 firstResponder
            field.isEditable = false
            check("地址栏退出编辑后（field editor 仍是 firstResponder）：不再算正在编辑文本",
                  !AppDelegate.isEditingText(win),
                  "firstResponder=\(String(describing: type(of: win.firstResponder))) editor=\(String(describing: type(of: field.currentEditor())))")
            check("此时没有键盘焦点在文本框：不再算正在编辑文本", {
                win.makeFirstResponder(nil)
                return !AppDelegate.isEditingText(win)
            }())
            // 真正可编辑的多行 NSTextView 仍要被识别（不能误伤正常编辑）
            let tv = NSTextView(frame: NSRect(x: 10, y: 60, width: 200, height: 100))
            tv.isEditable = true
            win.contentView?.addSubview(tv)
            win.makeFirstResponder(tv)
            check("可编辑的多行文本视图：识别为正在编辑文本", AppDelegate.isEditingText(win))
            tv.isEditable = false
            check("只读的多行文本视图：不算正在编辑文本", !AppDelegate.isEditingText(win))
            win.makeFirstResponder(nil)
            win.close()
        }
    }
}

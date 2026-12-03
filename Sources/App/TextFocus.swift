import AppKit

// MARK: - 键盘焦点
//
// 目标：点文件、点侧边栏之后，地址栏 / 搜索框不应该还留着"正在编辑"的状态；
// 反过来，真正在输入框里打字时，⌘X / ⌘V 必须仍然走文本操作。

extension AppDelegate {
    /// 点击非文本区域时，让地址栏 / 搜索框退出"选中"状态。
    ///
    /// SwiftUI 的 `onTapGesture` 不会自动移走键盘焦点，所以点完文件、点完侧边栏之后，
    /// 地址栏和搜索框的蓝框还留着，看起来像"还处于编辑中"。
    /// 这里在全局鼠标按下时判断落点：不在文本控件里就主动失焦。
    func installClickAwayDefocus() {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard let win = event.window, win === NSApp.keyWindow,
                  let content = win.contentView else { return event }
            let p = content.convert(event.locationInWindow, from: nil)
            if !Self.isPointInTextControl(p, of: content) {
                // 必须等这次点击处理完再失焦：在 mouseDown 里立刻改 firstResponder
                // 会让 SwiftUI 重建工具栏，按钮的 onTapGesture 收不到 mouseUp
                // （「复制路径」按钮曾因此完全失灵）。
                DispatchQueue.main.async { Self.defocusTextFields(in: win) }
            }
            return event
        }
    }

    private static func isPointInTextControl(_ point: NSPoint, of content: NSView) -> Bool {
        var view: NSView? = content.hitTest(point)
        while let cur = view {
            if cur is NSTextField || cur is NSTextView { return true }
            view = cur.superview
        }
        return false
    }

    /// 让指定窗口里的所有文本框退出编辑态（键盘焦点 + 地址栏状态位）。
    static func defocusTextFields(in window: NSWindow) {
        if isEditingText(window) { window.makeFirstResponder(nil) }
        guard let wc = shared?.windows.first(where: { $0.window === window }) else { return }
        for t in wc.state.tabs { t.isEditingPath = false }
    }

    /// 当前键盘焦点是否真的在一个**可编辑**的文本输入控件里。
    ///
    /// ⚠️ 不能只看 `firstResponder is NSTextView`：
    /// 地址栏（NSTextField）退出编辑态后，它的 field editor（NSTextView）常常仍是 firstResponder。
    /// 只看类型的话，之后在内容区按 ⌘V 会被误判成「正在编辑文本」而不处理文件，
    /// 用户看到的就是「剪切 → 跳到别的文件夹 → ⌘V 没反应 → 回去文件还是灰的、没被剪走」。
    /// 这里沿着 field editor 找到它所属的控件，只有那个控件**真的可编辑**才算。
    static func isEditingText(_ window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        if let tv = responder as? NSTextView {
            // field editor 的 delegate 是它服务的 NSTextField（单行）或 NSTextView（多行）
            if let tf = tv.delegate as? NSTextField { return tf.isEditable }
            if let owner = tv.delegate as? NSTextView { return owner.isEditable }
            return tv.isEditable
        }
        if let tf = responder as? NSTextField { return tf.isEditable }
        return false
    }

    /// 当前焦点是否在文本输入控件里（用于菜单栏的剪切/拷贝/粘贴分派）
    func isEditingTextInKeyWindow() -> Bool {
        Self.isEditingText(NSApp.keyWindow)
    }

    /// 鼠标点中文件时调用：把键盘焦点从「不属于这次点击」的文本框里挪走。
    ///
    /// 应用刚启动时搜索框常常会自动拿到焦点；用户点选文件后按 ⌘X / ⌘C / ⌘V，
    /// 会被当成文本操作而**对文件没有任何效果**（剪切没反应、粘贴没反应）。
    /// 地址栏正在编辑、或正在重命名文件时不动焦点。
    static func pullFocusToFiles(isEditingPath: Bool, renaming: Bool) {
        guard !isEditingPath, !renaming, let win = NSApp.keyWindow, isEditingText(win) else { return }
        win.makeFirstResponder(nil)
    }
}

import AppKit
import SwiftUI

// MARK: - 路径输入框（AppKit 实现）

/// 用一个真实的 NSTextField 来做地址栏：
/// - 非编辑态：显示当前路径，**单击**立即进入编辑（不必点两下）
/// - 编辑态：可直接粘贴路径、回车直达、Esc 取消
///
/// 之前用 SwiftUI 的 TextField + onTapGesture，在有外层 frame/background 叠加时
/// 第一次点击经常被吞掉，用户会觉得"必须点两下才能输入"。AppKit 视图不会。
struct PathField: NSViewRepresentable {
    /// 非编辑态显示的内容（已美化的路径）
    let displayText: String
    /// 编辑态绑定的输入内容
    @Binding var editText: String
    let isEditing: Bool
    /// 外部内容版本号：变化时强制同步文本（用于规避 SwiftUI 不刷新 representable 的情况）
    var revision: Int = 0
    let onActivate: () -> Void
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    final class Field: NSTextField {
        var onActivate: (() -> Void)?
        var onCancel: (() -> Void)?

        /// 非编辑态也要**自己接住点击**，不能靠 hitTest 返 nil 让事件穿透到外层的
        /// SwiftUI `onTapGesture`。
        ///
        /// 踩过的坑：之前非编辑态 `hitTest` 返回 nil，完全依赖外层
        /// `onTapGesture` 触发编辑。而 SwiftUI 的 onTapGesture 在多层
        /// frame/background 叠加时会吞掉第一次点击 —— 用户必须点两下才能输入路径。
        /// 现在由 NSTextField 自己处理 mouseDown，一次点击就进编辑态。
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard super.hitTest(point) != nil else { return nil }
            return self
        }

        override func mouseDown(with event: NSEvent) {
            if !isEditable {
                onActivate?()
                return
            }
            super.mouseDown(with: event)
        }

        override func cancelOperation(_ sender: Any?) {
            onCancel?()
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PathField
        /// 上一次是否处于编辑态：只在「刚进入编辑态」那一刻写入初始路径，
        /// 之后 SwiftUI 再怎么刷新都**不能覆盖用户正在输入的内容**
        var wasEditing = false
        /// 提交（回车）那一刻的目录版本号。之后版本号一变说明已经导航到别处，
        /// 旧的"编辑中"快照再刷新时**不能把焦点塞回地址栏**
        var committedRevision: Int?
        init(_ p: PathField) { parent = p }


        // 提交通常由 doCommandBy 里的回车处理；这里不再重复提交，避免双触发
        func controlTextDidEndEditing(_ obj: Notification) {}

        /// 用户每敲一个字就同步回 SwiftUI 的绑定。
        ///
        /// ⚠️ 不同步的话 `editText` 一直是进入编辑时的旧路径，之后任何一次 SwiftUI 刷新
        /// （鼠标悬停变化、剪贴板通知、目录变动…）都会让 updateNSView 把输入框**重置回旧路径**，
        /// 用户看到的就是「地址栏里打字打到一半被清掉 / 打完回车跳回原目录」。
        func controlTextDidChange(_ obj: Notification) {
            guard let tf = obj.object as? NSTextField else { return }
            parent.editText = tf.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            if sel == #selector(NSResponder.insertNewline(_:)) {
                parent.editText = control.stringValue
                committedRevision = parent.revision
                parent.onCommit(control.stringValue)
                return true
            }
            if sel == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let f = Field()
        f.stringValue = displayText
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        f.textColor = Theme.textPrimary
        f.lineBreakMode = .byTruncatingMiddle
        f.cell?.lineBreakMode = .byTruncatingMiddle
        f.cell?.truncatesLastVisibleLine = true
        f.usesSingleLineMode = true
        f.delegate = context.coordinator
        f.onActivate = onActivate
        f.onCancel = onCancel
        f.stringValue = displayText
        f.cell?.usesSingleLineMode = true
        return f
    }

    func updateNSView(_ f: Field, context: Context) {
        context.coordinator.parent = self
        f.alphaValue = 1
        f.onActivate = onActivate
        f.onCancel = onCancel
        f.isEditable = isEditing
        f.isSelectable = isEditing

        if isEditing {
            f.placeholderString = "输入路径后按回车"
            f.textColor = Theme.textPrimary
            if !context.coordinator.wasEditing {
                // 刚进入编辑：填入待编辑路径并全选
                let target = editText.isEmpty ? displayText : editText
                f.stringValue = target
                if f.window?.firstResponder !== f.currentEditor() {
                    f.window?.makeFirstResponder(f)
                }
                if let ed = f.currentEditor() { ed.selectedRange = NSRange(location: 0, length: (f.stringValue as NSString).length) }
            } else {
                // 已经在编辑中：只有当输入框内容与绑定**真的不一致**（外部改了绑定）时才同步，
                // 用户正在敲的字不能被刷新冲掉
                // 回车提交后目录版本号会变，此时 SwiftUI 可能还拿着"编辑中"的旧快照来刷新。
                // 这种过期快照**不能把焦点塞回地址栏**——否则紧接着的 ⌘V 会被当成文本粘贴
                let cr = context.coordinator.committedRevision
                let committed = cr != nil && cr != revision
                if !committed {
                    if f.stringValue != editText, f.window?.firstResponder !== f.currentEditor() {
                        f.stringValue = editText
                    }
                    if f.window?.firstResponder !== f.currentEditor() {
                        f.window?.makeFirstResponder(f)
                    }
                }
            }
        } else {
            // 非编辑态：无条件以当前目录路径为准（这是地址栏的唯一真实来源）
            if f.stringValue != displayText {
                f.stringValue = displayText
            }
            f.placeholderString = ""
            f.textColor = Theme.textPrimary
            // 退出编辑态后把键盘焦点从地址栏挪走。
            //
            // 不挪的话 firstResponder 仍是本框的 field editor（一个 NSTextView），
            // 之后用户在内容区按 ⌘V / ⌘X，会被当成「正在编辑文本」而不处理文件 ——
            // 表现为「剪切 → 用地址栏跳到别的文件夹 → ⌘V 没反应 → 回去一看文件还是灰的、没被剪走」。
            if let win = f.window, let fr = win.firstResponder {
                if fr === f || (fr as? NSTextView)?.delegate === f || fr === f.currentEditor() {
                    win.makeFirstResponder(nil)
                }
            }
            context.coordinator.committedRevision = nil
        }
        context.coordinator.wasEditing = isEditing
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Field, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: 25)
    }
}

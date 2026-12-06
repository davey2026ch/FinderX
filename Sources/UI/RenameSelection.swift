import AppKit

/// 重命名输入框的「预选范围」规则。
///
/// 用户要求：进入重命名时默认只选中文件名本身，不要把「小数点 + 后缀」一起选上
/// （`文件 01.mp4` → 选中 `文件 01`），和访达一致。
///
/// SwiftUI 的 `TextField` 没有「设置选区」的接口，所以这里在输入框开始编辑之后，
/// 直接改它背后 field editor（`NSTextView`）的 `selectedRange`。
enum RenameSelection {
    /// 名字里应当预选的那一段（按 UTF-16 计长度，可直接给 field editor 用）。
    ///
    /// - 文件夹（不含 App / `.pages` 之类的包）：整名选中 —— 文件夹名里的点不是后缀。
    /// - 以点开头的隐藏文件（`.env`、`.gitignore`）：整名选中 —— 开头的点不算后缀。
    /// - 结尾是点的名字（`名字.`）：整名选中。
    /// - 其余取最后一个点之前的部分（`a.tar.gz` → `a.tar`）。
    static func baseNameRange(for name: String, isFolder: Bool) -> NSRange {
        let ns = name as NSString
        let all = NSRange(location: 0, length: ns.length)
        guard !isFolder else { return all }
        let dot = ns.range(of: ".", options: .backwards)
        guard dot.location != NSNotFound,
              dot.location > 0,
              dot.location < ns.length - 1 else { return all }
        return NSRange(location: 0, length: dot.location)
    }

    // MARK: - 待人处理的预选

    /// 一次重命名的预选请求（名字 + 是否是文件夹）。
    private struct Pending {
        let name: String
        let isFolder: Bool
        let deadline: Date
    }

    /// 只留最近一次请求；主线程访问。
    private static var pending: Pending?
    private static var observer: NSObjectProtocol?
    /// 自检用：当前挂着的预选请求
    static var pendingNameForTest: String? { pending?.name }

    /// 进入重命名时调用（**同步**，不要放进异步回调里）。
    ///
    /// 为什么不能只设一次：
    /// 1. 文本框获得焦点时系统自己会全选一次，而 SwiftUI 把焦点交给 field editor 的
    ///    时刻不确定（`@FocusState` 是异步生效的），所以不能只赌某一次时序；
    /// 2. 这里改成「盯住开始编辑这一事件」：`NSControl.textDidBeginEditing` 一响就设一次
    ///    选区（同步投递，不排队），另外再在 1.6 秒内每 60ms 补查 —— 兜住
    ///    「系统在通知之后又全选一次」的情况。
    /// 3. 每次设置前都确认「框里还是原来的文件名、选区还没被动过」：
    ///    用户一打字或自己拖选了字就立刻收手，绝不覆盖用户的输入。
    static func arm(name: String, isFolder: Bool) {
        // 新的重命名开始：上一次挂着的请求立刻作废（否则会去改这次输入框的选区）
        pending = nil
        let base = baseNameRange(for: name, isFolder: isFolder)
        let full = NSRange(location: 0, length: (name as NSString).length)
        // 整名选中（文件夹等）：系统默认就是全选，不用管
        guard base != full else { return }

        pending = Pending(name: name, isFolder: isFolder,
                          deadline: Date().addingTimeInterval(2))
        installObserver()
        startWatch()
    }

    /// 按规则设置一次选区：只在「系统全选」或「刚进编辑态的光标」这两种
    /// 未被动过的状态下动手；返回是否已经设好（调用方用它区分后续行为）。
    @discardableResult
    static func applyIfSafe(_ editor: NSTextView, name: String, isFolder: Bool,
                            alreadyApplied: Bool) -> Bool {
        let base = baseNameRange(for: name, isFolder: isFolder)
        let full = NSRange(location: 0, length: (name as NSString).length)
        let current = editor.selectedRange
        if current == base { return true }
        let untouched = current == full || (!alreadyApplied && current.length == 0)
        guard untouched else { return alreadyApplied }
        editor.selectedRange = base
        return true
    }

    /// 输入框一进入编辑态就设一次选区（不依赖 `@FocusState` 的异步时序）。
    ///
    /// ⚠️ `queue` 必须给 nil：这样通知在投递线程（主线程）上**同步**送达，
    /// 不会排到主队列里等——既保证紧跟「开始编辑」之后生效，也保证自检里能验证。
    private static func installObserver() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSControl.textDidBeginEditingNotification,
            object: nil, queue: nil
        ) { note in
            guard let p = pending, Date() < p.deadline else { return }
            guard let field = note.object as? NSTextField, field.stringValue == p.name else { return }
            guard let editor = field.currentEditor() as? NSTextView else { return }
            applyIfSafe(editor, name: p.name, isFolder: p.isFolder, alreadyApplied: false)
        }
    }

    /// 短间隔补查：系统可能先发「开始编辑」、再全选，所以要能纠正回来。
    private static func startWatch() {
        let stop = Date().addingTimeInterval(1.6)
        var applied = false
        func tick() {
            guard Date() < stop, let p = pending else { return }
            if let editor = focusedFieldEditor(containing: p.name) {
                applied = applyIfSafe(editor, name: p.name, isFolder: p.isFolder,
                                      alreadyApplied: applied)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { tick() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { tick() }
    }

    /// 当前正在编辑、且内容正好是 `name` 的文本框 field editor。
    ///
    /// 用「文本框的 field editor + 内容完全等于文件名」两条一起确认，避免把搜索框、
    /// 地址栏之类的其它输入框误当成重命名框（它们的内容不会正好是文件名）。
    /// ⚠️ 不能只认 `isFieldEditor`：SwiftUI 的 `TextField` 用的是自己的 field editor
    /// 子类（`_SystemTextFieldFieldEditor`），那个标记并不为真。
    private static func focusedFieldEditor(containing name: String) -> NSTextView? {
        for window in NSApp.windows where window.isVisible {
            guard let tv = window.firstResponder as? NSTextView else { continue }
            if tv.string == name, tv.isEditable { return tv }
        }
        return nil
    }
}

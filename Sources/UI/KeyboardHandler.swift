import AppKit
import SwiftUI

// MARK: - 键盘事件处理（挂在中间内容区）

struct KeyboardHandler: ViewModifier {
    @ObservedObject var state: TabState
    @ObservedObject var tab: FolderTab

    private struct KeyCatcher: NSViewRepresentable {
        let onKey: (NSEvent) -> Bool
        func makeNSView(context: Context) -> CatcherView {
            let v = CatcherView()
            v.onKey = onKey
            return v
        }
        func updateNSView(_ nsView: CatcherView, context: Context) {
            nsView.onKey = onKey
        }

        final class CatcherView: NSView {
            var onKey: ((NSEvent) -> Bool)?
            var monitor: Any?
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if monitor == nil {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                        guard let self = self, self.window != nil, self.window == event.window else {
                            return event
                        }
                        // 正在输入（有**可编辑**的文本控件焦点）时不拦截。
                        // 不能只看 firstResponder 是不是 NSTextView：地址栏退出编辑态后
                        // 它的 field editor 仍是 firstResponder，若因此放行，
                        // ⌘V 会走到菜单栏被当成文本粘贴，文件粘贴就没反应了。
                        let editing = AppDelegate.isEditingText(self.window)
                        if editing { return event }
                        return self.onKey?(event) == true ? nil : event
                    }
                }
            }
            override func removeFromSuperview() {
                if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
                super.removeFromSuperview()
            }
            deinit {
                if let m = monitor { NSEvent.removeMonitor(m) }
            }
        }
    }

    func body(content: Content) -> some View {
        content.background(
            KeyCatcher { event in handle(event) }
        )
    }

    private func handle(_ e: NSEvent) -> Bool {
        Self.handleKeyEvent(e, state: state, tab: tab)
    }

    /// 内容区拿到键盘事件后的统一处理。
    ///
    /// ⚠️ 这里是 ⌘V 的**第二条入口**（第一条是菜单栏「粘贴」）。
    /// 两条路必须走同一个粘贴逻辑（`TabState.performPasteInteractive`）：
    /// 曾经这里直接调 `FileActions.paste(copy: true)`，于是剪切后按 ⌘V
    /// 永远是"复制"—— 源文件没被移走、灰色也不清，目录里还堆出一堆「xxx 2」副本。
    /// 自检会直接调用这个方法（构造 ⌘V 事件）来守住这条路径。
    static func handleKeyEvent(_ e: NSEvent, state: TabState, tab: FolderTab) -> Bool {
        let cmd = e.modifierFlags.contains(.command)
        let opt = e.modifierFlags.contains(.option)
        let shift = e.modifierFlags.contains(.shift)

        switch e.keyCode {
        case 51, 117: // Delete / Forward Delete
            // 网络位置里的项是挂载点 / 服务器地址，不能删
            if NetworkView.applies(to: tab.listingURL) { NSSound.beep(); return true }
            let sel = tab.selectedItems
            guard !sel.isEmpty else { return false }
            if opt {
                FileActions.deleteImmediately(sel.map { $0.url })
            } else {
                FileActions.trash(sel.map { $0.url })
            }
            tab.clearSelection()
            tab.reload(force: true)
            return true

        case 36, 76: // Return / Enter
            if let p = tab.primarySelection {
                if shift, p.url.isFileURL {
                    tab.owner?.addTab(at: p.isFolderLike ? p.url : p.url.deletingLastPathComponent())
                } else {
                    tab.open(p)
                }
                return true
            }
            if tab.selectedItems.isEmpty {
                // 进入地址栏编辑
                tab.beginEditingPath()
                return true
            }
            return false

        case 123: // left
            if !tab.selectedURLs.isEmpty { return false }
            if cmd { return false }
            tab.goBack()
            return true
        case 124: // right
            if !tab.selectedURLs.isEmpty { return false }
            if cmd { return false }
            tab.goForward()
            return true
        case 126: // up
            if !tab.selectedURLs.isEmpty { return false }
            tab.goUp()
            return true

        case 49: // space
            if let p = tab.primarySelection {
                QuickLookBridge.shared.toggle(urls: [p.url])
                return true
            }
            return false

        default:
            break
        }

        // F5 = 刷新（键盘上的 F5 默认是系统功能键，
        // 菜单里的 key equivalent 有时会被系统先吃掉，这里再兜一层）
        if e.keyCode == 96, e.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty {
            tab.refresh()
            return true
        }

        // Ctrl+A 也全选（照顾从 Windows 过来的习惯；macOS 上 ⌘A 是标准）
        if e.modifierFlags.contains(.control), !cmd,
           e.charactersIgnoringModifiers?.lowercased() == "a" {
            tab.selectAll(); return true
        }

        // 字母快捷键
        guard cmd else {
            // 不按修饰键时，用字符跳转（首字母）
            if let chars = e.charactersIgnoringModifiers, !chars.isEmpty,
               !shift, !opt, chars.count == 1 {
                let ch = chars.lowercased()
                if let hit = tab.displayed.first(where: { $0.name.lowercased().hasPrefix(ch) }) {
                    tab.selectedURLs = [hit.url]
                    return true
                }
            }
            return false
        }

        switch e.charactersIgnoringModifiers?.lowercased() ?? "" {
        case "a":
            tab.selectAll(); return true
        case "c":
            if tab.selectedItems.isEmpty {
                FileActions.copyPath([tab.listingURL])
            } else {
                FileActions.copyFileURLs(tab.selectedItems.map { $0.url })
            }
            return true
        case "x":
            // ⌘X 剪切：全部选中项一起进剪贴板（Windows 式 —— 只做标记，源文件仍在，
            // 图标变半透明；⌘V 才真正 move）。
            // ⚠️ 以前这里没有 "x" 分支，选中多个文件后按 ⌘X 完全没反应，
            // 用户只能一个个剪切（或走右键菜单）。
            if NetworkView.applies(to: tab.listingURL) { NSSound.beep(); return true }
            let urls = tab.selectedItems.map { $0.url }
            guard !urls.isEmpty else { return true }
            FileActions.cutFileURLs(urls)
            return true
        case "v":
            // 剪切 → 移动并清掉灰色；复制 → 拷贝。内部会刷新目标目录和所有受影响的源目录
            // （网络位置是虚拟目录，粘贴为空操作，FileClipboard 已拦截）
            state.performPasteInteractive(into: tab.listingURL)
            return true
        case "o":
            if let p = tab.primarySelection {
                tab.open(p, useDefaultApp: opt)
            }
            return true
        case "f":
            state.searchFocusedToken += 1
            return true
        case "i":
            if let p = tab.primarySelection, p.url.isFileURL { RowActions.showInfo([p.url]) }
            return true
        default:
            return false
        }
    }
}

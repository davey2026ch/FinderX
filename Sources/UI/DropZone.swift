import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 拖拽落点区域（内容区四周的高亮与接收）
struct DropZoneOverlay: NSViewRepresentable {
    /// 投放目标目录
    let directory: URL
    /// 落点判定：传入拖拽的屏幕坐标，返回真正应该投放到的目录
    /// （用于"拖到某个文件夹图标上 → 进那个文件夹"，而不是一律进当前目录）
    var resolveDestination: ((CGPoint) -> URL)?
    /// 所属窗口状态（完成后由传输中心刷新相关标签页）
    var owner: TabState? = nil
    /// 完成后回调
    var onFinish: ((FileActions.DropResult) -> Void)?

    func makeNSView(context: Context) -> NSView {
        let v = DropZoneNSView()
        v.directory = directory
        v.owner = owner
        v.resolveDestination = resolveDestination
        v.onFinish = onFinish
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let v = nsView as? DropZoneNSView else { return }
        v.directory = directory
        v.owner = owner
        v.resolveDestination = resolveDestination
        v.onFinish = onFinish
    }
}

final class DropZoneNSView: NSView {
    var directory: URL = URL(fileURLWithPath: "/")
    var owner: TabState?
    var resolveDestination: ((CGPoint) -> URL)?
    var onFinish: ((FileActions.DropResult) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        // 注册能接收的拖拽类型（系统标准 + 本应用自己的）
        registerForDraggedTypes([DragPasteboard.paths, DragPasteboard.finderxPaths,
                                 .fileURL, NSPasteboard.PasteboardType("public.file-url")])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 必须**始终参与命中测试**，否则系统不会把 draggingEntered 等事件发给它。
    ///
    /// （之前写成"只有拖拽中才返回自己"，结果是死锁：
    ///   要收到 draggingEntered 才认为在拖拽，但命中测试不通过就永远收不到 draggingEntered。）
    ///
    /// 为了不挡住点击，这个视图被放在 SwiftUI 内容的 **.background** 层：
    /// 上层内容是 SwiftUI 的 hosting view，点击由它先处理；
    /// 只有落在真正空白处（下层）的拖拽才由这里接。
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point)
    }

    // MARK: NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
            NSLog("[FXDROP] DropZone entered")
        }
        updateHighlight(sender, on: true)
        return operation(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateHighlight(sender, on: true)
        return operation(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        updateHighlight(nil, on: false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        updateHighlight(nil, on: false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        updateHighlight(nil, on: false)

        let urls = DragPasteboard.urls(from: sender)
        guard !urls.isEmpty else { return false }

        // 落点换算成窗口坐标，再交给上层判断"是不是压在某个文件夹图标上"
        let windowPoint = convert(sender.draggingLocation, from: nil)
        let dest = resolveDestination?(windowPoint) ?? directory

        // 本应用内部拖拽 → 移动；外部拖入（访达等）→ 复制（与访达一致）
        // 后台搬运 + 进度条 + 完成提示；完成后传输中心自动刷新目标与源目录
        let job = TransferCenter.shared.startDrop(urls: urls, into: dest,
                                                  copying: !DragPasteboard.isInternal(sender),
                                                  owner: owner) { [weak self] result in
            self?.onFinish?(result)
        }
        return job != nil
    }

    /// 决定显示"移动"还是"复制"光标
    private func operation(_ sender: NSDraggingInfo) -> NSDragOperation {
        DragPasteboard.isInternal(sender) ? .move : .copy
    }

    /// 拖拽悬停时的边框高亮
    private func updateHighlight(_ sender: NSDraggingInfo?, on: Bool) {
        guard let layer = layer else { return }
        // 拖拽是从**本窗口**发起的（在同一个窗口里搬文件）时不画这圈高亮：
        // 整块内容区被蓝框罩住，很像"有别的窗口在往这里拖文件"，体验很怪。
        // 跨窗口 / 外部拖入时照常高亮（那时确实需要告诉用户"可以放这里"）。
        let fromThisWindow = (sender?.draggingSource as? NSView)?.window === window
        let show = on && !fromThisWindow
        layer.borderWidth = show ? 3 : 0
        layer.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
    }
}

// MARK: - 拖拽触发（应用级鼠标监听）

/// 管理所有"可拖拽区域"，并把鼠标拖动分派给对应的拖拽源。
///
/// 为什么用应用级监听而不是让视图自己接事件：
/// 任何接管鼠标事件的 NSView 都会**吞掉点击**，导致选中/双击打开/框选失灵。
/// 用 `NSEvent.addLocalMonitorForEvents`（和框选同一套机制）可以只"旁听"，
/// 不拦截事件本身，其它交互完全不受影响。

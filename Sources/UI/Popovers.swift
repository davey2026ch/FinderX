import SwiftUI

/// 所有可弹出的浮层的标识
enum PopoverID: Hashable {
    case sortMenu
    case viewMenu
    case newItemMenu
    case favoritesMenu
}

/// 浮层锚点：一个透明视图，用于给 popover 定位
final class AnchorView: NSView {
    static func find(in root: NSView, id: PopoverID) -> NSView? {
        for sub in root.subviews {
            if let a = sub as? AnchorView, a.popoverID == id { return a }
            if let found = find(in: sub, id: id) { return found }
        }
        return nil
    }
    var popoverID: PopoverID = .sortMenu
}

/// 在 SwiftUI 层级中放置一个锚点
struct PopoverAnchor: NSViewRepresentable {
    let id: PopoverID
    func makeNSView(context: Context) -> NSView {
        let v = AnchorView()
        v.popoverID = id
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? AnchorView)?.popoverID = id
    }
}

// MARK: - 轻量浮层

final class PopoverPresenter {
    private var popovers: [NSPopover] = []
    private var monitors: [Any] = []

    func present(_ vc: NSViewController, relativeTo view: NSView, width: CGFloat, height: CGFloat, arrow: NSRectEdge = .maxY) {
        closeAll()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = vc
        pop.contentSize = NSSize(width: width, height: height)
        popovers.append(pop)
        pop.show(relativeTo: view.bounds, of: view, preferredEdge: arrow)
    }

    func closeAll() {
        for p in popovers where p.isShown { p.performClose(nil) }
        popovers.removeAll()
        // 关闭锚点视图上的高亮
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
    }
}

extension NSPopover {
    var anchorView: NSView? {
        // 通过私有路径获取定位视图（不可用时返回 nil，仅用于样式细节）
        nil
    }
}

// MARK: - 给 SwiftUI 用的居中定位工具

func windowContentView() -> NSView? {
    NSApp.keyWindow?.contentView ?? NSApp.mainWindow?.contentView
}

import AppKit
import SwiftUI

/// 「按住标签拖出去变成独立窗口」的拖拽过程。
///
/// 流程：按住标签拖动超过阈值 → 出现一个跟着鼠标走的小浮块 → 松手后在松手的位置
/// 以该标签开一个新窗口。
///
/// ⚠️ 不能在拖动途中就把标签从原窗口摘下来（第一版这样做过）：
/// 原窗口里的标签视图在鼠标还按着的时候被移除，AppKit 会接着把这次按下
/// 当成"拖动窗口"继续处理，于是**原窗口会跟着鼠标一起跑**。
final class TabDragController {
    private weak var delegate: AppDelegate?

    /// 拖动过程中的浮动预览（一个透明的小面板，不接收鼠标事件，
    /// 鼠标事件仍然送到原窗口，手势才能继续拿到移动事件）
    private var panel: NSPanel?
    /// 手势拿不到松手事件时的兜底（每帧检查鼠标键是否还按着）
    private var timer: Timer?
    private var tabID: UUID?
    private var source: TabState?
    private var grabOffset: CGPoint = .zero

    init(delegate: AppDelegate?) {
        self.delegate = delegate
    }

    func begin(tab: FolderTab, cursor: NSPoint, grabOffset: CGPoint, source: TabState) {
        end(cursor: nil)   // 保险：上一次没结束干净就先收掉
        tabID = tab.id
        self.source = source
        self.grabOffset = grabOffset

        let size = TabDragChipView.size(for: tab.title)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isMovable = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.transient, .fullScreenNone, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: TabDragChipView(title: tab.title))
        self.panel = panel
        movePanel(to: cursor)
        panel.orderFrontRegardless()

        // 手势那边每次移动也会调用 update，这里再用定时器兜底：
        // 手势拿不到松手事件（比如视图被刷新）时也能在松手后收尾
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
            guard let self = self, self.panel != nil else { t.invalidate(); return }
            let mouse = NSEvent.mouseLocation
            self.movePanel(to: mouse)
            if (NSEvent.pressedMouseButtons & 1) == 0 {
                t.invalidate()
                self.timer = nil
                self.end(cursor: mouse)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func update(cursor: NSPoint) {
        guard panel != nil else { return }
        movePanel(to: cursor)
    }

    private func movePanel(to cursor: NSPoint) {
        guard let panel = panel else { return }
        let size = panel.frame.size
        // 浮块挂在鼠标下方：鼠标在浮块顶边中间偏左，看起来像"捏着"标签的左端
        panel.setFrameOrigin(NSPoint(x: cursor.x - size.width / 2 + 30,
                                     y: cursor.y - size.height - 4))
    }

    func end(cursor: NSPoint?) {
        timer?.invalidate()
        timer = nil
        let closing = panel
        panel = nil
        closing?.close()

        guard let tabID = tabID, let source = source else { return }
        self.tabID = nil
        self.source = nil
        delegate?.detachTab(tabID, cursor: cursor ?? NSEvent.mouseLocation,
                            grabOffset: grabOffset, sourceTabController: source)
    }
}

/// 窗口摆位（纯计算，方便单独验证）
enum WindowPlacement {
    /// 让鼠标"抓"在新窗口标签栏的同一位置上（松手前后鼠标相对标签的位置不变）
    static func origin(size: NSSize, cursor: NSPoint, grabOffset: CGPoint) -> NSPoint {
        // 标签栏在窗口顶部：鼠标在窗口顶边下方 grabOffset.y 处
        let raw = NSPoint(x: cursor.x - grabOffset.x, y: cursor.y + grabOffset.y - size.height)
        return clamp(raw, size: size, around: cursor)
    }

    /// 窗口整体限制在鼠标所在屏幕的可见区域内
    static func clamp(_ origin: NSPoint, size: NSSize, around point: NSPoint) -> NSPoint {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        guard let vis = screen?.visibleFrame else { return origin }
        var o = origin
        if size.width < vis.width {
            o.x = min(max(o.x, vis.minX + 8), vis.maxX - size.width - 8)
        } else {
            o.x = vis.minX
        }
        if size.height < vis.height {
            o.y = min(max(o.y, vis.minY + 8), vis.maxY - size.height - 8)
        } else {
            o.y = vis.minY
        }
        return o
    }
}

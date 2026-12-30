import AppKit
import SwiftUI

// MARK: - 图标 / 缩略图大小缩放（Ctrl / ⌘ + 滚轮）
//
// 交互沿用 Windows 资源管理器的习惯：按住 Ctrl 滚动滚轮，图标（含图片 / 视频缩略图）放大或缩小。
// 用户把 Ctrl 键映射成了 Command 键，所以 `.command` 也一并识别。
//
// 做法：在图标视图上挂一个透明 NSView，装一条应用级滚动事件监听。
// 只有「鼠标在图标区域内 + 按着 Ctrl/⌘ + 有滚动量」才消费事件并改 iconSize，
// 其余情况原样放行（正常滚动列表不受影响）。

enum IconZoom {
    static let minSize: CGFloat = 48
    static let maxSize: CGFloat = 256
    static let defaultSize: CGFloat = 96

    /// Ctrl（含用户把 Ctrl 映射成 Command 的情况）
    static func isZoomModifier(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.contains(.control) || flags.contains(.command)
    }

    /// 根据滚动量算新的图标尺寸（纯函数，自检可直接验证）
    /// - Parameters:
    ///   - deltaY: NSEvent.scrollingDeltaY，正值（向上滚）= 放大
    ///   - precise: 触控板等精确滚动：按像素平滑缩放；普通滚轮按格跳 10pt
    static func nextSize(current: CGFloat, deltaY: CGFloat, precise: Bool) -> CGFloat {
        guard deltaY != 0 else { return current }
        let step: CGFloat
        if precise {
            step = max(-24, min(24, deltaY * 0.45))
        } else {
            step = deltaY > 0 ? 10 : -10
        }
        let raw = min(maxSize, max(minSize, current + step))
        // 取到 0.5pt，避免触控板微动造成尺寸抖动 / 重排过于频繁
        let rounded = (raw * 2).rounded() / 2
        return min(maxSize, max(minSize, rounded))
    }
}

struct ScrollWheelZoomMonitor: NSViewRepresentable {
    let state: TabState

    func makeNSView(context: Context) -> ScrollWheelZoomView {
        let v = ScrollWheelZoomView()
        v.state = state
        return v
    }

    func updateNSView(_ nsView: ScrollWheelZoomView, context: Context) {
        nsView.state = state
    }
}

final class ScrollWheelZoomView: NSView {
    weak var state: TabState?
    private var monitor: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 不参与命中测试，不挡任何点击 / 拖拽 / 滚动
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { removeMonitor() } else { installMonitor() }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self = self else { return e }
            return self.process(e) ? nil : e
        }
    }

    private func removeMonitor() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }

    deinit { removeMonitor() }

    /// 返回 true 表示已消费（缩放），false 交回系统正常滚动
    func process(_ e: NSEvent) -> Bool {
        guard let win = window else { return false }
        if let ew = e.window {
            guard ew === win else { return false }
        } else {
            guard NSApp.keyWindow === win else { return false }
        }
        return apply(deltaY: e.scrollingDeltaY, precise: e.hasPreciseScrollingDeltas,
                     modifiers: e.modifierFlags, atWindowPoint: e.locationInWindow)
    }

    /// 真正的缩放逻辑（不依赖 NSEvent，便于自检直接验证）
    /// - Parameter windowPoint: 窗口坐标（左下原点），与 NSEvent.locationInWindow 一致
    @discardableResult
    func apply(deltaY: CGFloat, precise: Bool, modifiers: NSEvent.ModifierFlags,
               atWindowPoint windowPoint: NSPoint) -> Bool {
        guard IconZoom.isZoomModifier(modifiers) else { return false }
        // 鼠标必须在图标区域内（在侧边栏 / 预览栏滚轮不该改图标大小）
        let p = convert(windowPoint, from: nil)
        guard bounds.contains(p) else { return false }
        guard let st = state, deltaY != 0 else { return false }
        let next = IconZoom.nextSize(current: st.iconSize, deltaY: deltaY, precise: precise)
        if next != st.iconSize { st.iconSize = next }
        return true
    }
}

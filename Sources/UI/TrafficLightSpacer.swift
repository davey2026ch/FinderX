import AppKit
import SwiftUI

/// 标签栏左侧给红绿灯让出的宽度。
///
/// 实测三个按钮最右侧的 x 约为 69pt（close 9~23、mini 32~46、zoom 55~69）。
/// 所以只需要「69 + 一点缝隙」，不需要 76 甚至 84 —— 多出来的就是视觉上那条空白。
struct TrafficLightSpacer: NSViewRepresentable {
    /// 按钮右侧到标签之间保留的缝隙
    private static let gap: CGFloat = 8
    /// 量不到按钮时的兜底值
    private static let fallback: CGFloat = 77

    /// SwiftUI 里给这个占位视图用的固定宽度（与实测值一致）
    static let defaultWidth: CGFloat = 77

    final class View: NSView {
        override var isFlipped: Bool { true }
        private var measured: CGFloat = TrafficLightSpacer.fallback

        override var intrinsicContentSize: NSSize {
            NSSize(width: measured, height: 1)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            remeasure()
            // 窗口刚建立时按钮可能还没就位，下一轮再量一次
            DispatchQueue.main.async { [weak self] in self?.remeasure() }
        }

        override func layout() {
            super.layout()
            remeasure()
        }

        private func remeasure() {
            let need = TrafficLightSpacer.requiredWidth(for: window)
            if abs(need - measured) > 0.5 {
                measured = need
                invalidateIntrinsicContentSize()
            }
        }
    }

    /// 红绿灯按钮的垂直中心（相对窗口顶部）。
    ///
    /// 系统的红绿灯固定在窗口左上角，但我们自己的标签栏是 48pt 高、内容垂直居中，
    /// 两者差约 12pt —— 看起来就是"红绿灯偏高、和标签不对齐"。
    /// 这里量出真实位置，供标签栏把内容下移对齐。
    static func trafficLightCenterFromTop(for window: NSWindow?) -> CGFloat? {
        guard let window = window,
              let b = window.standardWindowButton(.closeButton),
              let content = window.contentView else { return nil }
        // 转到 contentView 坐标系（非 flipped，原点在左下）
        let frame = b.convert(b.bounds, to: content)
        let centerYFromBottom = frame.midY
        let topInset = content.bounds.height - centerYFromBottom
        // 窗口是 fullSizeContentView，contentView 高度 = 整个窗口内容区
        return topInset
    }

    /// 读取三个按钮的最右侧位置。
    /// 关键：用按钮「父视图」坐标系（与标签栏同样是 x 向右增大），
    /// 不要用 to: nil 转窗口坐标 —— 窗口原点在左下角，算出来的 x 会失真。
    static func requiredWidth(for window: NSWindow?) -> CGFloat {
        guard let window = window else { return fallback }
        var maxRight: CGFloat = 0
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = window.standardWindowButton(type) else { continue }
            let frameInParent = b.convert(b.bounds, to: b.superview)
            maxRight = max(maxRight, frameInParent.maxX)
        }
        guard maxRight > 0 else { return fallback }
        return min(110, maxRight + gap)
    }

    func makeNSView(context: Context) -> View { View() }

    func updateNSView(_ nsView: View, context: Context) {
        nsView.invalidateIntrinsicContentSize()
    }
}

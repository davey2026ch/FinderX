import AppKit
import SwiftUI

/// 内容区与预览区之间的可拖动分隔手柄。
/// 向右拖 → 预览变窄；向左拖 → 预览变宽。
struct PreviewResizeHandle: View {
    @Binding var width: CGFloat
    @State private var hovering = false
    @State private var dragging = false
    /// 按下那一刻的宽度；DragGesture.translation 是从按下点起的累计位移，
    /// 必须基于起始宽度计算，不能在 onChanged 里用当前 width 累减（会跳变）。
    @State private var startWidth: CGFloat = 0
    private let minWidth: CGFloat = 220

    /// 左侧已经占掉的宽度（侧边栏 + 分隔线）。由 RootView 传入，用来算"最宽能拉到多少"。
    var reservedLeft: CGFloat = 0
    /// 内容区至少保留多少 —— 这是唯一的"上限"来源：
    /// 不再是写死的 700pt（用户反馈想拉更宽），而是**拉到内容区只剩这么宽**就停。
    private let minContentWidth: CGFloat = 240

    private var maxWidth: CGFloat {
        let winW = NSApp.keyWindow?.contentView?.bounds.width
            ?? NSScreen.main?.visibleFrame.width ?? 1440
        return max(minWidth + 80, winW - reservedLeft - 7 - minContentWidth)
    }

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 7)
            .contentShape(Rectangle())
            .overlay(alignment: .center) {
                Rectangle()
                    .fill(Color(Theme.separator))
                    .frame(width: (hovering || dragging) ? 2 : 1)
            }
            .overlay(alignment: .center) {
                if hovering || dragging {
                    Capsule()
                        .fill(Color(Theme.accent).opacity(0.55))
                        .frame(width: 3, height: 34)
                }
            }
            .onHover { h in
                hovering = h
                if h { NSCursor.resizeLeftRight.push() } else { NSCursor.resizeLeftRight.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if !dragging {
                            dragging = true
                            startWidth = width
                        }
                        // 向右为正 → 预览宽度减小
                        let newW = startWidth - value.translation.width
                        width = min(maxWidth, max(minWidth, newW))
                    }
                    .onEnded { _ in dragging = false }
            )
            .instantHelp("拖动调整预览栏宽度")
            .onDisappear { if hovering { NSCursor.resizeLeftRight.pop() } }
    }
}

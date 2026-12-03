import SwiftUI

/// 预览栏收起后，贴在**内容区右上方**的小按钮 —— 点一下把预览栏展开。
///
/// 位置约定：展开按钮与预览栏标题栏里的收起按钮保持**同一水平位置**（都靠上），
/// 这样用户视线不用上下跳。收起前在那个高度，收起后还在那个高度。
struct ExpandPreviewButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.trailing")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(hovering ? Color(Theme.accent) : Color(Theme.textSecondary))
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(hovering ? Color(Theme.hover) : Color(Theme.chromeBg).opacity(0.92))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color(Theme.stroke), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .instantHelp("展开预览栏 (⌘P)")
    }
}

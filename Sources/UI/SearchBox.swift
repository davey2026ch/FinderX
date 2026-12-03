import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 顶栏搜索框
struct SearchBox: View {
    @Binding var text: String
    var placeholder: String
    /// 由外部触发的聚焦令牌：变化时自动聚焦（用于 ⌘F）
    var focusToken: Int = 0
    @FocusState private var focused: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(Theme.textTertiary))
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($focused)
                .onSubmit { }
            if !text.isEmpty {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(Color(Theme.textTertiary))
                    .onTapGesture { text = "" }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color(Theme.inputBg)))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(focused ? Color(Theme.accent) : Color(Theme.stroke), lineWidth: focused ? 1.5 : 1)
        )
        .onHover { hovering = $0 }
        .onTapGesture { focused = true }
        .onChange(of: focusToken) { _, _ in focused = true }
    }
}

// MARK: - 地址栏点击容器

/// 用一个真实的 NSView 承载整块地址栏的点击。
/// SwiftUI 的 onTapGesture 在「多层 frame/background 叠加」时经常收不到第一次点击，
/// 这会让用户觉得「必须点两下才能编辑路径」。交给 AppKit 处理最可靠。

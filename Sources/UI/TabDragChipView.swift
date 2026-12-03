import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 拖出标签时的跟手浮块
struct TabDragChipView: View {
    let title: String

    static func size(for title: String) -> NSSize {
        let textWidth = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        let w = min(max(textWidth + 48, 130), 220)
        return NSSize(width: w, height: TitleBarMetrics.tabItemHeight + 12)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(Theme.accent))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color(Theme.textPrimary))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: TitleBarMetrics.tabItemHeight)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(Theme.tabActive))
                .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color(Theme.accent).opacity(0.35), lineWidth: 1)
        )
        .padding(.top, 12)
    }
}

/// 标签栏拖放的执行逻辑。
///
/// 抽成独立类型是因为两条路都要用：`TabItemView` 上挂的 onDrop（落在具体标签上）
/// 与 `TabBarDropDelegate`（兜底/空白处）。

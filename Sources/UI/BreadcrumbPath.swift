import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 面包屑路径（默认显示形态）
struct BreadcrumbPath: View {
    let url: URL
    /// 打开包（.app 等）时，末尾再补一段包内名称
    var packageURL: URL?
    var onNavigate: (URL) -> Void
    var onEdit: () -> Void

    @State private var available: CGFloat = 0

    private static let fontSize: CGFloat = 12
    private static let segPadX: CGFloat = 5        // 每段文字左右内边距
    private static let sepWidth: CGFloat = 13      // 竖线 + 两端间距
    private static let iconWidth: CGFloat = 21     // 文件夹图标 + 间距

    private static let folderIcon: NSImage = {
        let img = NSWorkspace.shared.icon(for: .folder)
        img.size = NSSize(width: 15, height: 15)
        return img
    }()

    private var crumbs: [(String, URL)] {
        var c = PathUtil.breadcrumbs(for: url)
        if let pkg = packageURL {
            c.append((pkg.lastPathComponent, pkg))
        }
        if c.isEmpty { c = [(PathUtil.displayName(for: url), url)] }
        return c
    }

    var body: some View {
        let all = crumbs
        let plan = fit(all)
        HStack(spacing: 0) {
            Image(nsImage: Self.folderIcon)
                .frame(width: 15, height: 15)
                .padding(.trailing, 6)
                .allowsHitTesting(false)

            if plan.truncated {
                Button(action: onEdit) {
                    Text("…")
                        .font(.system(size: Self.fontSize, weight: .medium))
                        .foregroundColor(Color(Theme.textTertiary))
                        .padding(.horizontal, 3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .instantHelp("显示完整路径 / 编辑")
                separator
            }

            ForEach(Array(plan.indices.enumerated()), id: \.offset) { pos, idx in
                let crumb = all[idx]
                CrumbSegment(name: crumb.0,
                             isCurrent: pos == plan.indices.count - 1,
                             hoverHelp: crumb.1.path,
                             action: { onNavigate(crumb.1) })
                if pos < plan.indices.count - 1 { separator }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 25)
        .clipped()
        // 用 background 量宽度（不能放 overlay：那会把可点区域铺满整条）
        .background(
            GeometryReader { g in
                Color.clear.preference(key: BreadcrumbWidthKey.self, value: g.size.width)
            }
        )
        .onPreferenceChange(BreadcrumbWidthKey.self) { w in
            if abs(w - available) > 0.5 { available = w }
        }
    }

    private var separator: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 7.5, weight: .semibold))
            .foregroundColor(Color(Theme.textTertiary))
            .padding(.horizontal, 3)
            .allowsHitTesting(false)
    }

    /// 从最后一段往前装，装不下就停：返回要显示的下标 + 是否隐藏了祖先。
    private func fit(_ all: [(String, URL)]) -> (indices: [Int], truncated: Bool) {
        guard !all.isEmpty else { return ([], false) }
        var picked: [Int] = []
        var used: CGFloat = Self.iconWidth
        // 还没量到宽度时先只显示当前文件夹，避免第一帧把整条撑开
        let limit = available > 0 ? available - 8 : 0
        var i = all.count - 1
        while i >= 0 {
            let w = Self.textWidth(all[i].0) + Self.segPadX * 2
            let need = w + (picked.isEmpty ? 0 : Self.sepWidth)
            if picked.isEmpty || used + need <= limit {
                used += need
                picked.insert(i, at: 0)
                i -= 1
            } else {
                break
            }
        }
        return (picked, picked.first != 0)
    }

    /// 和 SwiftUI 的 `.system(size: 12)` 对齐的文本宽度（用于决定显示到第几层）
    private static func textWidth(_ s: String) -> CGFloat {
        (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width.rounded(.up)
    }
}

private struct BreadcrumbWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 面包屑里的一段：悬停有淡色底，点一下跳到这一层
private struct CrumbSegment: View {
    let name: String
    let isCurrent: Bool
    var hoverHelp: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Text(name)
            .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
            .foregroundColor(Color(isCurrent ? Theme.textPrimary : Theme.textSecondary))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(Theme.hover).opacity(hovering && !isCurrent ? 1 : 0))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { if !isCurrent { action() } }
            .instantHelp(isCurrent ? hoverHelp : "跳到 \(name)")
    }
}

// MARK: - 搜索框

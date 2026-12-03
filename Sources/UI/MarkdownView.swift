import SwiftUI

/// Markdown 预览视图：把解析出的块按层级排版。
struct MarkdownView: View {
    let blocks: [MarkdownPreview.Block]
    var truncated: Bool = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(blocks) { block in
                    render(block)
                }
                if truncated {
                    Text("内容过长，仅显示前 512 KB")
                        .font(.system(size: 10))
                        .foregroundColor(Color(Theme.textTertiary))
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(Theme.inputBg))
        .overlay(Rectangle().stroke(Color(Theme.separator), lineWidth: 1))
    }

    @ViewBuilder
    private func render(_ block: MarkdownPreview.Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(MarkdownPreview.inline(text))
                .font(.system(size: headingSize(level), weight: level <= 2 ? .bold : .semibold))
                .foregroundColor(Color(Theme.textPrimary))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level <= 2 ? 4 : 2)

        case .paragraph(let text):
            Text(MarkdownPreview.inline(text))
                .font(.system(size: 11.5))
                .foregroundColor(Color(Theme.textPrimary))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

        case .bullet(let depth, let text):
            HStack(alignment: .top, spacing: 5) {
                Text(depth == 0 ? "•" : "◦")
                    .font(.system(size: 11))
                    .foregroundColor(Color(Theme.textSecondary))
                Text(MarkdownPreview.inline(text))
                    .font(.system(size: 11.5))
                    .foregroundColor(Color(Theme.textPrimary))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.leading, CGFloat(depth) * 12)

        case .ordered(let index, let depth, let text):
            HStack(alignment: .top, spacing: 5) {
                Text("\(index).")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color(Theme.textSecondary))
                Text(MarkdownPreview.inline(text))
                    .font(.system(size: 11.5))
                    .foregroundColor(Color(Theme.textPrimary))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.leading, CGFloat(depth) * 12)

        case .quote(let text):
            HStack(alignment: .top, spacing: 7) {
                Rectangle()
                    .fill(Color(Theme.accent).opacity(0.5))
                    .frame(width: 2)
                Text(MarkdownPreview.inline(text))
                    .font(.system(size: 11.5))
                    .foregroundColor(Color(Theme.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .code(let language, let body):
            VStack(alignment: .leading, spacing: 3) {
                if let lang = language, !lang.isEmpty {
                    Text(lang)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(Color(Theme.textTertiary))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(body)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(Color(Theme.textPrimary))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(Theme.card))
            .overlay(Rectangle().stroke(Color(Theme.separator), lineWidth: 1))

        case .rule:
            Rectangle()
                .fill(Color(Theme.separator))
                .frame(height: 1)
                .padding(.vertical, 3)
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 16
        case 2: return 14
        case 3: return 12.5
        default: return 11.5
        }
    }
}

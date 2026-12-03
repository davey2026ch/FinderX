import SwiftUI

/// PPT 逐页预览：把每一页排成一个卡片，整页可纵向滚动。
///
/// 相比之前的 QuickLook 整页缩略图，这里：
/// - 每一页都能看到正文文字（不再是缩到看不清的小图）
/// - 可以一直往下滚，逐页翻阅
/// - 幻灯片里的图片也会显示出来
struct PPTXPreviewView: View {
    let deck: PPTXParser.Deck
    @State private var currentPage: Int = 1

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(deck.slides) { slide in
                        slideCard(slide)
                            .id(slide.id)
                    }
                }
                .padding(10)
            }
            .overlay(alignment: .bottomTrailing) {
                // 页码指示：滚动时也能知道看到第几页
                Text("\(currentPage) / \(deck.slides.count)")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(Color(Theme.textSecondary))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(Theme.chromeBg).opacity(0.92))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color(Theme.separator), lineWidth: 1)
                    )
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(Theme.inputBg))
        .overlay(Rectangle().stroke(Color(Theme.separator), lineWidth: 1))
    }

    @ViewBuilder
    private func slideCard(_ slide: PPTXParser.Slide) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            // 页头：页码 + 标题
            HStack(spacing: 5) {
                Text("第 \(slide.id) 页")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Color(Theme.accent))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(Theme.accent).opacity(0.12))
                    )

                if let title = slide.title {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(Theme.textPrimary))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            // 图片
            ForEach(Array(slide.images.enumerated()), id: \.offset) { _, img in
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: 200)
                    .background(Color.white)
                    .overlay(Rectangle().stroke(Color(Theme.separator), lineWidth: 1))
            }

            // 正文
            if !slide.lines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(slide.lines.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 4) {
                            Text("·")
                                .font(.system(size: 9))
                                .foregroundColor(Color(Theme.textTertiary))
                            Text(line)
                                .font(.system(size: 10.5))
                                .foregroundColor(Color(Theme.textPrimary))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(Theme.card))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(Color(Theme.separator), lineWidth: 1)
        )
        .onAppear { currentPage = slide.id }
    }
}

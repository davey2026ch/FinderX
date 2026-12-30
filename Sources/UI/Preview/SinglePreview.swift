import AppKit
import PDFKit
import SwiftUI

/// 单个文件的预览（右侧预览栏的主体）
struct SinglePreview: View {
    let item: FileItem
    @ObservedObject var tab: FolderTab
    @StateObject private var loader = PreviewLoader()
    /// 大图预览的缩放比例（1 = 适应窗口）。切换文件后重置为 1。
    @State private var zoom: CGFloat = 1

    var body: some View {
        // 布局：顶部信息栏固定高度，**其余空间全部给预览内容**。
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Color(Theme.separator))
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, 8)
                .padding(.bottom, 8)
            // 只有"大图"类内容才显示缩放条
            if isZoomable {
                zoomBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { reload() }
        .onChange(of: item.url) { _, _ in
            reload()
            zoom = 1
        }
    }

    /// 图片 / PDF / Office 缩略图可缩放
    private var isZoomable: Bool {
        switch loader.payload {
        case .image, .pdf, .quickLook: return true
        default: return false
        }
    }

    /// 缩放控制条：横向滑块拖动缩放，配 +/- 与复位。
    ///
    /// 滚轮刻意**不**做缩放：长文档（PDF）必须能一路滚着看全文，
    /// 拦截滚轮会让"按住 ⌘ 时完全滚不动"，用户会以为滚轮坏了。
    private var zoomBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "minus.magnifyingglass")
                .font(.system(size: 11))
                .foregroundColor(Color(Theme.textSecondary))
                .onTapGesture { zoom = max(0.5, zoom - 0.25) }
            Slider(value: $zoom, in: 0.5...4, step: 0.05)
                .frame(height: 18)
            Image(systemName: "plus.magnifyingglass")
                .font(.system(size: 11))
                .foregroundColor(Color(Theme.textSecondary))
                .onTapGesture { zoom = min(4, zoom + 0.25) }
            Button("\(Int(zoom * 100))%") { zoom = 1 }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(Color(Theme.accent))
                .frame(width: 42)
                .instantHelp("点击复位为适应窗口")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(Color(Theme.chromeBg))
        .overlay(alignment: .top) { Rectangle().fill(Color(Theme.separator)).frame(height: 1) }
    }

    private func reload() {
        // 未挂载的网络服务器（smb:// 等）不是本地目录，不读磁盘；预览里显示连接卡片
        if item.isNetworkServer { return }
        loader.load(url: item.url,
                    isDirectory: item.isFolderLike,
                    isPackage: item.isPackagesOrApp && !item.isFolderLike)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let symbol = item.symbolOverride {
                    Image(systemName: symbol)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundColor(Color(red: 0.26, green: 0.58, blue: 0.94))
                } else if item.isApplication || item.isPackagesOrApp {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                        .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                } else if item.isFolderLike {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 26))
                        .foregroundColor(Color(red: 0.32, green: 0.66, blue: 0.96))
                } else {
                    Image(systemName: IconResolver.symbol(for: item.url, isDirectory: false))
                        .font(.system(size: 24))
                        .foregroundColor(Color(IconResolver.accentColor(for: item.url)))
                }
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Color(Theme.textPrimary))
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                // 只保留最有用的信息：类型 + 文件大小
                Text(subtitleText)
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(Theme.textTertiary))
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        if item.isNetworkServer {
            networkServerCard
        } else {
            loadedContent
        }
    }

    /// 未挂载的网络服务器：显示地址 + 连接按钮
    private var networkServerCard: some View {
        VStack(spacing: 10) {
            Image(systemName: item.symbolOverride ?? "network")
                .font(.system(size: 40, weight: .ultraLight))
                .foregroundColor(Color(Theme.accent).opacity(0.85))
            Text("网络服务器")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Color(Theme.textSecondary))
            Text(item.url.absoluteString)
                .font(.system(size: 11))
                .foregroundColor(Color(Theme.textTertiary))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
            Button("连接") { tab.open(item) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    @ViewBuilder
    private var loadedContent: some View {
        switch loader.payload {
        case .image(let img):
            // 保持图片本身的宽高比。
            //
            // 容器已经按**真实像素比例**算好了目标框（见 aspect(of:)），
            // 所以这里只需让图片填满这个框即可，比例自然不变。
            //
            // ⚠️ 千万别再加 `.aspectRatio(contentMode: .fit)`：
            // 在 NSHostingView 里与 `maxWidth/maxHeight: .infinity` 组合会出现
            // "内容区全白、图片完全不绘制"（实测踩过），
            // 而且 fit 会在容器里再缩一次，导致放大不生效。
            ZoomableContent(zoom: $zoom, aspect: Self.aspect(of: img)) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .background(Color(Theme.inputBg))
            }
            .padding(.horizontal, 14)

        case .markdown(let blocks):
            MarkdownView(blocks: blocks, truncated: loader.textTruncated)
                .padding(.horizontal, 14)

        case .slideshow(let deck):
            PPTXPreviewView(deck: deck)
                .padding(.horizontal, 14)

        case .quickLook(let img):
            // Office / zip：系统缩略图，放大后可用滚动条查看。
            // ⚠️ 这里必须 `.resizable()` **不加** `.aspectRatio(contentMode: .fit)`：
            // 外层 NSScrollView 已经按正确比例把宿主撑到了目标尺寸，
            // 再加 fit 会让图片在宿主里又缩一次（表现为"放大后几乎没变大"）。
            ZoomableContent(zoom: $zoom, aspect: Self.aspect(of: img)) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .background(Color.white)
            }
            .padding(.horizontal, 10)

        case .text(let s):
            VStack(alignment: .leading, spacing: 6) {
                ScrollView([.vertical, .horizontal], showsIndicators: true) {
                    Text(s)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color(Theme.textPrimary))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(Theme.inputBg))
                .overlay(Rectangle().stroke(Color(Theme.separator), lineWidth: 1))
                .padding(.horizontal, 14)

                if loader.textTruncated {
                    Text("内容过长，仅显示前 \(PreviewLoader.textLimit / 1000) KB")
                        .font(.system(size: 10))
                        .foregroundColor(Color(Theme.textTertiary))
                        .padding(.horizontal, 14)
                }
            }

        case .pdf(let doc):
            ZoomableContent(zoom: $zoom) {
                PDFPreview(view: doc, pageCount: doc.pageCount)
                    .background(Color.white)
            }
            .padding(.horizontal, 14)

        case .movie(let url):
            VideoPreview(url: url)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 14)

        case .audio(let url):
            AudioPreview(url: url, item: item)
                .padding(.horizontal, 14)
                // 每个音频文件一份独立播放器状态，绝不沿用上一个文件的
                .id(url)

        case .folder(let kids):
            FolderContentsPreview(items: kids)

        case .iconOnly:
            VStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                    .resizable().aspectRatio(contentMode: .fit)
                    .frame(width: 96, height: 96)
                Text("应用/内容包")
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(Theme.textTertiary))
            }
            .frame(maxWidth: .infinity)

        case .unsupported:
            if loader.isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 30)
            } else {
                VStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                        .resizable().aspectRatio(contentMode: .fit)
                        .frame(width: 72, height: 72)
                    Text("无法预览此类型")
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(Theme.textTertiary))
                    Button("用默认应用打开") {
                        tab.open(item, useDefaultApp: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
    }

    /// 图片宽高比（0 表示未知，交给容器自己决定）
    ///
    /// ⚠️ 不能用 `img.size`：NSImage 的 size 是"逻辑点"，QuickLook 出的缩略图
    /// 逻辑尺寸常常是 1x1 或很小，算出来的比例完全失真（放大后基本没变化）。
    /// 必须取**真实像素尺寸**（representations 里最大的那个）。
    static func aspect(of img: NSImage) -> CGFloat {
        var w: CGFloat = 0, h: CGFloat = 0
        for rep in img.representations {
            w = max(w, CGFloat(rep.pixelsWide))
            h = max(h, CGFloat(rep.pixelsHigh))
        }
        if w <= 0 || h <= 0 {
            let s = img.size
            w = s.width; h = s.height
        }
        return (w > 0 && h > 0) ? w / h : 0
    }

    /// 标题下方的一行：类型 · 大小
    private var subtitleText: String {
        if item.symbolOverride != nil, !item.kind.isEmpty { return item.kind }
        if item.isFolderLike { return "文件夹" }
        let kind = item.kind.isEmpty ? item.ext.uppercased() + " 文件" : item.kind
        let size = Fmt.fileSize(item.size)
        return size.isEmpty ? kind : "\(kind) · \(size)"
    }
}

/// 文件夹预览：显示里面前若干项的缩略图网格
struct FolderContentsPreview: View {
    let items: [FileItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(items.count) 项")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(Color(Theme.textTertiary))
                .padding(.horizontal, 14)
            // 文件夹里条目多时网格会超过预览栏高度，必须能滚动查看，否则后面的看不到
            ScrollView(.vertical, showsIndicators: true) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 6)], spacing: 8) {
                    ForEach(items) { kid in
                        VStack(spacing: 3) {
                            if kid.isApplication {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: kid.url.path))
                                    .resizable().aspectRatio(contentMode: .fit).frame(width: 30, height: 30)
                            } else if kid.isFolderLike {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 22))
                                    .foregroundColor(Color(red: 0.42, green: 0.71, blue: 0.98))
                            } else {
                                Image(systemName: IconResolver.symbol(for: kid.url, isDirectory: false))
                                    .font(.system(size: 20))
                                    .foregroundColor(Color(IconResolver.accentColor(for: kid.url)))
                            }
                            Text(kid.name)
                                .font(.system(size: 9))
                                .foregroundColor(Color(Theme.textSecondary))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .truncationMode(.middle)
                        }
                        .frame(height: 62)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

import AppKit
import AVKit
import PDFKit

// MARK: - 预览类型

/// 预览内容（已经加载好、可以直接画的东西）
enum PreviewPayload: Equatable {
    case image(NSImage)
    case text(String)
    /// Markdown 渲染后的块（标题/段落/代码块…）
    case markdown([MarkdownPreview.Block])
    /// Office / zip 等由系统 QuickLook 出的缩略图
    case quickLook(NSImage)
    /// PPT 逐页内容（自己解析 pptx，可翻页滚动）
    case slideshow(PPTXParser.Deck)
    case pdf(PDFDocument)
    case movie(URL)
    case audio(URL)
    case folder([FileItem])
    case iconOnly
    case unsupported
}

/// 一个文件该用哪种方式预览。
///
/// 判断顺序很重要（和以前那条 if 链完全一致）：
/// 目录 → Markdown → PPT（按文件头判断，不看扩展名）→ QuickLook（Office/zip）
/// → 图片 → PDF → 视频 → 音频 → 文本。
enum PreviewKind {
    case folder
    case markdown
    case slideshow
    case quickLook
    case image
    case pdf
    case movie
    case audio
    case text
    case unsupported

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tiff", "tif",
        "bmp", "ico", "icns", "raw", "cr2", "nef", "psd",
    ]
    private static let movieExtensions: Set<String> = [
        "mp4", "mov", "m4v", "avi", "mkv", "webm", "flv", "wmv", "mpg", "mpeg",
    ]
    private static let audioExtensions: Set<String> = [
        "mp3", "wav", "aac", "flac", "m4a", "aiff", "aif", "ogg", "opus",
    ]
    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]

    init(url: URL, isDirectory: Bool, isPackage: Bool) {
        let ext = url.pathExtension.lowercased()

        if isDirectory && !isPackage { self = .folder; return }
        if Self.markdownExtensions.contains(ext) { self = .markdown; return }
        // PPT 不能只看扩展名：实测有 .ppt 文件内容其实是 zip（标准 pptx），
        // 按文件头判断才靠得住。
        if ["pptx", "pptm", "ppt"].contains(ext), ZIPProbe.hasSlides(url: url) {
            self = .slideshow
            return
        }
        if QuickLookThumbnailer.canHandle(ext) { self = .quickLook; return }
        if Self.imageExtensions.contains(ext) || isPackage { self = .image; return }
        if ext == "pdf" { self = .pdf; return }
        if Self.movieExtensions.contains(ext) { self = .movie; return }
        if Self.audioExtensions.contains(ext) { self = .audio; return }
        self = .text
    }
}

// MARK: - 异步加载

/// 异步加载预览内容，避免阻塞主线程。
///
/// 每次换文件都会把 generation 加一，异步回调回来时对不上号就直接丢掉 ——
/// 否则快速上下键切换文件时，慢的那个会覆盖掉后选中的那个。
final class PreviewLoader: ObservableObject {
    @Published var payload: PreviewPayload = .unsupported
    @Published var isLoading = true
    @Published var textTruncated = false
    @Published var textEncoding = ""

    static let textLimit = 400_000

    private var currentURL: URL?
    private var generation = 0

    func load(url: URL, isDirectory: Bool, isPackage: Bool) {
        // 同一文件重复调用才跳过；换文件必须重新加载
        if currentURL == url && !isLoading && payload != .unsupported { return }
        currentURL = url
        generation += 1
        let gen = generation
        isLoading = true
        payload = .unsupported
        textTruncated = false

        switch PreviewKind(url: url, isDirectory: isDirectory, isPackage: isPackage) {
        case .folder:
            loadFolder(url, gen: gen)
        case .markdown:
            loadMarkdown(url, gen: gen)
        case .slideshow:
            loadSlideshow(url, gen: gen)
        case .quickLook:
            loadThumbnail(url, gen: gen)
        case .image:
            loadImage(url, isPackage: isPackage, gen: gen)
        case .pdf:
            loadPDF(url, gen: gen)
        case .movie:
            deliver(.movie(url), gen: gen)
        case .audio:
            deliver(.audio(url), gen: gen)
        case .text:
            loadText(url, gen: gen)
        case .unsupported:
            deliver(.unsupported, gen: gen)
        }
    }

    /// 回到主线程、确认还是同一次加载，再写状态
    private func deliver(_ payload: PreviewPayload, gen: Int) {
        let apply = { [weak self] in
            guard let self = self, self.generation == gen else { return }
            self.payload = payload
            self.isLoading = false
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    // MARK: 各类加载

    private func loadFolder(_ url: URL, gen: Int) {
        BackgroundIO.queue.async { [weak self] in
            let kids = FileLoader.childPreview(of: url, limit: 300)
            self?.deliver(.folder(kids), gen: gen)
        }
    }

    /// Markdown：自己渲染成排版文本，比纯文本好读
    private func loadMarkdown(_ url: URL, gen: Int) {
        BackgroundIO.queue.async { [weak self] in
            let raw = PreviewLoader.readText(url: url)
            let blocks = raw.map { MarkdownPreview.parse($0.0) } ?? []
            let truncated = raw?.2 ?? false
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard self.generation == gen else { return }
                // 读不出内容时退回普通文本显示
                self.payload = blocks.isEmpty ? .unsupported : .markdown(blocks)
                self.textTruncated = truncated
                self.isLoading = false
            }
        }
    }

    /// PPT：自己解析，逐页可滚动查看正文（系统缩略图只能看第一页且看不清）
    private func loadSlideshow(_ url: URL, gen: Int) {
        BackgroundIO.queue.async { [weak self] in
            let deck = PPTXParser.parse(url: url)
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard self.generation == gen else { return }
                if let deck = deck, !deck.isEmpty {
                    self.payload = .slideshow(deck)
                    self.isLoading = false
                } else {
                    // 解析不出来时退回缩略图
                    QuickLookThumbnailer.shared.thumbnail(for: url) { img in
                        guard self.generation == gen else { return }
                        self.payload = img.map { .quickLook($0) } ?? .unsupported
                        self.isLoading = false
                    }
                }
            }
        }
    }

    /// Office 文档 / 压缩包：交给系统 QuickLook 出缩略图
    /// （WPS 与系统 Office 生成器都注册了）
    private func loadThumbnail(_ url: URL, gen: Int) {
        QuickLookThumbnailer.shared.thumbnail(for: url) { [weak self] img in
            guard let self = self, self.generation == gen else { return }
            self.payload = img.map { .quickLook($0) } ?? .unsupported
            self.isLoading = false
        }
    }

    private func loadImage(_ url: URL, isPackage: Bool, gen: Int) {
        BackgroundIO.queue.async { [weak self] in
            var img: NSImage? = nil
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               CGImageSourceGetCount(src) > 0 {
                // 不设 MaxPixelSize：设了会把长图（比如 800x2400）压成 533x1600，
                // 而外层仍按原始比例算框，导致内容被裁到视口外（表现为预览全白）。
                // 直接用原图，缩放交给预览容器。
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                    img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
                if img == nil, let src2 = CGImageSourceCreateWithURL(url as CFURL, nil),
                   let cg2 = CGImageSourceCreateImageAtIndex(src2, 0, nil) {
                    img = NSImage(cgImage: cg2, size: NSSize(width: cg2.width, height: cg2.height))
                }
            }
            if img == nil {
                img = NSWorkspace.shared.icon(forFile: url.path)
            }
            let finalImage = img
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard self.generation == gen else { return }
                if isPackage {
                    self.payload = .iconOnly
                } else {
                    self.payload = finalImage.map { .image($0) } ?? .unsupported
                }
                self.isLoading = false
            }
        }
    }

    private func loadPDF(_ url: URL, gen: Int) {
        BackgroundIO.queue.async { [weak self] in
            let doc = PDFDocument(url: url)
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard self.generation == gen else { return }
                self.payload = doc.map { .pdf($0) } ?? .unsupported
                self.isLoading = false
            }
        }
    }

    private func loadText(_ url: URL, gen: Int) {
        BackgroundIO.queue.async { [weak self] in
            let text = PreviewLoader.readText(url: url)
            guard let self = self else { return }
            DispatchQueue.main.async {
                guard self.generation == gen else { return }
                if let (content, encoding, truncated) = text {
                    self.payload = .text(content)
                    self.textTruncated = truncated
                    self.textEncoding = encoding
                } else {
                    self.payload = .unsupported
                }
                self.isLoading = false
            }
        }
    }

    // MARK: 文本读取

    /// 尝试按常见编码读入文本；二进制文件返回 nil
    static func readText(url: URL) -> (String, String, Bool)? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let head = (try? fh.read(upToCount: 8192)) ?? Data()
        if head.isEmpty { return ("", "空文件", false) }
        // 二进制判定：NUL 字节，或大量不可打印控制字符，都视为二进制
        var nuls = 0
        var controls = 0
        for b in head {
            if b == 0 { nuls += 1 }
            else if b < 0x09 || (b > 0x0D && b < 0x20) { controls += 1 }
        }
        if Double(nuls) / Double(head.count) > 0.02 { return nil }
        if Double(controls) / Double(head.count) > 0.10 { return nil }

        guard let all = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let truncated = all.count > textLimit
        let slice = truncated ? all.prefix(textLimit) : all

        let candidates: [String.Encoding] = [.utf8, .unicode, .utf16LittleEndian, .utf16BigEndian, .isoLatin1, .macOSRoman]
        for enc in candidates {
            if let s = String(data: slice, encoding: enc) {
                return (s, encName(enc), truncated)
            }
        }
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: slice, encoding: gb18030) {
            return (s, "GB18030", truncated)
        }
        return nil
    }

    private static func encName(_ e: String.Encoding) -> String {
        switch e {
        case .utf8: return "UTF-8"
        case .unicode: return "UTF-16"
        case .isoLatin1: return "ISO-8859-1"
        case .macOSRoman: return "MacRoman"
        default: return "文本"
        }
    }
}

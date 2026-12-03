import AppKit
import Foundation

/// 解析 .pptx，把每一页幻灯片的文字与图片提取出来，供预览面板逐页滚动查看。
///
/// 为什么不用 QuickLook 缩略图：
/// 缩略图只给第一页的一张整页小图，多页 PPT 既看不清正文也翻不了页。
/// pptx 本质是 zip，每页是 `ppt/slides/slideN.xml`，文字在 `<a:t>` 里，
/// 图片关系在 `ppt/slides/_rels/slideN.xml.rels` 里 —— 直接读出来更清楚。
enum PPTXParser {

    /// 一页幻灯片
    struct Slide: Identifiable, Equatable {
        let id: Int          // 页码，从 1 开始
        let title: String?   // 标题占位符里的文字（如果能识别）
        let lines: [String]  // 正文段落
        let images: [NSImage]
    }

    /// 解析结果
    struct Deck: Equatable {
        let slides: [Slide]
        var isEmpty: Bool { slides.isEmpty }
    }

    static func parse(url: URL) -> Deck? {
        guard let archive = ZipLite(url: url) else { return nil }

        // 找出所有 slideN.xml，按页码排序
        var slideNumbers: [Int] = []
        for name in archive.entryNames {
            guard name.hasPrefix("ppt/slides/slide"),
                  name.hasSuffix(".xml"),
                  !name.contains("_rels"),
                  let n = Int(name.dropFirst("ppt/slides/slide".count).dropLast(4)) else { continue }
            slideNumbers.append(n)
        }
        slideNumbers.sort()
        guard !slideNumbers.isEmpty else { return nil }

        var slides: [Slide] = []
        for n in slideNumbers {
            let path = "ppt/slides/slide\(n).xml"
            guard let data = archive.data(for: path) else { continue }
            let texts = extractTexts(from: data)

            // 图片：从 rels 里找出幻灯片用到的 image 关系
            let images = extractImages(slideNumber: n, archive: archive)

            guard !texts.isEmpty || !images.isEmpty else { continue }
            let title = texts.first.flatMap { $0.count <= 60 ? $0 : nil }
            // 第一行若已当标题，正文里去掉它避免重复
            let body = (title != nil) ? Array(texts.dropFirst()) : texts
            slides.append(Slide(id: n, title: title, lines: body, images: images))
        }
        return Deck(slides: slides)
    }

    // MARK: - 文字

    /// 从 slideN.xml 里按段落顺序取出所有 `<a:t>` 文本
    private static func extractTexts(from data: Data) -> [String] {
        let parser = SlideXMLParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    // MARK: - 图片

    private static func extractImages(slideNumber: Int, archive: ZipLite) -> [NSImage] {
        let relsPath = "ppt/slides/_rels/slide\(slideNumber).xml.rels"
        guard let data = archive.data(for: relsPath) else { return [] }

        let parser = RelsParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()

        var out: [NSImage] = []
        for target in parser.imageTargets {
            // target 形如 ../media/image1.png
            let name = target.replacingOccurrences(of: "../", with: "ppt/")
            guard let imgData = archive.data(for: name),
                  let img = NSImage(data: imgData) else { continue }
            // 跳过极小装饰图（图标、线条）
            if img.size.width < 60 || img.size.height < 60 { continue }
            out.append(img)
        }
        return out.filter { $0.size.width >= 60 }
    }
}

// MARK: - XML 解析

/// 收集每个段落 `<a:p>` 里的文字，段落之间断开 —— 这样换行结构能保留
private final class SlideXMLParser: NSObject, XMLParserDelegate {
    private(set) var lines: [String] = []
    private var current = ""
    private var inText = false
    private var inParagraph = false

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        switch elementName {
        case "a:p":
            inParagraph = true
            current = ""
        case "a:t":
            inText = true
        case "a:br":
            if inParagraph { current += "\n" }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName: String?) {
        switch elementName {
        case "a:t":
            inText = false
        case "a:p":
            let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { lines.append(t) }
            current = ""
            inParagraph = false
        default:
            break
        }
    }
}

/// 读取 _rels 文件里的图片目标
private final class RelsParser: NSObject, XMLParserDelegate {
    private(set) var imageTargets: [String] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        guard elementName == "Relationship",
              let type = attributes["Type"],
              type.hasSuffix("/image"),
              let target = attributes["Target"] else { return }
        imageTargets.append(target)
    }
}

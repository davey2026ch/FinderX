import Foundation

/// 判断文件是不是 "zip 包"（PK\x03\x04）。
///
/// 用途：Office 2007+ 的 docx/xlsx/pptx 本质都是 zip 包。
/// 有些文件扩展名写着 .ppt / .doc / .xls（旧格式），但内容其实是新格式，
/// 只看扩展名会走错分支 —— 所以读文件头来确认。
enum ZIPProbe {
    static func isZip(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 4), head.count == 4 else { return false }
        // PK\x03\x04 / PK\x05\x06（空包）/ PK\x07\x08
        return head[0] == 0x50 && head[1] == 0x4B
    }

    /// 是否是可解析的 OOXML 包（zip 且含 [Content_Types].xml 或 ppt/ 目录）
    static func isOOXMLPackage(url: URL) -> Bool {
        guard isZip(url), let archive = ZipLite(url: url) else { return false }
        let names = archive.entryNames
        return names.contains("[Content_Types].xml") || names.contains { $0.hasPrefix("ppt/") || $0.hasPrefix("word/") || $0.hasPrefix("xl/") }
    }

    /// 内部是否真的含幻灯片
    static func hasSlides(url: URL) -> Bool {
        guard let archive = ZipLite(url: url) else { return false }
        return archive.entryNames.contains { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
    }
}

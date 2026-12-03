import Foundation
import SwiftUI

/// 轻量 Markdown 渲染。
///
/// 不引入第三方库：只用 AttributedString 的 Markdown 支持 +
/// 少量块级解析（标题、代码块、列表、引用、分隔线）。
/// 目标不是"完美排版"，而是在预览栏那一小块地方能看清结构。
enum MarkdownPreview {
    /// 一个块级元素
    enum Block: Identifiable, Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullet(depth: Int, text: String)
        case ordered(index: String, depth: Int, text: String)
        case quote(String)
        case code(language: String?, body: String)
        case rule

        var id: String {
            switch self {
            case .heading(let l, let t): return "h\(l)-\(t)"
            case .paragraph(let t): return "p-\(t)"
            case .bullet(let d, let t): return "b\(d)-\(t)"
            case .ordered(let i, let d, let t): return "o\(i)\(d)-\(t)"
            case .quote(let t): return "q-\(t)"
            case .code(let l, let b): return "c\(l ?? "")-\(b.prefix(40))"
            case .rule: return "hr"
            }
        }
    }

    /// 把 Markdown 源码切成块
    static func parse(_ source: String) -> [Block] {
        var blocks: [Block] = []
        let lines = source.components(separatedBy: .newlines)
        var i = 0
        var paragraph: [String] = []

        func flushParagraph() {
            let text = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            paragraph.removeAll()
        }

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)

            // 代码块 ```lang ... ```
            if line.hasPrefix("```") {
                flushParagraph()
                let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i])
                    i += 1
                }
                i += 1 // 跳过结束的 ```
                blocks.append(.code(language: lang.isEmpty ? nil : lang,
                                    body: body.joined(separator: "\n")))
                continue
            }

            // 空行
            if line.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // 分隔线
            if line == "---" || line == "***" || line == "___" {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }

            // 标题
            if line.hasPrefix("#") {
                let hashes = line.prefix(while: { $0 == "#" }).count
                if hashes <= 6 {
                    let rest = line.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
                    if !rest.isEmpty || hashes <= 6 {
                        flushParagraph()
                        blocks.append(.heading(level: hashes, text: rest))
                        i += 1
                        continue
                    }
                }
            }

            // 引用
            if line.hasPrefix(">") {
                flushParagraph()
                let rest = line.dropFirst().trimmingCharacters(in: .whitespaces)
                blocks.append(.quote(rest))
                i += 1
                continue
            }

            // 无序列表（支持 - * +，按缩进算层级）
            let indent = raw.prefix(while: { $0 == " " || $0 == "\t" }).count / 2
            if let first = line.first, "-*+".contains(first), line.count > 1,
               line.dropFirst().first == " " {
                flushParagraph()
                blocks.append(.bullet(depth: min(indent, 3),
                                      text: String(line.dropFirst(2))))
                i += 1
                continue
            }

            // 有序列表 1. 2) 等
            if let m = firstOrderedMatch(line) {
                flushParagraph()
                blocks.append(.ordered(index: m.index, depth: min(indent, 3), text: m.text))
                i += 1
                continue
            }

            // 普通段落
            paragraph.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    /// 匹配 `1. 文本` / `2) 文本`
    private static func firstOrderedMatch(_ line: String) -> (index: String, text: String)? {
        var digits = ""
        var idx = line.startIndex
        while idx < line.endIndex, line[idx].isNumber {
            digits.append(line[idx])
            idx = line.index(after: idx)
        }
        guard !digits.isEmpty, idx < line.endIndex else { return nil }
        let sep = line[idx]
        guard sep == "." || sep == ")" else { return nil }
        let after = line.index(after: idx)
        guard after < line.endIndex, line[after] == " " else { return nil }
        return (digits, String(line[line.index(after: after)...]))
    }

    /// 行内 Markdown（粗体、斜体、行内代码、链接）转 AttributedString
    static func inline(_ text: String) -> AttributedString {
        if let attr = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return attr
        }
        return AttributedString(text)
    }
}

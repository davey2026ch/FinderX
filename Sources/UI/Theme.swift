import AppKit
import SwiftUI

// MARK: - 配色

/// 动态颜色工具：在浅色/深色下各自解析
func dyn(light: NSColor, dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark ? dark : light
    }
}

/// Windows 11 文件资源管理器风格（浅色为主，同时兼顾深色模式）
enum Theme {
    static var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// 外观变化版本号，用于驱动 SwiftUI 重绘
    static private(set) var version: Int = 0
    static private(set) var cardBg = NSColor.white
    static private(set) var bg = NSColor.white
    static private(set) var fg = NSColor.black

    static func refresh() {
        if isDark {
            bg = NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1)
            cardBg = NSColor(srgbRed: 0.17, green: 0.17, blue: 0.18, alpha: 1)
            fg = NSColor(srgbRed: 0.92, green: 0.92, blue: 0.93, alpha: 1)
        } else {
            bg = NSColor.white
            cardBg = NSColor(srgbRed: 0.984, green: 0.984, blue: 0.988, alpha: 1)
            fg = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1)
        }
        version &+= 1
    }

    // 浅色
    static let winBg       = dyn(light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1))
    static let chromeBg    = dyn(light: NSColor(srgbRed: 0.973, green: 0.965, blue: 0.957, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.16, green: 0.16, blue: 0.17, alpha: 1))
    static let card        = dyn(light: NSColor(srgbRed: 0.976, green: 0.973, blue: 0.969, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.19, green: 0.19, blue: 0.20, alpha: 1))
    static let inputBg     = dyn(light: .white,
                                 dark:  NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1))
    static let stroke      = dyn(light: NSColor(srgbRed: 0.89, green: 0.886, blue: 0.878, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.27, green: 0.27, blue: 0.28, alpha: 1))
    static let strokeSoft  = dyn(light: NSColor(srgbRed: 0.925, green: 0.92, blue: 0.914, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.24, green: 0.24, blue: 0.25, alpha: 1))
    static let textPrimary = dyn(light: NSColor(srgbRed: 0.102, green: 0.102, blue: 0.114, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.94, green: 0.94, blue: 0.95, alpha: 1))
    static let textSecondary = dyn(light: NSColor(srgbRed: 0.361, green: 0.365, blue: 0.38, alpha: 1),
                                   dark:  NSColor(srgbRed: 0.70, green: 0.70, blue: 0.72, alpha: 1))
    static let textTertiary = dyn(light: NSColor(srgbRed: 0.541, green: 0.545, blue: 0.565, alpha: 1),
                                  dark:  NSColor(srgbRed: 0.55, green: 0.55, blue: 0.57, alpha: 1))
    static let accent      = dyn(light: NSColor(srgbRed: 0.0, green: 0.373, blue: 0.62, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.29, green: 0.60, blue: 0.88, alpha: 1))
    static let accentSoft  = dyn(light: NSColor(srgbRed: 0.898, green: 0.937, blue: 0.976, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.13, green: 0.24, blue: 0.35, alpha: 1))
    static let hover       = dyn(light: NSColor(srgbRed: 0.937, green: 0.933, blue: 0.929, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.24, green: 0.24, blue: 0.25, alpha: 1))
    static let pressed     = dyn(light: NSColor(srgbRed: 0.898, green: 0.894, blue: 0.890, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.28, green: 0.28, blue: 0.30, alpha: 1))
    static let tabActive   = dyn(light: NSColor.white,
                                 dark:  NSColor(srgbRed: 0.21, green: 0.21, blue: 0.22, alpha: 1))
    static let tabInactive = dyn(light: NSColor(srgbRed: 0.929, green: 0.925, blue: 0.918, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.15, green: 0.15, blue: 0.16, alpha: 1))
    static let selection   = dyn(light: NSColor(srgbRed: 0.0, green: 0.373, blue: 0.62, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.29, green: 0.60, blue: 0.88, alpha: 1))
    static let star        = dyn(light: NSColor(srgbRed: 0.96, green: 0.70, blue: 0.15, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.98, green: 0.76, blue: 0.30, alpha: 1))
    static let danger      = dyn(light: NSColor(srgbRed: 0.78, green: 0.20, blue: 0.18, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.94, green: 0.42, blue: 0.40, alpha: 1))
    static let separator   = dyn(light: NSColor(srgbRed: 0.898, green: 0.894, blue: 0.890, alpha: 1),
                                 dark:  NSColor(srgbRed: 0.25, green: 0.25, blue: 0.26, alpha: 1))
}

// MARK: - 字体

enum AppFont {
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }
    static func uiNS(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }
}

// MARK: - 图标映射

enum IconResolver {
    static func symbol(for url: URL, isDirectory: Bool) -> String {
        if isDirectory {
            let n = url.lastPathComponent.lowercased()
            switch n {
            case "desktop", "桌面": return "menubar.dock.rectangle"
            case "downloads", "下载": return "arrow.down.circle"
            case "documents", "文稿": return "doc.text"
            case "applications", "应用程序", "应用程序（Parallels）": return "square.grid.3x3.fill"
            case "pictures", "图片": return "photo"
            case "music", "音乐": return "music.note"
            case "movies", "影片": return "film"
            case "library", "资源库": return "books.vertical"
            case "public", "公共": return "person.2"
            case "users", "用户": return "person.crop.circle"
            default: return ""
            }
        }
        let ext = url.pathExtension.lowercased()
        if ["app", "appex", "xcodeproj", "workflow", "bundle", "framework", "playground"].contains(ext) {
            return "app.badge"
        }
        if ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "svg", "ico", "raw", "cr2", "nef"].contains(ext) {
            return "photo"
        }
        if ["mp4", "mov", "m4v", "mkv", "avi", "webm", "flv"].contains(ext) { return "film" }
        if ["mp3", "wav", "aac", "flac", "m4a", "aiff", "ogg"].contains(ext) { return "music.note" }
        if ["pdf"].contains(ext) { return "doc.richtext" }
        if ["zip", "rar", "7z", "tar", "gz", "bz2", "xz", "dmg", "iso"].contains(ext) { return "archivebox" }
        if ["swift", "py", "js", "ts", "tsx", "jsx", "html", "css", "scss", "json", "yml", "yaml", "toml",
            "sh", "zsh", "bash", "rb", "go", "rs", "c", "h", "cpp", "hpp", "java", "kt", "php", "sql", "xml",
            "md", "markdown", "txt", "log", "ini", "conf", "cfg", "plist"].contains(ext) {
            if ["md", "markdown", "rtf", "txt", "log"].contains(ext) { return "doc.plaintext" }
            return "chevron.left.forwardslash.chevron.right"
        }
        if ["doc", "docx", "pages", "rtf", "odt"].contains(ext) { return "doc.text" }
        if ["xls", "xlsx", "numbers", "csv", "tsv"].contains(ext) { return "tablecells" }
        if ["ppt", "pptx", "key", "odp"].contains(ext) { return "rectangle.on.rectangle" }
        if ["fig", "sketch", "xd", "psd", "ai"].contains(ext) { return "paintpalette" }
        if ["pkg", "mpkg"].contains(ext) { return "shippingbox" }
        return "doc"
    }

    static func accentColor(for url: URL) -> NSColor {
        let ext = url.pathExtension.lowercased()
        if ["app", "appex", "xcodeproj", "workflow"].contains(ext) {
            return NSColor(srgbRed: 0.42, green: 0.55, blue: 0.78, alpha: 1)
        }
        if ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "svg"].contains(ext) {
            return NSColor(srgbRed: 0.55, green: 0.42, blue: 0.78, alpha: 1)
        }
        if ["mp4", "mov", "m4v", "mkv"].contains(ext) { return NSColor(srgbRed: 0.85, green: 0.45, blue: 0.35, alpha: 1) }
        if ["mp3", "wav", "aac", "flac", "m4a"].contains(ext) { return NSColor(srgbRed: 0.35, green: 0.68, blue: 0.60, alpha: 1) }
        if ["pdf"].contains(ext) { return NSColor(srgbRed: 0.80, green: 0.30, blue: 0.28, alpha: 1) }
        if ["zip", "rar", "7z", "tar", "gz", "dmg"].contains(ext) { return NSColor(srgbRed: 0.75, green: 0.60, blue: 0.32, alpha: 1) }
        if ["swift", "py", "js", "ts", "html", "css", "json", "sh", "yml", "yaml", "go", "rs"].contains(ext) {
            return NSColor(srgbRed: 0.35, green: 0.55, blue: 0.72, alpha: 1)
        }
        if ["xls", "xlsx", "numbers", "csv"].contains(ext) { return NSColor(srgbRed: 0.30, green: 0.60, blue: 0.40, alpha: 1) }
        if ["doc", "docx", "pages", "rtf"].contains(ext) { return NSColor(srgbRed: 0.30, green: 0.45, blue: 0.78, alpha: 1) }
        if ["ppt", "pptx", "key"].contains(ext) { return NSColor(srgbRed: 0.85, green: 0.50, blue: 0.30, alpha: 1) }
        return NSColor(srgbRed: 0.62, green: 0.64, blue: 0.68, alpha: 1)
    }
}

// MARK: - 复用小控件

/// 可点击、带悬停反馈的图标按钮
struct IconButton: View {
    let systemName: String
    var size: CGFloat = 13
    var weight: Font.Weight = .regular
    var help: String = ""
    var enabled: Bool = true
    var tint: NSColor? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: weight))
            .foregroundColor(Color(tint ?? Theme.textSecondary).opacity(enabled ? 1 : 0.35))
            .frame(width: size + 16, height: size + 14)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(hovering && enabled ? Color(Theme.hover) : Color.clear)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { if enabled { action() } }
            .instantHelp(help.isEmpty ? systemName : help)
    }
}

/// 圆角小胶囊
struct Pill: View {
    var text: String
    var systemImage: String? = nil
    var filled: Bool = false
    var body: some View {
        HStack(spacing: 4) {
            if let s = systemImage {
                Image(systemName: s).font(.system(size: 10, weight: .semibold))
            }
            Text(text).font(.system(size: 11, weight: filled ? .semibold : .medium))
        }
        .foregroundColor(filled ? .white : Color(Theme.textSecondary))
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .background(
            Capsule().fill(filled ? Color(Theme.accent) : Color(Theme.hover))
        )
    }
}

/// 分割线
struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle()
            .fill(Color(Theme.separator))
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

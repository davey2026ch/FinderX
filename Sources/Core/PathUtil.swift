import AppKit
import Foundation

/// 路径相关的纯函数集合：标准化、解析用户输入、显示名、面包屑。
///
/// 这里**不放任何状态**，也不做文件系统写入 —— 全部是可以直接单测的小函数。
enum PathUtil {
    /// 两个 URL 是否指向同一个目录。
    ///
    /// ⚠️ 不要直接用 `URL == URL` 比较 `URL(resolvingAliasFileAt:)` 得到的结果和
    /// `appendingPathComponent` 得到的结果：路径字符串完全一样，`==` 却返回 false
    /// （实测 macOS 26），会导致"粘贴后目标目录不刷新"这类只在特定路径出现的问题。
    static func sameDirectory(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    /// 标准化路径（解析符号链接、去掉结尾 /）
    static func normalize(_ url: URL) -> URL {
        var u = url.standardizedFileURL
        // 解析 /tmp -> /private/tmp 等
        if let resolved = try? URL(resolvingAliasFileAt: u) {
            u = resolved.standardizedFileURL
        }
        return u
    }

    /// 把用户输入的路径变成可跳转的 URL。
    ///
    /// 设计原则：**只做最基本的展开，不做任何"猜"和"纠正"**。
    /// 用户输入 `/tmp` 就跳 `/tmp`，不要擅自改成 `/private/tmp`；
    /// 输入 `/Users/davey/Doc`（不存在）就报错，不要去猜是 Documents。
    ///
    /// 支持的输入形式：
    /// - 绝对路径：`/Users/davey`
    /// - 带 ~ ：`~/Documents`
    /// - 相对路径：`Documents`（相对**当前所在目录**，不是进程工作目录）
    /// - file:// URL
    /// - 带引号的路径（从终端复制过来时常见）
    static func resolve(_ raw: String, relativeTo base: URL? = nil) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast())
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !s.isEmpty else { return nil }

        if s.hasPrefix("file://"), let u = URL(string: s) {
            return FileManager.default.fileExists(atPath: u.path) ? u.standardizedFileURL : nil
        }

        // 网络是虚拟位置（/Network 不一定真实存在），地址栏输入也能跳过去
        if s == "/Network" || s == "网络" {
            return NetworkView.url
        }

        s = (s as NSString).expandingTildeInPath

        let url: URL
        if s.hasPrefix("/") {
            url = URL(fileURLWithPath: s)
        } else if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s) {
            // 允许直接输入 bundle id（如 com.apple.Safari）跳转到该应用
            url = appURL
        } else {
            // 相对路径：以当前标签页所在目录为基准
            let root = base ?? FileManager.default.homeDirectoryForCurrentUser
            url = root.appendingPathComponent(s)
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        return url.standardizedFileURL
    }

    static func prettyPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let p = url.path
        if p == home { return "~" }
        if p.hasPrefix(home + "/") { return "~" + p.dropFirst(home.count) }
        return p
    }

    /// 标签页标题
    static func displayName(for url: URL) -> String {
        let fm = FileManager.default
        let name = url.lastPathComponent
        if name.isEmpty { return "/" }
        switch url.path {
        case fm.homeDirectoryForCurrentUser.path: return url.lastPathComponent
        case "/": return "Macintosh HD"
        case "/Applications": return "应用程序"
        case "/Network": return "网络"
        case "/Users": return "用户"
        case "/System": return "系统"
        case "/Library": return "资源库"
        case NSTemporaryDirectory(): return "临时文件"
        default: break
        }
        if url.pathExtension.lowercased() == "app" {
            return url.deletingPathExtension().lastPathComponent
        }
        return name
    }

    /// 可浏览的包（.app 等）
    static func isBrowsablePackage(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["app", "appex", "xcodeproj", "bundle", "framework", "playground", "workflow", "rtfd", "pages", "numbers", "key"].contains(ext)
    }

    /// 面包屑片段：`[(显示名, 该层目录)]`，**从最顶层（磁盘）开始**，最后一段是当前目录。
    ///
    /// 与 Windows 资源管理器一致：`Macintosh HD › 用户 › davey › 下载 › 新建文件夹`。
    /// 每一段都带着自己的 URL，点哪一段就跳到哪一层。
    static func breadcrumbs(for url: URL) -> [(String, URL)] {
        let std = url.standardizedFileURL
        var parts: [(String, URL)] = [(rootVolumeName, URL(fileURLWithPath: "/"))]
        var acc = URL(fileURLWithPath: "/")
        for c in std.pathComponents where c != "/" {
            acc = acc.appendingPathComponent(c)
            parts.append((acc.path == "/Network" ? "网络" : c, acc))
        }
        return parts
    }

    /// 根磁盘的显示名（通常是 "Macintosh HD"）。取不到就退回 "/"。
    /// 只算一次：breadcrumbs 在地址栏每次重绘都会被调用。
    static let rootVolumeName: String = {
        let name = FileManager.default.displayName(atPath: "/")
        return name.isEmpty ? "/" : name
    }()
}

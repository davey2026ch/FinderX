import AppKit
import Foundation

// MARK: - 文件条目

struct FileItem: Identifiable, Hashable {
    let url: URL
    var name: String
    var isDirectory: Bool
    var isPackage: Bool = false
    var isSymlink: Bool = false
    var isAlias: Bool = false
    var isApplication: Bool = false
    var isHidden: Bool = false
    var size: Int64 = 0
    var modified: Date = .distantPast
    var kind: String = ""
    var tagColors: [Int] = []
    var linkTarget: String? = nil
    /// 自定义图标（SF Symbol 名）：网络位置里的服务器 / 网络共享卷用它覆盖默认的文件夹图标
    var symbolOverride: String? = nil

    var id: URL { url }

    var isFolderLike: Bool { isDirectory && !isPackage }
    var ext: String { url.pathExtension.lowercased() }
}

// MARK: - 目录列表加载（并行读取元数据）

enum FileLoader {
    private static let probeQueue = DispatchQueue(label: "app.probe", qos: .userInitiated, attributes: .concurrent)

    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey, .isAliasFileKey,
        .fileSizeKey, .totalFileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey,
        .fileResourceIdentifierKey, .nameKey, .isApplicationKey, .typeIdentifierKey,
        .tagNamesKey, .isReadableKey, .fileAllocatedSizeKey
    ]
    private static let resourceKeySet = Set(resourceKeys)

    /// 快速列出目录（仅在主线程做一次 readdir + 并行属性填充）
    static func quickList(_ dir: URL) -> [FileItem] {
        // 网络是虚拟位置（不要求磁盘上真有 /Network 目录），内容来自发现的服务与挂载的网络卷
        if NetworkView.applies(to: dir) { return NetworkView.items() }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue { return [makeItem(for: dir, resourceValues: nil)] }

        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [])
        } catch {
            return []
        }
        var items = entries.map { makeItem(for: $0, resourceValues: nil) }
        fillAttributes(&items)
        // 「应用程序」要按访达的规则并入 /System/Applications（见 ApplicationsView）
        if ApplicationsView.applies(to: dir) {
            items = ApplicationsView.merge(local: items, system: quickList(ApplicationsView.system))
        }
        return items
    }

    /// 只读目录项名（不填充属性），用于首帧快速显示
    static func quickListHeader(_ dir: URL) -> [FileItem] {
        if NetworkView.applies(to: dir) { return NetworkView.items() }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: []) else { return [] }
        var items = entries.map { url in
            var it = FileItem(url: url, name: url.lastPathComponent, isDirectory: false)
            // 用字典属性快速判断是否为目录（一次系统调用，比读完整属性快得多）
            var isD: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isD) {
                it.isDirectory = isD.boolValue
            }
            let ext = url.pathExtension.lowercased()
            it.isApplication = (ext == "app")
            it.isPackage = ["app", "appex", "xcodeproj", "bundle", "framework", "playground", "rtfd"].contains(ext)
            it.name = url.lastPathComponent
            return it
        }
        // 首帧也要合并系统应用，否则会先闪出一份"少了 47 个 App"的列表
        if ApplicationsView.applies(to: dir) {
            items = ApplicationsView.merge(local: items, system: quickListHeader(ApplicationsView.system))
        }
        return items
    }

    static func makeItem(for url: URL, resourceValues: URLResourceValues?) -> FileItem {
        var it = FileItem(url: url, name: url.lastPathComponent, isDirectory: false)
        apply(resourceValues, to: &it)
        return it
    }

    static func apply(_ v: URLResourceValues?, to it: inout FileItem) {
        guard let v = v else {
            // 无属性时按扩展名粗略判断
            it.isDirectory = false
            return
        }
        it.isDirectory = v.isDirectory ?? false
        it.isPackage = v.isPackage ?? false
        it.isSymlink = v.isSymbolicLink ?? false
        it.isAlias = v.isAliasFile ?? false
        it.isApplication = v.isApplication ?? false
        it.isHidden = v.isHidden ?? false
        // 🔴 替身（符号链接）的属性是按"链接本身"取的：指向 App 的替身
        // （/Applications/Safari.app → /System/Cryptexes/…/Safari.app 就是这种）
        // 会被读成 isDirectory=false / isApplication=false，
        // 于是 Safari 被当普通文件、画成一张空白文档图标（用户反馈的"有的 App 渲染失败"）。
        // 这里解析到真实目标再取一次属性。
        if it.isSymlink {
            let target = URL(fileURLWithPath: it.url.path).resolvingSymlinksInPath()
            if let tv = try? target.resourceValues(forKeys: resourceKeySet) {
                it.isDirectory = tv.isDirectory ?? it.isDirectory
                it.isPackage = tv.isPackage ?? it.isPackage
                it.isApplication = tv.isApplication ?? it.isApplication
            }
        }
        it.modified = v.contentModificationDate ?? .distantPast
        it.kind = v.localizedTypeDescription ?? ""
        // 普通文件用文件大小；包（.app 等）totalFileSize 就代表包内总大小
        if let t = v.totalFileSize {
            it.size = Int64(t)
        } else if let f = v.fileSize {
            it.size = Int64(f)
        } else {
            it.size = 0
        }
        it.tagColors = (v.tagNames ?? []).compactMap { tagColorIndex(for: $0) }
        if let n = v.name, !n.isEmpty { it.name = n }
    }

    /// 并行把资源属性填进条目
    /// 包（.app 等）的大小需要累加内部文件，系统对小包不提供 totalFileSize。
    /// 只对「可浏览的包」做，且放到后台队列，避免拖慢列表。
    static func packageSize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey],
                                    options: [.skipsHiddenFiles], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            if let s = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(s)
            }
        }
        return total
    }

    static func fillAttributes(_ items: inout [FileItem]) {
        guard !items.isEmpty else { return }
        let urls = items.map { $0.url }
        let count = items.count
        var results = [URLResourceValues?](repeating: nil, count: count)
        let lock = NSLock()
        let group = DispatchGroup()
        let chunk = max(1, count / max(1, ProcessInfo.processInfo.activeProcessorCount * 2))
        var i = 0
        while i < count {
            let start = i
            let end = min(count, i + chunk)
            group.enter()
            probeQueue.async {
                for k in start..<end {
                    let v = try? urls[k].resourceValues(forKeys: resourceKeySet)
                    lock.lock(); results[k] = v; lock.unlock()
                }
                group.leave()
            }
            i = end
        }
        group.wait()
        for k in 0..<count {
            apply(results[k], to: &items[k])
        }
        // ⚠️ 这里**不能**再逐个枚举应用包（.app 等）累加大小：
        // 系统对包不返回 totalFileSize，之前对每个「size == 0 的包」都做一次全目录树枚举，
        // 实测只列 /Applications 就要 650ms，进目录 / 选文件夹预览都会明显卡顿。
        // 现在包的大小显示为 "--"（与文件夹一致），换取列表秒开。
    }

    static func refresh(_ items: [FileItem]) -> [FileItem] {
        var copy = items
        for k in copy.indices {
            if let v = try? copy[k].url.resourceValues(forKeys: Set(resourceKeys)) {
                apply(v, to: &copy[k])
            }
        }
        return copy
    }

    /// 标签颜色（AppKit 标签色顺序：灰/绿/紫/蓝/黄/红/橙）
    static func tagColorIndex(for name: String) -> Int? {
        let map: [String: Int] = [
            "Gray": 0, "Green": 1, "Purple": 2, "Blue": 3, "Yellow": 4, "Red": 5, "Orange": 6,
            "灰色": 0, "绿色": 1, "紫色": 2, "蓝色": 3, "黄色": 4, "红色": 5, "橙色": 6
        ]
        return map[name]
    }

    static func tagColor(_ idx: Int) -> NSColor {
        let colors: [NSColor] = [
            NSColor(srgbRed: 0.62, green: 0.62, blue: 0.64, alpha: 1),
            NSColor(srgbRed: 0.30, green: 0.72, blue: 0.42, alpha: 1),
            NSColor(srgbRed: 0.60, green: 0.42, blue: 0.82, alpha: 1),
            NSColor(srgbRed: 0.28, green: 0.58, blue: 0.95, alpha: 1),
            NSColor(srgbRed: 0.95, green: 0.78, blue: 0.22, alpha: 1),
            NSColor(srgbRed: 0.92, green: 0.32, blue: 0.30, alpha: 1),
            NSColor(srgbRed: 0.98, green: 0.58, blue: 0.20, alpha: 1)
        ]
        return colors[max(0, min(colors.count - 1, idx))]
    }

    static func tagName(_ idx: Int) -> String {
        ["灰", "绿", "紫", "蓝", "黄", "红", "橙"][max(0, min(6, idx))]
    }

    /// 预览用：目录内条目（按名称排序、子文件夹在前，最多 limit 条）。
    ///
    /// ⚠️ 只读取判断"是不是文件夹 / 应用"所需的少量属性，**不做**完整属性填充和包大小枚举：
    /// - 以前直接取 `contentsOfDirectory` 的原始顺序（文件系统顺序），右侧预览看起来是乱的；
    /// - 以前还对每个条目读全部属性 + 枚举应用包大小，选一个含 App 的文件夹要等近 1 秒预览才出来。
    static func childPreview(of dir: URL, limit: Int = 300) -> [FileItem] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isApplicationKey]
        guard let entries = try? fm.contentsOfDirectory(at: dir,
                                                         includingPropertiesForKeys: Array(keys),
                                                         options: []) else { return [] }
        var items: [FileItem] = []
        items.reserveCapacity(entries.count)
        for url in entries {
            let v = try? url.resourceValues(forKeys: keys)
            var it = FileItem(url: url, name: url.lastPathComponent,
                              isDirectory: v?.isDirectory ?? false)
            it.isPackage = v?.isPackage ?? false
            it.isApplication = v?.isApplication ?? false
            items.append(it)
        }
        // 与主列表同一套排序：子文件夹在前，其余按名称（本地化自然排序）
        let sorted = sortItems(items, key: .name, ascending: true)
        return Array(sorted.prefix(max(0, limit)))
    }
}

// MARK: - 排序

enum SortKey: String, CaseIterable, Codable {
    case name, dateModified, size, kind
    var label: String {
        switch self {
        case .name: return "名称"
        case .dateModified: return "修改日期"
        case .size: return "大小"
        case .kind: return "种类"
        }
    }
}

func sortItems(_ items: [FileItem], key: SortKey, ascending: Bool, foldersFirst: Bool = true) -> [FileItem] {
    let cmp: (FileItem, FileItem) -> Bool = { a, b in
        if foldersFirst && a.isDirectory != b.isDirectory { return a.isDirectory }
        switch key {
        case .name:
            let r = a.name.localizedStandardCompare(b.name)
            if r != .orderedSame { return ascending ? r == .orderedAscending : r == .orderedDescending }
            return false
        case .dateModified:
            if a.modified != b.modified { return ascending ? a.modified < b.modified : a.modified > b.modified }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        case .size:
            if a.size != b.size { return ascending ? a.size < b.size : a.size > b.size }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        case .kind:
            if a.kind != b.kind {
                return ascending ? a.kind.localizedStandardCompare(b.kind) == .orderedAscending
                                 : a.kind.localizedStandardCompare(b.kind) == .orderedDescending
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    return items.sorted(by: cmp)
}

// MARK: - 格式化

enum Fmt {
    static let sizeFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useAll]
        f.isAdaptive = true
        return f
    }()

    static func fileSize(_ bytes: Int64) -> String {
        sizeFormatter.string(fromByteCount: max(0, bytes))
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy/M/d HH:mm"
        return f
    }()

    private static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    static func date(_ d: Date) -> String {
        if d == .distantPast { return "--" }
        return dateFormatter.string(from: d)
    }

    static func relativeDate(_ d: Date) -> String {
        if d == .distantPast { return "--" }
        let now = Date()
        let diff = now.timeIntervalSince(d)
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(Int(diff / 60)) 分钟前" }
        if Calendar.current.isDateInToday(d) { return shortDate.string(from: d) }
        if Calendar.current.isDateInYesterday(d) { return "昨天 " + shortDate.string(from: d).split(separator: " ").last.map(String.init)! }
        return dateFormatter.string(from: d)
    }

    static func count(_ n: Int) -> String {
        n > 9999 ? String(format: "%.1f万", Double(n) / 10000) : "\(n)"
    }
}

// MARK: - 包类型判定

extension FileItem {
    /// 是不是"可以钻进去看内容"的包（.app / .bundle / .pages 等）
    var isPackagesOrApp: Bool {
        isPackage || isApplication
            || ["app", "appex", "xcodeproj", "bundle", "framework",
                "playground", "workflow"].contains(ext)
    }

    /// 不是本地文件地址（例如网络位置里未挂载的 smb:// 服务器）
    var isNetworkServer: Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme != "file"
    }
}

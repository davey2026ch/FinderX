import AppKit
import CoreServices
import Darwin
import Foundation

/// 系统「最近使用」留痕的防护与清理。
///
/// 访达侧边栏的「最近使用」不是文件夹，而是按 Spotlight 元数据
/// `kMDItemLastUsedDate`（文件“最后打开时间”）实时筛出来的智能视图。
/// 用外部应用打开文件时，对方应用会往文件写扩展属性
/// `com.apple.lastuseddate#PS` 并更新 Spotlight 索引；索引里的这个字段
/// 只增不减 —— 只删扩展属性、再 `mdimport` 都不会把它变旧（实测）。
///
/// 实测可行的清法（不动文件内容、不动修改日期，最后把扩展属性也全部清掉）：
/// 1. 删掉 `com.apple.lastuseddate#PS`；
/// 2. 写一个很旧的 `com.apple.metadata:kMDItemLastUsedDate` 覆盖属性；
/// 3. `mdimport` 让索引接受这个旧时间；
/// 4. 删掉覆盖属性再 `mdimport` 一次 —— 索引里的最后使用时间变成空，
///    文件立刻从访达「最近使用」消失。
///
/// ⚠️ 这套覆盖只对 Spotlight 正常索引的目录有效（文稿、桌面、下载…）；
/// 隐藏目录、`/tmp` 之类的索引行为不同（实测覆盖不生效）。
///
/// 还有一个「最近使用」体系是 SharedFileList 的最近项目列表（苹果菜单 /
/// 程序坞 / 打开与保存对话框）：那份是 `~/Library/Application Support/
/// com.apple.sharedfilelist/` 下的 `.sfl4` 文件，直接删掉即可（系统会按需
/// 重建空列表）。
enum RecentsPrivacy {
    /// 打开文件时不写入系统「最近使用」。默认开（用户明确要求不留痕）。
    static let suppressKey = "suppressRecents"

    static let lastUsedXattr = "com.apple.lastuseddate#PS"
    static let overrideXattr = "com.apple.metadata:kMDItemLastUsedDate"
    /// 用来把索引里的“最后使用时间”改小；2001 年远在任何「最近使用」时间窗之外
    static let expiredStamp = "2001-01-01T00:00:00Z"

    private static let mdimportPath = "/usr/bin/mdimport"
    private static let mdfindPath = "/usr/bin/mdfind"

    /// 是否在打开文件时自动清除留痕
    static var suppressOnOpen: Bool { Prefs.shared.bool(suppressKey, true) }

    /// 打开文件（或文件夹、服务器地址）用的配置。关掉 `addsToRecentItems`
    /// 挡掉「最近使用的项目」菜单这一层的记录。
    static func openConfiguration(suppress: Bool) -> NSWorkspace.OpenConfiguration {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.addsToRecentItems = !suppress
        return cfg
    }

    // MARK: - 对外：不留痕地打开

    /// 走系统的“打开”服务打开 URL，并在打开后抹掉这次打开写下的
    /// “最后打开时间”。`withApplicationAt` 为空时用默认应用。
    static func open(_ url: URL, withApplicationAt app: URL? = nil) {
        let suppress = suppressOnOpen
        let cfg = openConfiguration(suppress: suppress)
        let completion: (NSRunningApplication?, Error?) -> Void = { _, _ in
            scheduleScrub(for: url)
        }
        if let app {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: cfg,
                                    completionHandler: completion)
        } else {
            NSWorkspace.shared.open(url, configuration: cfg, completionHandler: completion)
        }
    }

    // MARK: - 打开后的自动清理

    private static let scrubLock = NSLock()
    private static var pendingScrubPaths = Set<String>()

    /// 打开动作之后盯一小会儿：对方应用一般在收到打开事件后 0.2~0.6 秒写
    /// “最后打开时间”，冷启动可能更久。看见痕迹就清掉；确认干净后再收尾。
    /// 只处理普通文件（文件夹、.app 包不会出现在「最近使用」里，不去碰它们）。
    static func scheduleScrub(for url: URL) {
        guard url.isFileURL, suppressOnOpen else { return }
        let path = url.standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return }

        scrubLock.lock()
        if pendingScrubPaths.contains(path) {
            scrubLock.unlock()
            return
        }
        pendingScrubPaths.insert(path)
        scrubLock.unlock()

        DispatchQueue.global(qos: .utility).async {
            let begin = Date()
            var lastScrub = Date.distantPast
            var sawTrace = false
            var cleanSince: Date?
            while Date().timeIntervalSince(begin) < 15 {
                let traced = hasTrace(path)
                let now = Date()
                if traced {
                    sawTrace = true
                    cleanSince = nil
                    // 两次清理之间留间隔：连发会打乱索引的更新顺序（实测反而清不掉）
                    if now.timeIntervalSince(lastScrub) >= 1.0 {
                        clearLastUsedSync(path: path)
                        lastScrub = Date()
                    }
                } else if sawTrace {
                    // 看见过痕迹：清干净并稳定 2 秒后再收尾（防对方应用稍后又写一次）
                    if cleanSince == nil { cleanSince = now }
                    if let t = cleanSince, now.timeIntervalSince(t) >= 2.0 { break }
                } else if now.timeIntervalSince(begin) > 8 {
                    // 一直没痕迹：最多等 8 秒（冷启动的慢应用也够开了）
                    break
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
            scrubLock.lock()
            pendingScrubPaths.remove(path)
            scrubLock.unlock()
        }
    }

    // MARK: - 判痕 / 清除

    /// 这个文件当前在系统眼里有没有“最后打开时间”的痕迹
    static func hasTrace(_ path: String) -> Bool {
        if hasXattr(path, lastUsedXattr) || hasXattr(path, overrideXattr) { return true }
        return indexLastUsed(path) != nil
    }

    /// 同步清掉一个文件的“最后使用时间”。返回是否已清干净。
    @discardableResult
    static func clearLastUsedSync(path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return false }
        guard hasTrace(path) else { return true }

        // 1) 删掉 LaunchServices 写的“最后使用”属性
        removeXattr(path, lastUsedXattr)
        // 2) 用一份很旧的覆盖属性让索引把时间改小（索引只认变小不认删除）
        guard setXattr(path, overrideXattr, value: expiredStamp) else { return false }
        mdImport([path])
        // 等索引把“旧时间”吃进去，再删覆盖属性
        Thread.sleep(forTimeInterval: 0.12)
        // 3) 删掉覆盖属性再导入一次 —— 索引里的时间彻底变空
        removeXattr(path, overrideXattr)
        mdImport([path])
        // 索引更新是异步的：轮询确认（顺便兜底删掉可能残留的属性）
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.1)
            if hasXattr(path, lastUsedXattr) { removeXattr(path, lastUsedXattr) }
            if !hasXattr(path, overrideXattr), indexLastUsed(path) == nil { return true }
        }
        return indexLastUsed(path) == nil
    }

    /// 给一批文件清“最后使用时间”。逐个文件并行清理、各自核对结果
    /// （⚠️ 实测 `mdimport` 一次传多个路径时索引更新会滞后、串序，
    /// 反而清不干净，所以必须一个文件一次导入）。
    /// 返回（清干净的数量, 没清干净的数量）。
    @discardableResult
    static func clearLastUsed(for urls: [URL]) -> (cleared: Int, failed: Int) {
        var paths: [String] = []
        for u in urls where u.isFileURL {
            let p = u.standardizedFileURL.path
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue {
                paths.append(p)
            }
        }
        guard !paths.isEmpty else { return (0, 0) }

        var flags = [Bool](repeating: false, count: paths.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: paths.count) { i in
            let ok = clearLastUsedSync(path: paths[i])
            lock.lock()
            flags[i] = ok
            lock.unlock()
        }
        let cleared = flags.filter { $0 }.count
        return (cleared, paths.count - cleared)
    }

    // MARK: - 系统「最近使用的项目」列表

    /// 共享文件列表根目录（`~/Library/Application Support/com.apple.sharedfilelist`）
    static func defaultSharedFileListDir() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.sharedfilelist", isDirectory: true)
    }

    /// 删掉“最近使用”体系的列表文件：
    /// - `RecentDocuments / RecentApplications / RecentServers / RecentHosts`
    /// - `ApplicationRecentDocuments/*.sfl4`（每个应用自己的最近文稿）
    /// - 老系统的 `~/Library/Preferences/com.apple.recentitems.plist`
    /// 系统会按需重建空列表；收藏夹等其它列表不碰。
    @discardableResult
    static func clearSystemRecentLists(baseDir: URL = defaultSharedFileListDir()) -> Int {
        let fm = FileManager.default
        var removed = 0

        let names = [
            "com.apple.LSSharedFileList.RecentDocuments.sfl4",
            "com.apple.LSSharedFileList.RecentApplications.sfl4",
            "com.apple.LSSharedFileList.RecentServers.sfl4",
            "com.apple.LSSharedFileList.RecentHosts.sfl4",
        ]
        for n in names {
            let f = baseDir.appendingPathComponent(n)
            if fm.fileExists(atPath: f.path), (try? fm.removeItem(at: f)) != nil { removed += 1 }
        }
        let appDir = baseDir.appendingPathComponent("com.apple.LSSharedFileList.ApplicationRecentDocuments",
                                                     isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension.lowercased() == "sfl4" {
                if (try? fm.removeItem(at: f)) != nil { removed += 1 }
            }
        }
        // 老版本系统遗留的 plist（在真实家目录下才处理）
        if baseDir.standardizedFileURL == defaultSharedFileListDir().standardizedFileURL {
            let legacy = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences/com.apple.recentitems.plist")
            if fm.fileExists(atPath: legacy.path), (try? fm.removeItem(at: legacy)) != nil { removed += 1 }
        }
        return removed
    }

    /// Spotlight 里带“最后使用时间”的所有文件（不含文件夹 / .app 包）。
    static func recentFilesFromIndex() -> [URL] {
        guard let output = runProcess(mdfindPath, ["kMDItemLastUsedDate == *"]) else { return [] }
        return candidateFileURLs(fromMdfindOutput: output)
    }

    /// 把 `mdfind` 的逐行输出筛成「存在且是普通文件」的路径。
    /// （访达「最近使用」视图只显示文件；文件夹和 .app 包不在里面，也不去动它们的元数据。）
    static func candidateFileURLs(fromMdfindOutput output: String) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        for line in output.split(separator: "\n") {
            let p = String(line)
            guard !p.isEmpty else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue else { continue }
            result.append(URL(fileURLWithPath: p))
        }
        return result
    }

    /// 「清除全部最近使用记录」：
    /// 1) 清掉 Spotlight 里所有文件的“最后使用时间”（访达「最近使用」视图会变空）；
    /// 2) 清掉系统最近项目列表（苹果菜单 / 程序坞 / 打开与保存对话框）。
    static func clearAll() -> (filesCleared: Int, filesFailed: Int, listFilesRemoved: Int) {
        let urls = recentFilesFromIndex()
        let r = clearLastUsed(for: urls)
        let n = clearSystemRecentLists()
        return (r.cleared, r.failed, n)
    }

    // MARK: - 底层

    private static func hasXattr(_ path: String, _ name: String) -> Bool {
        getxattr(path, name, nil, 0, 0, 0) >= 0
    }

    @discardableResult
    private static func setXattr(_ path: String, _ name: String, value: String) -> Bool {
        value.withCString { cstr in
            setxattr(path, name, cstr, strlen(cstr), 0, 0) == 0
        }
    }

    private static func removeXattr(_ path: String, _ name: String) {
        _ = removexattr(path, name, 0)
    }

    /// Spotlight 索引里该文件的 `kMDItemLastUsedDate`（没有则为 nil）
    private static func indexLastUsed(_ path: String) -> Any? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate)
    }

    private static func mdImport(_ paths: [String]) {
        _ = runProcess(mdimportPath, paths)
    }

    private static func runProcess(_ exe: String, _ args: [String]) -> String? {
        guard FileManager.default.isExecutableFile(atPath: exe) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}

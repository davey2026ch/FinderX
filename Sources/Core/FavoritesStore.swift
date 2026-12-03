import AppKit
import Combine
import Foundation

// MARK: - 收藏项

struct FavoriteItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    /// 原始文件夹
    var target: URL
    /// 替身文件
    var alias: URL
    /// 显示名称（收藏名）
    var displayName: String
    var addedAt: Date = Date()

    var targetExists: Bool { FileManager.default.fileExists(atPath: target.path) }
    var aliasExists: Bool { FileManager.default.fileExists(atPath: alias.path) }
}

// MARK: - 收藏夹（替身机制）

/// 设计说明：
/// 用户收藏某个文件夹时，系统在专属目录 `~/.FinderX/Favorites/` 下
/// 生成一个**替身（symbolic link）**。UI 上展示、重命名的都是这个替身文件：
/// 重命名替身只会改变替身的文件名，原始文件夹与系统“访达”里的名字完全不受影响。
final class FavoritesStore: ObservableObject {
    static let shared = FavoritesStore()

    @Published private(set) var items: [FavoriteItem] = []
    @Published var lastAddedID: UUID?

    private let storageKey = "favorites.v1"

    /// 数据目录：`~/.FinderX`（见 `AppPaths`）。
    /// 自检时 `FX_SUPPORT_DIR` 会指向临时目录，测试不会碰到用户的真实收藏。
    private var supportDir: URL { AppPaths.root }

    /// 替身存放的专属目录
    var favoritesDir: URL { AppPaths.favoritesDir }

    /// 系统“访达”收藏（只读展示）
    @Published private(set) var systemSidebar: [(name: String, url: URL)] = []

    func start() {
        try? FileManager.default.createDirectory(at: favoritesDir, withIntermediateDirectories: true)
        load()
        migrateLegacyLinksIfNeeded()
        loadSystemSidebar()
    }

    /// 用磁盘上的替身补齐索引。
    ///
    /// 之前的逻辑把 favorites.json 当唯一事实来源：一旦这个文件丢了/被写成空数组，
    /// 用户辛苦建的收藏就"看不见了"，但替身其实还在磁盘上。
    /// 现在反过来 —— 替身才是事实来源，索引只是缓存；缺失就按替身重建。
    private func migrateLegacyLinksIfNeeded() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: favoritesDir.path) else { return }
        var known = Set(items.map { $0.alias.lastPathComponent })
        var added = false

        for name in names where !name.hasPrefix(".") {
            guard !known.contains(name) else { continue }
            let linkURL = favoritesDir.appendingPathComponent(name)
            // 解析替身指向的真实目录
            guard let dest = try? fm.destinationOfSymbolicLink(atPath: linkURL.path) else { continue }
            let target = URL(fileURLWithPath: dest)
            guard fm.fileExists(atPath: target.path) else { continue }

            items.append(FavoriteItem(id: UUID(),
                                      target: target,
                                      alias: linkURL,
                                      displayName: name,
                                      addedAt: Date()))
            known.insert(name)
            added = true
        }
        if added { persist() }
    }

    // MARK: - 读写索引

    private func indexURL() -> URL { AppPaths.favoritesIndex }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL()),
              let list = try? JSONDecoder().decode([FavoriteItem].self, from: data) else {
            items = []
            return
        }
        // 索引里存的是替身的**绝对路径**。数据目录搬家后（老的
        // ~/Library/Application Support/FinderX → 新的 ~/.FinderX）老路径还能用，
        // 但已经不是我们要用的那一份了 —— 按文件名搬回当前目录，
        // 否则用户哪天清掉老目录，收藏就全断了。
        let dir = favoritesDir.standardizedFileURL
        items = list.map { item in
            var it = item
            if it.alias.deletingLastPathComponent().standardizedFileURL != dir {
                let moved = dir.appendingPathComponent(it.alias.lastPathComponent)
                if FileManager.default.fileExists(atPath: moved.path) { it.alias = moved }
            }
            return it
        }
        if items != list { persist() }
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL(), options: .atomic)
        }
    }

    // MARK: - 收藏

    /// 生成唯一的替身文件名
    private func uniqueAliasName(base: String, excluding id: UUID? = nil) -> String {
        let used = Set(items.filter { $0.id != id }.map { $0.alias.lastPathComponent.lowercased() })
        if !used.contains(base.lowercased()) && !FileManager.default.fileExists(atPath: favoritesDir.appendingPathComponent(base).path) {
            return base
        }
        var n = 2
        while true {
            let candidate = "\(base) \(n)"
            if !used.contains(candidate.lowercased()),
               !FileManager.default.fileExists(atPath: favoritesDir.appendingPathComponent(candidate).path) {
                return candidate
            }
            n += 1
        }
        // unreachable
        _ = UUID()
    }

    /// 创建替身文件
    private func makeAlias(for target: URL, named name: String, excluding id: UUID? = nil) throws -> URL {
        let unique = uniqueAliasName(base: name, excluding: id)
        let aliasURL = favoritesDir.appendingPathComponent(unique)
        try FileManager.default.createSymbolicLink(atPath: aliasURL.path, withDestinationPath: target.path)
        return aliasURL
    }

    @discardableResult
    func add(url: URL, displayName: String? = nil) -> FavoriteItem? {
        let target = PathUtil.normalize(url)
        // 已收藏则跳到它
        if let existing = items.first(where: { $0.target == target }) {
            lastAddedID = existing.id
            return existing
        }
        let name = displayName ?? defaultDisplayName(for: target)
        guard let alias = try? makeAlias(for: target, named: name) else { return nil }
        let item = FavoriteItem(target: target, alias: alias, displayName: name)
        items.append(item)
        persist()
        lastAddedID = item.id
        return item
    }

    /// 默认收藏名：优先用原文件夹名
    func defaultDisplayName(for url: URL) -> String {
        let n = url.lastPathComponent
        if n.isEmpty { return "磁盘" }
        if url.pathExtension.lowercased() == "app" { return url.deletingPathExtension().lastPathComponent }
        return n
    }

    /// 重命名收藏：只改替身名
    func rename(_ id: UUID, to newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        var item = items[idx]
        if trimmed == item.displayName { return true }

        let sanitized = trimmed.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let newAliasURL = favoritesDir.appendingPathComponent(uniqueAliasName(base: sanitized, excluding: id))

        // 优先 rename 替身（若替身还在）
        if FileManager.default.fileExists(atPath: item.alias.path) || isSymlink(at: item.alias) {
            do {
                try FileManager.default.moveItem(at: item.alias, to: newAliasURL)
            } catch {
                // 替换失败时重建，保证显示名称仍生效
                try? FileManager.default.removeItem(at: item.alias)
                _ = try? makeAlias(for: item.target, named: sanitized, excluding: id)
                if let rebuilt = items.first(where: { $0.id == id }) { _ = rebuilt }
            }
        } else {
            // 替身丢了，重建
            do {
                try FileManager.default.createSymbolicLink(atPath: newAliasURL.path, withDestinationPath: item.target.path)
            } catch { return false }
        }
        item.alias = newAliasURL
        item.displayName = sanitized
        items[idx] = item
        persist()
        // 保证原名不变（这里仅做防御性断言，不修改 target）
        return true
    }

    private func isSymlink(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
    }

    func remove(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items[idx]
        // 安全护栏：只删**替身文件**，且必须位于 Favorites 目录内。
        // 绝对不能因为路径算错而删到用户的真实文件夹（这是致命错误）。
        let aliasURL = item.alias.standardizedFileURL
        let baseURL = favoritesDir.standardizedFileURL
        let insideFavorites = aliasURL.path.hasPrefix(baseURL.path + "/")
        if insideFavorites && isSymlink(at: aliasURL) {
            try? FileManager.default.removeItem(at: aliasURL)
        }
        items.remove(at: idx)
        persist()
    }

    func move(from: Int, to: Int) {
        guard items.indices.contains(from) else { return }
        let item = items.remove(at: from)
        items.insert(item, at: max(0, min(items.count, to)))
        persist()
    }

    func isFavorited(_ url: URL) -> Bool {
        let t = PathUtil.normalize(url)
        return items.contains { $0.target == t }
    }

    func favorite(for url: URL) -> FavoriteItem? {
        let t = PathUtil.normalize(url)
        return items.first { $0.target == t }
    }

    /// 重新解析替身（检查原始文件夹是否还存在）
    func resolvedTarget(of item: FavoriteItem) -> URL? {
        guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: item.alias.path) else {
            return item.targetExists ? item.target : nil
        }
        let u = URL(fileURLWithPath: dest)
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        // /var 与 /private/var 等别名路径统一到真实路径，便于与界面上的路径比较
        return u.resolvingSymlinksInPath()
    }

    // MARK: - 系统侧边栏（访达收藏）

    /// 读取访达侧边栏的收藏项。
    ///
    /// 用的是 `LSSharedFileList` 这套老 API —— 从 10.11 起就被标记为 deprecated，
    /// 但它是**唯一**能拿到访达侧边栏的公开途径（替代方案只有辅助功能脚本，
    /// 那需要用户额外授权）。系统仍然在用它，所以这里保留，编译期会有一条弃用警告。
    func loadSystemSidebar() {
        BackgroundIO.queue.async {
            var result: [(String, URL)] = []
            let listType = "com.apple.LSSharedFileList.FavoriteItems" as CFString
            if let list = LSSharedFileListCreate(nil, listType, nil)?.takeRetainedValue(),
               let snap = LSSharedFileListCopySnapshot(list, nil)?.takeRetainedValue() as? [LSSharedFileListItem] {
                for item in snap {
                    let name = LSSharedFileListItemCopyDisplayName(item).takeRetainedValue() as String
                    if let u = LSSharedFileListItemCopyResolvedURL(item, 0, nil)?.takeRetainedValue() as URL? {
                        if FileManager.default.fileExists(atPath: u.path) {
                            result.append((name, u))
                        }
                    }
                }
            }
            DispatchQueue.main.async {
                self.systemSidebar = result
            }
        }
    }
}

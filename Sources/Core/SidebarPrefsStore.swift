import AppKit
import Combine
import Foundation

// MARK: - 用户自定义侧边栏

struct SidebarEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var url: URL
    var name: String
}

/// 底部“标签”列表里的条目（名字 → 颜色索引）
struct TagEntry: Identifiable, Codable, Equatable {
    var id: Int { colorIndex }
    var name: String
    var colorIndex: Int
}

final class SidebarPrefsStore: ObservableObject {
    static let shared = SidebarPrefsStore()

    @Published private(set) var pinned: [SidebarEntry] = []
    @Published private(set) var tags: [TagEntry] = []

    private let prefs = Prefs.shared
    private let pinnedKey = "sidebarPinned.v1"
    private let tagsKey = "sidebarTags.v1"

    private static let defaultTags: [(String, Int)] = [
        ("红色", 5), ("橙色", 6), ("黄色", 4), ("绿色", 1), ("蓝色", 3), ("紫色", 2), ("灰色", 0)
    ]

    func start() {
        if let v = prefs.decode([SidebarEntry].self, forKey: pinnedKey) {
            pinned = v
        }
        if let v = prefs.decode([TagEntry].self, forKey: tagsKey) {
            tags = v
        } else {
            tags = SidebarPrefsStore.defaultTags.map { TagEntry(name: $0.0, colorIndex: $0.1) }
            persistTags()
        }
    }

    // MARK: - 置顶

    @discardableResult
    func pin(_ url: URL, name: String? = nil) -> SidebarEntry {
        let u = PathUtil.normalize(url)
        if let e = pinned.first(where: { $0.url == u }) { return e }
        let entry = SidebarEntry(url: u, name: name ?? PathUtil.displayName(for: u))
        pinned.append(entry)
        persistPinned()
        return entry
    }

    func unpin(_ id: UUID) {
        pinned.removeAll { $0.id == id }
        persistPinned()
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = pinned.firstIndex(where: { $0.id == id }) else { return }
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        pinned[i].name = t
        persistPinned()
    }

    private func persistPinned() {
        prefs.encode(pinned, forKey: pinnedKey)
    }

    // MARK: - 标签

    func renameTag(_ colorIndex: Int, to name: String) {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if let i = tags.firstIndex(where: { $0.colorIndex == colorIndex }) {
            tags[i].name = t
            persistTags()
        }
    }

    func tagName(_ colorIndex: Int) -> String {
        tags.first { $0.colorIndex == colorIndex }?.name ?? FileLoader.tagName(colorIndex)
    }

    private func persistTags() {
        prefs.encode(tags, forKey: tagsKey)
    }
}

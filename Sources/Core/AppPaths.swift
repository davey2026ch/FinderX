import Foundation

/// 应用数据放在哪 —— 统一收在用户目录下的隐藏文件夹 `~/.FinderX`。
///
/// 目录结构：
/// ```
/// ~/.FinderX/
///   config.json     所有开关 / 窗口尺寸位置 / 标签页 / 上次打开的目录
///   favorites.json  收藏索引
///   Favorites/      收藏的替身（符号链接，重命名只改这里）
///   cache/          需要落盘的缓存
///   cache/tmp/      复制 / 压缩 / 更新过程中的中间文件（任务结束就删，异常退出下次启动清）
/// ```
///
/// 为什么不放 `~/Library/Application Support`：
/// 那个位置在「卸载助手」类工具（腾讯柠檬、AppCleaner 之类）眼里属于「应用残留」，
/// 清理时会被连着删掉 —— 用户的收藏和设置就这么没了。放在家目录下的点文件夹，
/// 卸载应用不会碰它，重装后直接接着用；整个文件夹也能拷到另一台机器上。
///
/// ⚠️ 自检时用环境变量 `FX_SUPPORT_DIR` 指向临时目录，
/// 绝不能让测试碰到真实的 `~/.FinderX`（曾经误删过用户的收藏）。
enum AppPaths {
    /// 数据根目录
    static var root: URL {
        if let override = ProcessInfo.processInfo.environment["FX_SUPPORT_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".FinderX", isDirectory: true)
    }

    /// 是否跑在自检的临时目录里（此时不做任何"从老位置搬家"的动作）
    static var isUsingOverride: Bool {
        if let o = ProcessInfo.processInfo.environment["FX_SUPPORT_DIR"], !o.isEmpty { return true }
        return false
    }

    static var configFile: URL { root.appendingPathComponent("config.json") }
    static var favoritesIndex: URL { root.appendingPathComponent("favorites.json") }
    static var favoritesDir: URL { root.appendingPathComponent("Favorites", isDirectory: true) }
    static var cacheDir: URL { root.appendingPathComponent("cache", isDirectory: true) }
    /// 中间文件的暂存区。
    ///
    /// **一切"过程文件"都放这里，不散落到系统临时目录**：
    /// 复制大文件、多选压缩、下载更新包都会产生临时副本，
    /// 放到 `~/.FinderX` 下的好处是①用户能一眼看到应用到底碰了什么；
    /// ②卸载/迁移时一处清理；③不会在 `/var/folders` 里留下用户文件的副本。
    static var scratchDir: URL { cacheDir.appendingPathComponent("tmp", isDirectory: true) }

    /// 建一个本次任务专用的暂存子目录（调用方负责用完删掉）
    static func makeScratchDir(_ tag: String) -> URL? {
        let fm = FileManager.default
        let dir = scratchDir.appendingPathComponent("\(tag)-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            return nil
        }
    }

    /// 清理上次异常退出留下的暂存目录。
    ///
    /// 正常流程每个任务结束都会自己删；只有崩溃 / 被强杀才会残留。
    /// 留 24 小时是给"用户同时开着两个实例"留余地，超过一天的肯定没人用了。
    static func cleanStaleScratch(olderThan hours: Double = 24) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: scratchDir, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return }
        let cutoff = Date().addingTimeInterval(-hours * 3600)
        for u in entries {
            let modified = (try? u.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? nil
            if let m = modified, m > cutoff { continue }
            try? fm.removeItem(at: u)
        }
    }
    static var migrationMarker: URL { root.appendingPathComponent(".migrated-from-library") }

    /// 老版本的位置（`~/Library/Application Support/FinderX`）
    static var legacyRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("FinderX", isDirectory: true)
    }

    /// 建目录 + 从老位置搬一次家。启动时尽早调用（在读写任何配置之前）。
    static func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        migrateLegacyFolderIfNeeded()
    }

    /// 把老版本的收藏（索引 + 替身）搬过来。
    ///
    /// **只复制、不删除**：老目录原样留着，万一搬家出问题还能回退，
    /// 用户也不会因为一次升级就丢收藏。搬过一次就写 `.migrated-from-library` 标记，
    /// 之后不再重复搬（否则老数据会盖掉新数据）。
    private static func migrateLegacyFolderIfNeeded() {
        guard !isUsingOverride else { return }
        let fm = FileManager.default
        let marker = migrationMarker
        guard !fm.fileExists(atPath: marker.path) else { return }
        guard fm.fileExists(atPath: legacyRoot.path) else { return }

        // 已经有新数据就不覆盖
        if !fm.fileExists(atPath: favoritesIndex.path) {
            try? fm.copyItem(at: legacyRoot.appendingPathComponent("favorites.json"), to: favoritesIndex)
        }
        if !fm.fileExists(atPath: favoritesDir.path) {
            try? fm.copyItem(at: legacyRoot.appendingPathComponent("Favorites"), to: favoritesDir)
        }
        try? Data("migrated from ~/Library/Application Support/FinderX".utf8).write(to: marker)
    }
}

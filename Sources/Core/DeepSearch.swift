import Foundation

/// 全盘搜索：从磁盘根开始递归遍历，边扫边回报，可随时取消。
///
/// 只负责"找"，不关心界面状态 —— 结果通过回调交回给调用方，
/// 调用方（标签页）自己决定要不要采纳这一批（关键词变了 / 已取消就丢掉）。
final class DeepSearch {
    /// 这些目录要么是系统内部结构，要么体量巨大且没有用户文件，
    /// 全盘搜索时跳过能快一个数量级。
    static let skippedDirectoryNames: Set<String> = [
        "System", "private", "dev", "Volumes", "Network",
        ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100",
        ".TemporaryItems", ".Trashes", "Caches", "DerivedData",
    ]

    /// 每次凑够这么多就推一批给界面，用户能立刻看到结果
    private static let batchSize = 24
    /// 递归深度兜底，防符号链接环
    private static let maxDepth = 24

    private(set) var isCancelled = false

    func cancel() {
        isCancelled = true
    }

    /// 开始后台搜索。
    /// - Parameters:
    ///   - query: 关键词（忽略大小写的包含匹配）
    ///   - root: 搜索起点，默认整个磁盘
    ///   - maxResults: 结果上限
    ///   - onBatch: 中途每扫到一批命中项时回调（主线程）
    ///   - onDone: 扫完（或达到上限）时回调全部结果（主线程）
    /// - Returns: 可以直接 `cancel()` 的后台任务句柄
    @discardableResult
    func start(query: String,
               root: URL = URL(fileURLWithPath: "/"),
               maxResults: Int = 3000,
               onBatch: @escaping ([FileItem]) -> Void,
               onDone: @escaping ([FileItem]) -> Void) -> DispatchWorkItem {
        let work = DispatchWorkItem { [self] in
            var found: [FileItem] = []
            var pendingFlush: [FileItem] = []
            let fm = FileManager.default
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey,
                                             .contentModificationDateKey, .localizedTypeDescriptionKey]

            func flush(force: Bool) {
                guard force || pendingFlush.count >= Self.batchSize else { return }
                let batch = pendingFlush
                pendingFlush.removeAll()
                DispatchQueue.main.async { [self] in
                    guard !isCancelled else { return }
                    onBatch(batch)
                }
            }

            func walk(_ dir: URL, depth: Int) {
                if isCancelled || found.count >= maxResults { return }
                guard depth <= Self.maxDepth else { return }
                guard let entries = try? fm.contentsOfDirectory(
                    at: dir, includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles]) else { return }

                for u in entries {
                    if isCancelled || found.count >= maxResults { return }

                    let name = u.lastPathComponent
                    let values = try? u.resourceValues(forKeys: keys)
                    let isDir = values?.isDirectory ?? false
                    let isPackage = values?.isPackage ?? false

                    if name.localizedCaseInsensitiveContains(query) {
                        var item = FileItem(url: u, name: name, isDirectory: isDir)
                        FileLoader.apply(values, to: &item)
                        found.append(item)
                        pendingFlush.append(item)
                        flush(force: false)
                    }

                    if isDir && !isPackage && !Self.skippedDirectoryNames.contains(name) {
                        walk(u, depth: depth + 1)
                    }
                }
            }

            walk(root, depth: 0)
            flush(force: true)

            DispatchQueue.main.async { [self] in
                guard !isCancelled else { return }
                onDone(found)
            }
        }
        BackgroundIO.queue.async(execute: work)
        return work
    }
}

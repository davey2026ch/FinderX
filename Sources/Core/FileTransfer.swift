import AppKit
import Foundation

// MARK: - 拖放：数据格式 + 批量移动 / 复制
//
// 为什么走 AppKit 原生拖拽而不是 SwiftUI 的 .onDrag/.onDrop：
// SwiftUI 会把 provider 里的自定义类型丢弃（实测：发起 3 个类型，接收端只剩
// `public.file-url`）。后果是整组路径丢失 → 只搬 1 个；移动意图丢失 → 变复制。
// 这里定义的两种类型配合 `NativeDragDrop.swift` 使用：
// - `com.finderx.paths`  ：整组路径，每行一个（自包含，跨窗口跨进程都能读）
// - `com.finderx.dragintent`：意图标记，接收端据此判断"移动"而非"复制"

extension FileActions {
    static let dragPathsType = "com.finderx.dragpaths"
    /// 拖拽意图标记：带上它说明"这是本应用发起的拖拽，目标是移动"
    static let dragIntentType = "com.finderx.dragintent"

    // MARK: NSItemProvider（SwiftUI 拖拽 / 旧链路）

    /// 把整组路径写进 provider（自包含，不依赖内存表）
    ///
    /// 同时写入两样东西，互为兜底：
    /// ① `dragPathsType`：整组路径 JSON（首选，能一次拿到全部）
    /// ② `dragIntentType`：意图标记（接收端据此判断"移动"而非"复制"）
    static func attachPaths(_ urls: [URL], to provider: NSItemProvider) {
        guard let data = try? JSONEncoder().encode(urls.map { $0.path }) else { return }
        provider.registerDataRepresentation(
            forTypeIdentifier: dragPathsType,
            // ⚠️ 必须 .all：.ownProcess 会让接收端看不到这个类型
            visibility: .all
        ) { completion in
            completion(data, nil)
            return nil
        }
        provider.registerDataRepresentation(
            forTypeIdentifier: dragIntentType,
            visibility: .all
        ) { completion in
            completion(Data("move".utf8), nil)
            return nil
        }
    }

    /// 从 provider 读整组路径（异步，结果回主线程）。
    ///
    /// 实现要点：
    /// - 实际读取放在**后台线程**同步等待，最后把结果派回主线程。
    ///   这样既不会阻塞 UI，也不存在"主线程等自己"的死锁。
    /// - 判断类型用 `registeredTypeIdentifiers.contains`，
    ///   **不要用 `hasItemConformingToTypeIdentifier`** —— 对未注册 UTType 的
    ///   自定义字符串类型它可能返回 false，导致明明有数据却读不到。
    static func readPaths(_ provider: NSItemProvider, completion: @escaping ([URL]?) -> Void) {
        guard provider.registeredTypeIdentifiers.contains(dragPathsType) else {
            completion(nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let urls = readPathsOnBackground(provider)
            DispatchQueue.main.async { completion(urls) }
        }
    }

    /// 后台线程上的同步读取（绝不能在主线程调用）
    private static func readPathsOnBackground(_ provider: NSItemProvider) -> [URL]? {
        let sem = DispatchSemaphore(value: 0)
        var result: [URL]? = nil
        provider.loadDataRepresentation(forTypeIdentifier: dragPathsType) { data, _ in
            if let data = data,
               let paths = try? JSONDecoder().decode([String].self, from: data) {
                result = paths.map { URL(fileURLWithPath: $0) }
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 5)
        return result
    }

    /// 同步版：**仅限后台线程/自检**，不要在 UI 回调（主线程）里调。
    static func readPathsSync(_ provider: NSItemProvider) -> [URL]? {
        guard provider.registeredTypeIdentifiers.contains(dragPathsType) else { return nil }
        if Thread.isMainThread {
            // 主线程同步等会死锁，直接换后台读并轮询 RunLoop
            var result: [URL]? = nil
            var finished = false
            DispatchQueue.global().async {
                result = readPathsOnBackground(provider)
                finished = true
            }
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline && !finished {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            return result
        }
        return readPathsOnBackground(provider)
    }

    // MARK: 旧批次签名（保留给老接口 / 回归测试用，新代码请用 attachPaths）

    private static var dragBatches: [String: [URL]] = [:]
    private static let dragBatchLock = NSLock()

    static func beginDragBatch(_ urls: [URL]) -> String {
        dragBatchLock.lock()
        dragBatches["latest"] = urls
        dragBatchLock.unlock()
        return "latest"
    }

    static func dragBatch(for signature: String) -> [URL]? {
        dragBatchLock.lock(); defer { dragBatchLock.unlock() }
        return dragBatches[signature]
    }

    static var dragBatchTypeIdentifier: String { dragPathsType }

    // MARK: 可移动性

    /// `url` 是否在 `ancestor` 目录内部（含更深层，不含相等）
    static func isDescendant(_ url: URL, of ancestor: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(ancestor.standardizedFileURL.path + "/")
    }

    /// 能否把 src 移动到 dir 里。
    /// 拦掉三类无意义 / 会出错的情况：
    /// 1) 已经在 dir 里（同目录拖来拖去没有意义）
    /// 2) 把文件夹拖进它自己或它的子孙目录（会把自己的父目录搬走）
    /// 3) 拖到自己身上
    static func canMove(_ src: URL, into dir: URL) -> Bool {
        let s = src.standardizedFileURL
        let d = dir.standardizedFileURL
        // 已经在这个目录里了
        if d.path == s.deletingLastPathComponent().standardizedFileURL.path { return false }
        // 拖到自己身上
        if s.path == d.path { return false }
        // 文件夹不能移进自己的子孙里
        if isDescendant(d, of: s) { return false }
        return true
    }

    // MARK: 批量移动 / 复制

    /// 拖放移动的结果
    struct DropResult {
        var moved: [URL] = []
        var skipped: [URL] = []
        /// 内容发生变化的目录（源 + 目标），界面据此刷新
        var affectedDirs: Set<URL> = []
        /// 真正失败（不存在 / 复制出错）的源项
        var failed: [URL] = []
        /// 失败原因（给完成提示用）
        var failureMessages: [String] = []
        /// 实际搬运的字节数（完成提示显示大小用）
        var bytesMoved: Int64 = 0
        /// 用户主动取消（已完成的项保留，当前项半成品已清理）
        var cancelled = false
    }

    /// 把一批文件/文件夹移动到目标目录（拖放用，同步版本）。
    ///
    /// 与剪切粘贴的区别：拖放是**立即生效**的一步操作，不做「待移动」中间态。
    /// 同目录冲突时自动重命名（和粘贴保持一致，避免覆盖用户文件）。
    @discardableResult
    static func moveItems(_ urls: [URL], into dir: URL) -> DropResult {
        transfer(urls, into: dir, copying: false)
    }

    /// 拖放：把外部拖进来的路径复制进目标目录（访达式：跨应用拖入默认复制）
    @discardableResult
    static func copyItems(_ urls: [URL], into dir: URL) -> DropResult {
        transfer(urls, into: dir, copying: true)
    }

    /// 移动 / 复制的共同实现（可在后台线程运行）
    /// - Parameters:
    ///   - progress: 进度回调（在调用线程上触发）
    ///   - cancellation: 取消令牌（大文件按分块检查，目录按项检查）
    @discardableResult
    static func transfer(_ urls: [URL], into dir: URL, copying: Bool,
                         progress: ((TransferProgressUpdate) -> Void)? = nil,
                         cancellation: TransferCancellation? = nil) -> DropResult {
        var result = DropResult()
        // 网络位置是虚拟目录：任何拖入都忽略（否则会试图往 /Network 或 smb:// 地址搬文件）
        guard !NetworkView.applies(to: dir), dir.isFileURL else { return result }
        let fm = FileManager.default
        var seen = Set<URL>()
        /// 搬过来的东西从哪来（撤销用）
        var movedFrom: [(dest: URL, source: URL)] = []
        let tracker: TransferProgressTracker? = progress.map {
            TransferProgressTracker(urls: urls, cancellation: cancellation, callback: $0)
        }
        if cancellation?.isCancelled == true {
            tracker?.finish()
            result.cancelled = true
            return result
        }

        for u in urls {
            if cancellation?.isCancelled == true {
                result.cancelled = true
                break
            }
            let src = u.standardizedFileURL
            guard seen.insert(src).inserted else { continue }
            guard fm.fileExists(atPath: src.path) else {
                result.skipped.append(u)
                result.failed.append(u)
                result.failureMessages.append("「\(u.lastPathComponent)」已不存在")
                continue
            }
            if !copying, !canMove(src, into: dir) {
                result.skipped.append(u)
                continue
            }

            let dest = FileNaming.availableURL(for: src, in: dir)
            do {
                if copying {
                    try TransferEngine.copyItem(from: src, to: dest, reporter: tracker,
                                                cancellation: cancellation)
                } else {
                    try TransferEngine.moveItem(from: src, to: dest, reporter: tracker,
                                                cancellation: cancellation)
                    movedFrom.append((dest, src))
                    result.affectedDirs.insert(src.deletingLastPathComponent().standardizedFileURL)
                }
                result.moved.append(dest)
                result.affectedDirs.insert(dir.standardizedFileURL)
            } catch is TransferCancelledError {
                if fm.fileExists(atPath: dest.path), fm.fileExists(atPath: src.path) {
                    try? fm.removeItem(at: dest)
                }
                result.cancelled = true
                break
            } catch {
                if fm.fileExists(atPath: dest.path), fm.fileExists(atPath: src.path) {
                    try? fm.removeItem(at: dest)
                }
                result.skipped.append(u)
                result.failed.append(u)
                result.failureMessages.append("「\(u.lastPathComponent)」\(error.localizedDescription)")
            }
        }
        tracker?.finish()
        result.bytesMoved = tracker?.completedBytes ?? 0

        if !result.moved.isEmpty {
            let created = result.moved
            let moved = movedFrom
            let title: String
            if copying {
                title = created.count == 1 ? "拖入「\(created[0].lastPathComponent)」"
                                           : "拖入 \(created.count) 项"
            } else {
                title = created.count == 1 ? "移动「\(created[0].lastPathComponent)」"
                                           : "移动 \(created.count) 项"
            }
            UndoHistory.shared.record(title) {
                if copying {
                    UndoSupport.remove(created)
                } else {
                    for p in moved { UndoSupport.moveBack(p.dest, to: p.source) }
                }
            }
            postClipboardChangedOnMain()
        }
        return result
    }
}

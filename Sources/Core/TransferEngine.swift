import Foundation
import Darwin

// MARK: - 传输引擎：带字节进度的复制 / 移动
//
// 为什么不用 FileManager.copyItem 一路干到底：
// 1) 它没有任何进度回调 —— 大文件 / 大文件夹复制时界面只能干等；
// 2) 我们需要知道「已经搬了多少字节、现在多快」，才能画进度条和速度。
//
// 设计原则（速度优先）：
// - 同卷复制先试 `clonefile()`（APFS 写时复制，瞬间完成，不占额外磁盘）；
// - clonefile 不可用（跨卷 / 外接盘 / 非 APFS）才退回分块读写，每块上报字节；
// - 同卷移动就是 rename（瞬间），跨卷移动 = 复制（带进度）+ 删除源。
// 元数据（权限 / 时间 / 扩展属性 / ACL）在分块复制后通过 fcopyfile 保留。

/// 一次传输涉及的总量（字节数 + 条目数）
struct TransferStats: Equatable {
    var bytes: Int64 = 0
    var items: Int = 0
}

/// 上报给界面的一帧进度
struct TransferProgressUpdate: Equatable {
    var totalBytes: Int64
    var totalItems: Int
    var completedBytes: Int64
    var completedItems: Int
    var currentName: String
    var bytesPerSecond: Double
}

/// 取消令牌：界面点「取消」时置位，引擎在扫描 / 每个文件 / 每个分块处检查
final class TransferCancellation {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// 传输被用户取消（引擎已清理当前项的半成品，源文件保持原样）
struct TransferCancelledError: Error {}

/// 滑动窗口测速器（纯逻辑，便于自检）
struct SpeedMeter {
    private var samples: [(time: TimeInterval, bytes: Int64)] = []
    private let window: TimeInterval

    init(window: TimeInterval = 1.0) {
        self.window = window
    }

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
    }

    /// 记录一帧（时间用单调时钟秒数），返回当前速度（字节/秒）
    @discardableResult
    mutating func record(time: TimeInterval, bytes: Int64) -> Double {
        samples.append((time, bytes))
        let cutoff = time - window
        while samples.count > 2 && samples[0].time < cutoff {
            samples.removeFirst()
        }
        if samples.count > 8 {
            samples.removeFirst(samples.count - 8)
        }
        guard let first = samples.first, let last = samples.last, last.time > first.time else {
            return 0
        }
        // 极短间隔（clone / 缓存命中）别算出天文数字
        let dt = max(last.time - first.time, 0.05)
        let db = Double(last.bytes - first.bytes)
        return max(0, db / dt)
    }
}

/// 进度聚合器：统计总量、累加已完成字节、按节流间隔回调
final class TransferProgressTracker {
    private(set) var totalBytes: Int64 = 0
    private(set) var totalItems: Int = 0
    private(set) var completedBytes: Int64 = 0
    private(set) var completedItems: Int = 0
    private(set) var currentName: String = ""

    private let callback: (TransferProgressUpdate) -> Void
    private let throttle: TimeInterval
    private let now: () -> TimeInterval
    private var lastEmit: TimeInterval = 0
    private var speedMeter = SpeedMeter()
    private var statsByPath: [String: TransferStats] = [:]

    /// - Parameters:
    ///   - urls: 本次操作涉及的顶层项（会先扫描总量）
    ///   - throttle: 两次回调的最小间隔（默认 0.08s ≈ 12 次/秒；自检可传 0）
    ///   - cancellation: 取消令牌（扫描大目录时也能及时停下）
    ///   - now: 单调时钟（自检可注入）
    init(urls: [URL],
         throttle: TimeInterval = 0.08,
         cancellation: TransferCancellation? = nil,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         callback: @escaping (TransferProgressUpdate) -> Void) {
        self.callback = callback
        self.throttle = throttle
        self.now = now
        var total = TransferStats()
        for u in urls {
            if cancellation?.isCancelled == true { break }
            let s = TransferEngine.stats(of: u, cancellation: cancellation)
            statsByPath[u.standardizedFileURL.path] = s
            total.bytes += s.bytes
            total.items += s.items
        }
        totalBytes = total.bytes
        totalItems = total.items
        lastEmit = -10
        // 先报一帧（界面由此知道总量，进入「准备/运行」）
        emit(force: true)
    }

    /// 某个顶层源文件在扫描阶段量好的大小（clone 整棵目录后一次性入账用）
    func stats(for url: URL) -> TransferStats? {
        statsByPath[url.standardizedFileURL.path]
    }

    /// 开始处理某一项（用于界面显示当前文件名）
    func begin(name: String) {
        currentName = name
        emit(force: false)
    }

    /// 完成了一部分字节 / 条目
    func add(bytes: Int64 = 0, items: Int = 0) {
        completedBytes += bytes
        completedItems += items
        emit(force: false)
    }

    /// 结束：强制把最后一帧报出去
    func finish() {
        emit(force: true)
    }

    private func emit(force: Bool) {
        let t = now()
        if !force && t - lastEmit < throttle { return }
        lastEmit = t
        let speed = speedMeter.record(time: t, bytes: completedBytes)
        callback(TransferProgressUpdate(totalBytes: totalBytes,
                                        totalItems: totalItems,
                                        completedBytes: completedBytes,
                                        completedItems: completedItems,
                                        currentName: currentName,
                                        bytesPerSecond: speed))
    }
}

enum TransferEngine {
    /// 自检可关掉 clonefile，强制走分块复制来验证进度上报
    static var allowClone = true

    /// 分块大小（1 MiB）
    private static let chunkSize = 1024 * 1024

    // MARK: 统计

    /// 统计一个路径包含多少字节 / 条目（不跟随符号链接；取消时提前结束）
    static func stats(of url: URL, cancellation: TransferCancellation? = nil) -> TransferStats {
        if cancellation?.isCancelled == true { return TransferStats() }
        var st = stat()
        let ok = url.path.withCString { lstat($0, &st) } == 0
        guard ok else { return TransferStats(bytes: 0, items: 1) }
        let kind = st.st_mode & S_IFMT
        if kind == S_IFDIR {
            var total = TransferStats(bytes: 0, items: 1)
            if let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) {
                for name in names {
                    if cancellation?.isCancelled == true { break }
                    let child = stats(of: url.appendingPathComponent(name), cancellation: cancellation)
                    total.bytes += child.bytes
                    total.items += child.items
                }
            }
            return total
        }
        if kind == S_IFREG {
            return TransferStats(bytes: Int64(st.st_size), items: 1)
        }
        // 符号链接 / 设备 / 管道等：算一个条目，不跟随
        return TransferStats(bytes: 0, items: 1)
    }

    static func measure(_ urls: [URL], cancellation: TransferCancellation? = nil) -> TransferStats {
        var total = TransferStats()
        for u in urls {
            if cancellation?.isCancelled == true { break }
            let s = stats(of: u, cancellation: cancellation)
            total.bytes += s.bytes
            total.items += s.items
        }
        return total
    }

    private static func checkCancelled(_ cancellation: TransferCancellation?) throws {
        if cancellation?.isCancelled == true { throw TransferCancelledError() }
    }

    // MARK: 复制

    /// 复制单个顶层项（文件 / 文件夹 / 符号链接）；目标已存在会失败（调用方先用 availableURL 选好唯一名）
    static func copyItem(from src: URL, to dst: URL,
                         reporter: TransferProgressTracker? = nil,
                         cancellation: TransferCancellation? = nil) throws {
        try copyItemRecursive(from: src, to: dst, reporter: reporter,
                              cancellation: cancellation, topLevel: true)
    }

    private static func copyItemRecursive(from src: URL, to dst: URL,
                                          reporter: TransferProgressTracker?,
                                          cancellation: TransferCancellation?,
                                          topLevel: Bool) throws {
        try checkCancelled(cancellation)
        var st = stat()
        guard src.path.withCString({ lstat($0, &st) }) == 0 else {
            throw posixError()
        }
        let kind = st.st_mode & S_IFMT
        let name = src.lastPathComponent
        if topLevel { reporter?.begin(name: name) }

        // 符号链接：原样复制链接本身，不跟到目标
        if kind == S_IFLNK {
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: src.path)
            try FileManager.default.createSymbolicLink(atPath: dst.path, withDestinationPath: target)
            reporter?.add(items: 1)
            return
        }

        if kind == S_IFDIR {
            // 快路径：整棵目录 clonefile（同卷 APFS 瞬间完成）
            if allowClone && clonefile(src.path, dst.path, 0) == 0 {
                if cancellation?.isCancelled == true {
                    try? FileManager.default.removeItem(at: dst)
                    throw TransferCancelledError()
                }
                let s = reporter?.stats(for: src)
                    ?? (reporter != nil ? stats(of: src, cancellation: cancellation) : TransferStats())
                reporter?.add(bytes: s.bytes, items: s.items)
                return
            }
            // 慢路径：逐项分块复制（跨卷 / 外接盘）
            do {
                try checkCancelled(cancellation)
                try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: false)
                let children = (try? FileManager.default.contentsOfDirectory(at: src,
                                                                             includingPropertiesForKeys: nil,
                                                                             options: [])) ?? []
                for child in children {
                    try checkCancelled(cancellation)
                    let target = dst.appendingPathComponent(child.lastPathComponent)
                    try copyItemRecursive(from: child, to: target, reporter: reporter,
                                          cancellation: cancellation, topLevel: false)
                }
                copyMetadataBestEffort(src: src, dst: dst, sourceStat: st)
                reporter?.add(items: 1)
            } catch {
                try? FileManager.default.removeItem(at: dst)
                throw error
            }
            return
        }

        if kind == S_IFREG {
            // 快路径：单个文件 clonefile
            if allowClone && clonefile(src.path, dst.path, 0) == 0 {
                if cancellation?.isCancelled == true {
                    try? FileManager.default.removeItem(at: dst)
                    throw TransferCancelledError()
                }
                reporter?.add(bytes: Int64(st.st_size), items: 1)
                return
            }
            do {
                try copyFileContents(from: src, to: dst, sourceStat: st,
                                     reporter: reporter, cancellation: cancellation)
                reporter?.add(items: 1)
            } catch {
                try? FileManager.default.removeItem(at: dst)
                throw error
            }
            return
        }

        // 其它特殊文件（设备 / 管道等）：交给 FileManager 兜底
        try checkCancelled(cancellation)
        try FileManager.default.copyItem(at: src, to: dst)
        reporter?.add(bytes: 0, items: 1)
    }

    /// 分块读写复制 + 保留元数据（跨卷时走这里）；每个分块前后检查取消
    private static func copyFileContents(from src: URL, to dst: URL,
                                         sourceStat st: stat,
                                         reporter: TransferProgressTracker?,
                                         cancellation: TransferCancellation?) throws {
        let sfd = open(src.path, O_RDONLY | O_NOFOLLOW)
        guard sfd >= 0 else { throw posixError() }
        defer { close(sfd) }
        let dfd = open(dst.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard dfd >= 0 else { throw posixError() }
        defer { close(dfd) }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 4096)
        defer { buffer.deallocate() }

        while true {
            try checkCancelled(cancellation)
            let n = read(sfd, buffer, chunkSize)
            if n < 0 {
                if errno == EINTR { continue }
                throw posixError()
            }
            if n == 0 { break }
            var written = 0
            while written < n {
                try checkCancelled(cancellation)
                let w = write(dfd, buffer.advanced(by: written), n - written)
                if w < 0 {
                    if errno == EINTR { continue }
                    throw posixError()
                }
                if w == 0 { throw posixError(EIO) }
                written += w
            }
            reporter?.add(bytes: Int64(n))
        }

        // 权限 / 时间 / 扩展属性 / ACL：优先 fcopyfile（只拷元数据，不碰数据）
        if fcopyfile(sfd, dfd, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0 {
            _ = fchmod(dfd, st.st_mode & 0o7777)
            var times = [timespec(tv_sec: st.st_atimespec.tv_sec, tv_nsec: st.st_atimespec.tv_nsec),
                         timespec(tv_sec: st.st_mtimespec.tv_sec, tv_nsec: st.st_mtimespec.tv_nsec)]
            _ = futimens(dfd, &times)
        }
    }

    private static func copyMetadataBestEffort(src: URL, dst: URL, sourceStat st: stat) {
        let sfd = open(src.path, O_RDONLY)
        let dfd = open(dst.path, O_RDONLY)
        if sfd >= 0 && dfd >= 0,
           fcopyfile(sfd, dfd, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 {
            close(sfd); close(dfd)
            return
        }
        if sfd >= 0 { close(sfd) }
        if dfd >= 0 { close(dfd) }
        _ = chmod(dst.path, st.st_mode & 0o7777)
        var times = [timespec(tv_sec: st.st_atimespec.tv_sec, tv_nsec: st.st_atimespec.tv_nsec),
                     timespec(tv_sec: st.st_mtimespec.tv_sec, tv_nsec: st.st_mtimespec.tv_nsec)]
        _ = utimensat(AT_FDCWD, dst.path, &times, 0)
    }

    // MARK: 移动

    /// 移动单个顶层项：同卷 rename（瞬间）；跨卷复制（带进度）后删源
    static func moveItem(from src: URL, to dst: URL,
                         reporter: TransferProgressTracker? = nil,
                         cancellation: TransferCancellation? = nil) throws {
        try checkCancelled(cancellation)
        reporter?.begin(name: src.lastPathComponent)
        var s = stat(), d = stat()
        let okS = src.path.withCString { lstat($0, &s) } == 0
        let okD = dst.deletingLastPathComponent().path.withCString { stat($0, &d) } == 0  // i.e. stat(parent)
        guard okS, okD else {
            try FileManager.default.moveItem(at: src, to: dst)
            return
        }
        if s.st_dev == d.st_dev {
            // 同卷：rename，O(1)
            try checkCancelled(cancellation)
            let s0 = reporter?.stats(for: src)
                ?? (reporter != nil ? stats(of: src, cancellation: cancellation) : TransferStats())
            try FileManager.default.moveItem(at: src, to: dst)
            reporter?.add(bytes: s0.bytes, items: s0.items)
            return
        }
        // 跨卷：复制到目标成功后再删源；取消或失败则清掉半成品、源保持原样
        try copyItemRecursive(from: src, to: dst, reporter: reporter,
                              cancellation: cancellation, topLevel: true)
        if cancellation?.isCancelled == true {
            try? FileManager.default.removeItem(at: dst)
            throw TransferCancelledError()
        }
        do {
            try FileManager.default.removeItem(at: src)
        } catch {
            try? FileManager.default.removeItem(at: dst)
            throw error
        }
    }

    private static func posixError(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))])
    }
}

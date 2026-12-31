import AppKit
import Combine
import Foundation

// MARK: - 传输任务 / 完成提示 / 自动刷新
//
// 界面上的复制粘贴、剪切粘贴、拖动移动都走这里：
// 1) 任务放到后台队列执行（主线程不卡，能边搬边画进度条）；
// 2) 进度回调按节流频率回到主线程，更新任务卡（进度条 + 速度）；
// 3) 完成后：弹出提示（几秒后自动消失）+ 刷新目标目录和受影响的源目录。
//
// 自检里设 `runSynchronouslyForTest = true`：整条流程同步在主线程跑完，
// 不依赖主队列异步回调（自检本身占着主队列，异步回调不可靠）。

enum TransferOperation: Equatable {
    case copy
    case move

    var verb: String {
        switch self {
        case .copy: return "复制"
        case .move: return "移动"
        }
    }

    var symbolName: String {
        switch self {
        case .copy: return "doc.on.doc"
        case .move: return "arrow.right.circle"
        }
    }
}

enum TransferFormat {
    static func bytes(_ n: Int64) -> String {
        if n < 1024 { return "\(n) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var v = Double(n) / 1024.0
        var idx = 0
        while v >= 1024 && idx < units.count - 1 {
            v /= 1024
            idx += 1
        }
        if v >= 100 {
            return String(format: "%.0f %@", v, units[idx])
        }
        return String(format: "%.1f %@", v, units[idx])
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0 B/s" }
        return bytes(bytesPerSecond.rounded() > Double(Int64.max) ? Int64.max : Int64(bytesPerSecond.rounded())) + "/s"
    }

    static func percent(_ fraction: Double) -> String {
        let f = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        return "\(Int((f * 100).rounded()))%"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds.isFinite ? seconds : 0)
        if s < 1 { return String(format: "%.2f 秒", s) }
        if s < 60 { return String(format: "%.1f 秒", s) }
        let total = Int(s.rounded())
        return "\(total / 60) 分 \(total % 60) 秒"
    }
}

/// 任务卡上的进度状态（值类型，便于 SwiftUI 比较与自检）
struct TransferJobState: Equatable {
    enum Phase: Equatable {
        case preparing
        case running
    }

    var title: String
    var operation: TransferOperation
    var phase: Phase = .preparing
    var totalBytes: Int64 = 0
    var completedBytes: Int64 = 0
    var totalItems: Int = 0
    var completedItems: Int = 0
    var currentName: String = ""
    var bytesPerSecond: Double = 0
    /// 已点击取消、正在等引擎停下
    var isCancelling: Bool = false

    /// 0...1 的进度：有字节按字节算，全是空文件/空目录时按条目数算
    var fraction: Double {
        if totalBytes > 0 {
            return min(1, max(0, Double(completedBytes) / Double(totalBytes)))
        }
        if totalItems > 0 {
            return min(1, max(0, Double(completedItems) / Double(totalItems)))
        }
        return 0
    }

    var percentText: String {
        TransferFormat.percent(fraction)
    }

    /// 还在扫描总量（不知道总字节 / 总条目）时用不确定态进度条
    var isPreparing: Bool {
        currentName.isEmpty && completedBytes == 0 && completedItems == 0
    }
}

final class TransferJob: ObservableObject, Identifiable {
    let id = UUID()
    let operation: TransferOperation
    let itemCount: Int
    /// 发起操作的窗口（TabState 身份）；只有这个窗口显示进度卡与完成提示
    let ownerID: ObjectIdentifier?
    let startedAt = Date()
    /// 取消令牌：界面点「取消」时置位，传输引擎在分块 / 逐项处检查
    let cancellation = TransferCancellation()
    @Published private(set) var state: TransferJobState

    init(operation: TransferOperation, itemCount: Int, singleName: String?,
         ownerID: ObjectIdentifier? = nil) {
        self.operation = operation
        self.itemCount = itemCount
        self.ownerID = ownerID
        let title: String
        if let name = singleName {
            title = "正在\(operation.verb)「\(name)」"
        } else {
            title = "正在\(operation.verb) \(itemCount) 项"
        }
        self.state = TransferJobState(title: title, operation: operation)
    }

    func apply(_ update: TransferProgressUpdate) {
        var s = state
        s.totalBytes = update.totalBytes
        s.totalItems = update.totalItems
        s.completedBytes = update.completedBytes
        s.completedItems = update.completedItems
        s.currentName = update.currentName
        s.bytesPerSecond = update.bytesPerSecond
        if !update.currentName.isEmpty || update.completedBytes > 0 || update.completedItems > 0 {
            s.phase = .running
        }
        state = s
    }

    /// 界面点「取消」：置位取消令牌，引擎会在下一个分块 / 下一项处停下并清理半成品
    func cancel() {
        guard !state.isCancelling else { return }
        cancellation.cancel()
        var s = state
        s.isCancelling = true
        state = s
    }
}

struct TransferNotice: Identifiable, Equatable {
    enum Style: Equatable {
        case success
        case warning
        case failure
        case info
        case cancelled
    }

    let id: UUID
    let title: String
    let detail: String
    let style: Style
    /// 发起操作的窗口（nil = 所有窗口都显示）
    let ownerID: ObjectIdentifier?

    init(id: UUID = UUID(), title: String, detail: String, style: Style,
         ownerID: ObjectIdentifier? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.style = style
        self.ownerID = ownerID
    }

    var displayDuration: TimeInterval {
        switch style {
        case .success, .info, .cancelled: return 3.5
        case .warning, .failure: return 6
        }
    }
}

final class TransferCenter: ObservableObject {
    static let shared = TransferCenter()

    /// 正在进行的传输（界面按这个画进度卡）
    @Published private(set) var jobs: [TransferJob] = []
    /// 完成提示（横幅，自动消失；点击立即关闭）
    @Published private(set) var notices: [TransferNotice] = []

    /// 自检用：同步在当前线程跑完整条流程（不依赖主队列异步回调）
    var runSynchronouslyForTest = false
    /// 自检用：任务刚创建、开始搬运前回调（可在这里调用 job.cancel() 验证取消链路）
    var onJobCreatedForTest: ((TransferJob) -> Void)?

    private let queue = DispatchQueue(label: "com.finderx.transfer",
                                      qos: .userInitiated,
                                      attributes: .concurrent)
    private var dismissWork: [UUID: DispatchWorkItem] = [:]

    // MARK: - 粘贴（复制 / 剪切）

    /// 开始一次粘贴。`copy == false` 走剪切移动（Windows 式：此时才真正 move）。
    /// ⚠️ 必须在主线程调用：会读剪贴板并结束「待移动」状态。
    @discardableResult
    func startPaste(into dir: URL, copy: Bool, owner: TabState? = nil) -> TransferJob? {
        guard !NetworkView.applies(to: dir) else { return nil }
        let plan = FileActions.preparePaste(copy: copy)
        guard !plan.urls.isEmpty else { return nil }
        let op: TransferOperation = copy ? .copy : .move
        let single = plan.urls.count == 1 ? plan.urls[0].lastPathComponent : nil
        let job = TransferJob(operation: op, itemCount: plan.urls.count, singleName: single,
                              ownerID: owner.map { ObjectIdentifier($0) })
        jobs.append(job)
        onJobCreatedForTest?(job)

        let body = { [weak self] in
            let started = ProcessInfo.processInfo.systemUptime
            let result = FileActions.executePaste(plan: plan, into: dir, presentErrors: false,
                                                  progress: { update in
                self?.report(update, to: job)
            }, cancellation: job.cancellation)
            let duration = ProcessInfo.processInfo.systemUptime - started
            var dirs = result.affectedSourceDirs
            dirs.insert(dir.standardizedFileURL)
            let notice = self?.makeNotice(operation: op,
                                          createdNames: result.created.map { $0.lastPathComponent },
                                          failures: result.failureMessages,
                                          skipped: 0,
                                          bytes: result.bytesMoved,
                                          duration: duration,
                                          cancelled: result.cancelled,
                                          ownerID: owner.map { ObjectIdentifier($0) })
            self?.complete(job: job, owner: owner, dirs: dirs, notice: notice)
        }
        if runSynchronouslyForTest {
            body()
        } else {
            queue.async(execute: body)
        }
        return job
    }

    // MARK: - 拖放（移动 / 复制进目标目录）

    /// 开始一次拖放传输（本应用内部拖拽 → move；外部拖入 → copy）。
    @discardableResult
    func startDrop(urls: [URL], into dir: URL, copying: Bool,
                   owner: TabState? = nil,
                   completion: ((FileActions.DropResult) -> Void)? = nil) -> TransferJob? {
        guard !NetworkView.applies(to: dir), dir.isFileURL else { return nil }
        let cleaned = urls.filter { $0.isFileURL }
        guard !cleaned.isEmpty else { return nil }
        let op: TransferOperation = copying ? .copy : .move
        let single = cleaned.count == 1 ? cleaned[0].lastPathComponent : nil
        let job = TransferJob(operation: op, itemCount: cleaned.count, singleName: single,
                              ownerID: owner.map { ObjectIdentifier($0) })
        jobs.append(job)
        onJobCreatedForTest?(job)

        let body = { [weak self] in
            let started = ProcessInfo.processInfo.systemUptime
            let result = FileActions.transfer(cleaned, into: dir, copying: copying,
                                              progress: { update in
                self?.report(update, to: job)
            }, cancellation: job.cancellation)
            let duration = ProcessInfo.processInfo.systemUptime - started
            var dirs = result.affectedDirs
            dirs.insert(dir.standardizedFileURL)
            if !copying {
                for u in cleaned {
                    dirs.insert(u.deletingLastPathComponent().standardizedFileURL)
                }
            }
            let notice = self?.makeNotice(operation: op,
                                          createdNames: result.moved.map { $0.lastPathComponent },
                                          failures: result.failureMessages,
                                          skipped: result.skipped.count,
                                          bytes: result.bytesMoved,
                                          duration: duration,
                                          cancelled: result.cancelled,
                                          ownerID: owner.map { ObjectIdentifier($0) })
            self?.complete(job: job, owner: owner, dirs: dirs, notice: notice) {
                completion?(result)
            }
        }
        if runSynchronouslyForTest {
            body()
        } else {
            queue.async(execute: body)
        }
        return job
    }

    // MARK: - 内部

    private func report(_ update: TransferProgressUpdate, to job: TransferJob) {
        if runSynchronouslyForTest || Thread.isMainThread {
            job.apply(update)
        } else {
            DispatchQueue.main.async {
                job.apply(update)
            }
        }
    }

    private func complete(job: TransferJob, owner: TabState?, dirs: Set<URL>,
                          notice: TransferNotice?, after: (() -> Void)? = nil) {
        let work = { [weak self] in
            guard let self = self else { return }
            self.jobs.removeAll { $0.id == job.id }
            if let notice = notice { self.addNotice(notice) }
            if !dirs.isEmpty {
                if let owner = owner {
                    // refreshTabs 会同时刷新本窗口与其它窗口里显示这些目录的标签页
                    owner.refreshTabs(around: dirs)
                } else {
                    TabState.refreshEverywhere(around: dirs)
                }
            }
            after?()
        }
        if runSynchronouslyForTest || Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func makeNotice(operation: TransferOperation, createdNames: [String],
                            failures: [String], skipped: Int,
                            bytes: Int64, duration: TimeInterval,
                            cancelled: Bool = false,
                            ownerID: ObjectIdentifier?) -> TransferNotice? {
        let verb = operation.verb
        let count = createdNames.count
        if cancelled {
            var parts: [String] = []
            if count > 0 { parts.append("已完成 \(count) 项") }
            parts.append(TransferFormat.duration(duration))
            if !failures.isEmpty { parts.append("\(failures.count) 项未完成") }
            let title = count > 0 ? "已取消\(verb)，已完成 \(count) 项" : "已取消\(verb)"
            return TransferNotice(title: title,
                                  detail: parts.joined(separator: " · "),
                                  style: .cancelled, ownerID: ownerID)
        }
        let namePart: String = {
            if count == 1, let name = createdNames.first { return "「\(name)」" }
            return " \(count) 项"
        }()
        var parts: [String] = []
        if bytes > 0 { parts.append(TransferFormat.bytes(bytes)) }
        parts.append(TransferFormat.duration(duration))

        if failures.isEmpty {
            if count > 0 {
                if skipped > 0 { parts.append("跳过 \(skipped) 项") }
                return TransferNotice(title: "已\(verb)\(namePart)",
                                      detail: parts.joined(separator: " · "),
                                      style: .success, ownerID: ownerID)
            }
            if skipped > 0 {
                let detail = operation == .move ? "已经在目标位置，无需移动" : "没有可\(verb)的项目"
                return TransferNotice(title: "没有可\(verb)的项目", detail: detail,
                                      style: .info, ownerID: ownerID)
            }
            return nil
        }

        if count > 0 {
            parts.insert("\(failures.count) 项失败：\(failures.first ?? "")", at: 0)
            return TransferNotice(title: "已\(verb) \(count) 项，\(failures.count) 项未完成",
                                  detail: parts.joined(separator: " · "),
                                  style: .warning, ownerID: ownerID)
        }
        return TransferNotice(title: "\(verb)失败",
                              detail: failures.first ?? "未知错误",
                              style: .failure, ownerID: ownerID)
    }

    private func addNotice(_ notice: TransferNotice) {
        notices.append(notice)
        if notices.count > 4 {
            notices.removeFirst(notices.count - 4)
        }
        let work = DispatchWorkItem { [weak self] in
            self?.dismissNotice(notice.id)
        }
        dismissWork[notice.id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + notice.displayDuration, execute: work)
    }

    func dismissNotice(_ id: UUID) {
        dismissWork.removeValue(forKey: id)?.cancel()
        notices.removeAll { $0.id == id }
    }

    /// 自检收尾：清掉任务、提示与待触发的计时器
    func resetForTest() {
        for (_, w) in dismissWork { w.cancel() }
        dismissWork.removeAll()
        jobs.removeAll()
        notices.removeAll()
        onJobCreatedForTest = nil
    }
}

import AppKit
import Foundation

// MARK: - 剪贴板：拷贝 / 剪切 / 「待移动」状态
//
// 设计要点（都是踩过的坑）：
// 1. **剪切是 Windows 式**：⌘X 只做标记（图标半透明），⌘V 才真正 moveItem。
// 2. **"待移动"的路径必须由应用自己记在内存里**，不能每次从剪贴板反推 ——
//    剪贴板随时会被截图 / 复制文字覆盖，反推会导致"界面还是灰的，但粘贴变成复制"。
// 3. 剪贴板同时写 `fileURL` + `NSFilenamesPboardType` + 自定义标记，第三方工具才认；
//    与「剪切增强」互通：`com.mrpu.cutpaste.cut` / `com.mrpu.cutpaste.paths`。

extension FileActions {
    // MARK: 写入剪贴板

    /// 放在剪贴板的文件列表
    /// 除标准 `fileURL` 外，额外写 NSPasteboard 的 `NSFilenamesPboardType` 等价格式，
    /// 这样「剪切增强」等第三方工具、以及访达本身都能识别。
    private static func writeFileURLs(_ urls: [URL], cut: Bool) {
        let pb = NSPasteboard.general
        pb.clearContents()
        // 标准写法：NSURL 会自动提供 public.file-url
        pb.writeObjects(urls as [NSURL])
        // 额外补一份纯路径列表，兼容只认字符串路径的老工具
        pb.addTypes([NSPasteboard.PasteboardType("NSFilenamesPboardType")], owner: nil)
        pb.setPropertyList(urls.map { $0.path }, forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))
        // 剪切标记：粘贴时据此决定"移动"还是"复制"。
        // 同时写两套标记，和「剪切增强」互通：
        // - com.finderx.cut      ：FinderX 自己识别
        // - com.mrpu.cutpaste.cut：剪切增强识别（访达侧 ⌘V 据此把复制变成移动）
        // 标记写在每个 item 上（剪切增强的读取方式），同时也写到 pasteboard 顶层。
        if cut {
            pb.setString("cut", forType: NSPasteboard.PasteboardType("com.finderx.cut"))
            let stamp = ISO8601DateFormatter().string(from: Date())
            let joined = urls.map(\.path).joined(separator: "\n")
            for item in pb.pasteboardItems ?? [] {
                item.setString(stamp, forType: NSPasteboard.PasteboardType("com.mrpu.cutpaste.cut"))
                item.setString(joined, forType: NSPasteboard.PasteboardType("com.mrpu.cutpaste.paths"))
            }
        }
        // 记住"待移动"的路径（不依赖剪贴板，剪贴板会被别的操作覆盖）
        setPendingCut(cut ? urls : [])
        // 通知界面刷新（图标变淡 / 恢复）
        NotificationCenter.default.post(name: .finderxClipboardChanged, object: nil)
    }

    static func copyFileURLs(_ urls: [URL]) {
        writeFileURLs(urls, cut: false)
    }

    /// 剪切文件到剪贴板：粘贴时执行"移动"，并把原文件删掉
    static func cutFileURLs(_ urls: [URL]) {
        writeFileURLs(urls, cut: true)
    }

    // MARK: 读取剪贴板

    /// 读取剪贴板中可用的文件 URL（用于 Cmd+V 粘贴文件）
    static func pasteboardURLs() -> [URL] {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return urls
        }
        // 剪切增强 / 其它工具常用"每行一个路径"的字符串。多路径时逐行读取。
        // 优先看它自己的 paths 类型，其次普通字符串。
        let text = pb.string(forType: NSPasteboard.PasteboardType("com.mrpu.cutpaste.paths"))
            ?? pb.string(forType: .string)
        if let s = text {
            let fm = FileManager.default
            let lines = s.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            let urls = lines.compactMap { p -> URL? in
                let expanded = (p as NSString).expandingTildeInPath
                return fm.fileExists(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
            }
            if !urls.isEmpty { return urls }
        }
        return []
    }

    /// 当前是否处于"剪切"操作
    ///
    /// 优先看应用自己记的状态；剪贴板里的标记只作为辅助
    /// （应用重启后内存状态丢失，此时靠剪贴板标记还能识别）。
    static func pasteboardIsCut() -> Bool {
        // 先剔除已经被别的程序移走/删掉的待移动文件，再判断。
        // 否则访达那边完成粘贴后，FinderX 仍会把下一次粘贴误判成剪切。
        if hasLivePendingCut() { return true }
        return hasCutMarker()
    }

    /// 剪贴板上是否带"剪切"标记。
    /// 同时识别 FinderX 自己的标记与「剪切增强」（访达 ⌘X）写的标记，
    /// 这样在访达里剪切的文件，粘到 FinderX 时会执行"移动"而不是"复制"。
    private static func hasCutMarker(_ pb: NSPasteboard = .general) -> Bool {
        if pb.string(forType: NSPasteboard.PasteboardType("com.finderx.cut")) == "cut" { return true }
        let cpMarker = NSPasteboard.PasteboardType("com.mrpu.cutpaste.cut")
        if let items = pb.pasteboardItems {
            for item in items where item.types.contains(cpMarker) { return true }
        }
        return false
    }

    // MARK: 待移动状态

    private static var pendingCutStorage: Set<URL> = []
    private static var pendingCutFiles: [URL] = []
    /// 剪切时每个文件的"身份证"（文件编号）。用来识别"同一路径已经不是原来那个文件"
    private static var pendingCutIDs: [URL: String] = [:]
    private static let pendingCutLock = NSLock()

    static var pendingCutURLs: Set<URL> {
        pendingCutLock.lock(); defer { pendingCutLock.unlock() }
        return pendingCutStorage
    }

    /// 剪切时的文件 URL 备份（剪贴板被别的操作覆盖后，粘贴仍能取到）
    static var cutFileBackup: [URL] {
        pendingCutLock.lock(); defer { pendingCutLock.unlock() }
        return pendingCutFiles
    }

    /// 剪切后是否还有"确实还在磁盘上"的待移动文件
    static func hasLivePendingCut() -> Bool {
        prunePendingCut()
        return !pendingCutURLs.isEmpty
    }

    /// 该路径是否处于"待移动"状态（用于界面半透明显示）
    ///
    /// 只看应用自己记录的状态，**不看剪贴板** —— 剪贴板可能已被其他操作覆盖。
    static func isPendingCut(_ url: URL) -> Bool {
        pendingCutURLs.contains(url.standardizedFileURL)
    }

    static func setPendingCut(_ urls: [URL]) {
        pendingCutLock.lock()
        pendingCutStorage = Set(urls.map { $0.standardizedFileURL })
        pendingCutFiles = urls
        pendingCutIDs = [:]
        for u in pendingCutStorage { pendingCutIDs[u] = fileIdentity(u) }
        pendingCutLock.unlock()
    }

    static func clearPendingCut() {
        pendingCutLock.lock()
        pendingCutStorage = []
        pendingCutFiles = []
        pendingCutIDs = [:]
        pendingCutLock.unlock()
        NotificationCenter.default.post(name: .finderxClipboardChanged, object: nil)
    }

    /// 清空剪切状态（粘贴完成后调用）
    static func clearCutState() {
        clearPendingCut()
    }

    /// 清掉已经"不是原来那个文件"的待移动路径。
    ///
    /// 例：剪切后文件在访达里被移走 / 删除，或者同一路径又新建了同名文件 ——
    /// 这时该路径不该再显示成灰色。只在"判断是否处于剪切状态"与"粘贴完成"时做，
    /// 不在图标渲染路径里做（那会对每个文件发一次系统调用）。
    static func prunePendingCut() {
        pendingCutLock.lock()
        let alive = pendingCutStorage.filter { url in
            let id = fileIdentity(url)
            // 读不到编号时退化为"文件还在就算"
            if let id = id, let was = pendingCutIDs[url] { return id == was }
            return FileManager.default.fileExists(atPath: url.path)
        }
        guard alive.count != pendingCutStorage.count else { pendingCutLock.unlock(); return }
        pendingCutStorage = alive
        pendingCutFiles = pendingCutFiles.filter { alive.contains($0.standardizedFileURL) }
        pendingCutIDs = pendingCutIDs.filter { alive.contains($0.key) }
        let becameEmpty = alive.isEmpty
        pendingCutLock.unlock()
        // 一个都不剩了：剪贴板里那批文件已经作废，连同剪切标记一起清掉
        if becameEmpty, hasCutMarker() { NSPasteboard.general.clearContents() }
        NotificationCenter.default.post(name: .finderxClipboardChanged, object: nil)
    }

    /// 后台巡检：文件可能被访达等外部程序移走/删掉，
    /// 这时本应用内存里的"待移动"状态不会自动消失，图标会一直灰着。
    /// 每秒检查一次，发现源文件不在了就清状态并让界面重绘。
    private static var pendingCutTimer: Timer?

    static func startPendingCutWatcher() {
        guard pendingCutTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { _ in
            guard !pendingCutURLs.isEmpty else { return }
            prunePendingCut()
        }
        RunLoop.main.add(timer, forMode: .common)
        pendingCutTimer = timer
    }

    /// 文件编号（新建的同名文件会有不同的编号；读不到时返回 nil）。
    /// APFS 删掉文件后马上新建同名文件，编号可能被复用，所以再加创建时间一起比对。
    ///
    /// 直接 stat：`URL.resourceValues` 有进程内缓存，删掉重建同名文件后会读回旧值。
    private static func fileIdentity(_ url: URL) -> String? {
        var st = stat()
        guard url.withUnsafeFileSystemRepresentation({ p in p.map { lstat($0, &st) } }) == 0 else { return nil }
        let birth = st.st_birthtimespec
        return "\(st.st_ino)|\(birth.tv_sec).\(birth.tv_nsec)"
    }

    /// 剪切粘贴完成后收尾：清"待移动"状态，并把剪贴板里已经失效的那批文件清掉
    /// （源文件已经移走，再按一次 ⌘V 不该把它们又当成剪切内容去移动）
    private static func finishCutPaste() {
        clearPendingCut()
        if hasCutMarker() { NSPasteboard.general.clearContents() }
        // 清剪贴板本身不会触发通知，这里补一次让界面重绘
        NotificationCenter.default.post(name: .finderxClipboardChanged, object: nil)
    }

    // MARK: 粘贴

    /// 粘贴结果
    struct PasteResult {
        /// 实际写入的目标路径
        var created: [URL] = []
        /// 涉及的源目录（移动后这些目录的内容变了，需要刷新界面）
        var affectedSourceDirs: Set<URL> = []
        /// 失败（或不存在）的源项
        var failed: [URL] = []
        /// 失败原因（给完成提示用）
        var failureMessages: [String] = []
        /// 实际搬运的字节数（完成提示显示大小用）
        var bytesMoved: Int64 = 0
        /// 用户主动取消（已完成的项保留，当前项半成品已清理）
        var cancelled = false
    }

    /// 一次粘贴任务的准备结果：在主线程把剪贴板 / 剪切备份读好，再交给后台执行
    struct PastePlan {
        var urls: [URL]
        var copy: Bool
    }

    /// 准备工作（必须在主线程）：读取要粘贴的路径，剪切时立即结束「待移动」状态。
    ///
    /// 剪切时优先用应用自己记的文件列表：剪贴板可能已经被截图等操作覆盖，
    /// 这时仍应移动原来那批文件。剪切粘贴无论成败都必须结束"待移动"状态：
    /// 文件已经不在了（被别的程序移走）时也要清，否则灰色状态会一直挂着。
    static func preparePaste(copy: Bool) -> PastePlan {
        var urls = pasteboardURLs()
        if !copy, !cutFileBackup.isEmpty {
            urls = cutFileBackup.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
        if !copy { finishCutPaste() }
        return PastePlan(urls: urls, copy: copy)
    }

    /// 把文件复制/移动到目标目录（同步版本，自检与旧入口使用）
    /// - Parameters:
    ///   - dir: 目标目录
    ///   - copy: true 复制；false 移动（剪切粘贴）
    @discardableResult
    static func paste(into dir: URL, copy: Bool) -> PasteResult {
        let plan = preparePaste(copy: copy)
        return executePaste(plan: plan, into: dir, presentErrors: true, progress: nil)
    }

    /// 执行已准备好的粘贴（可在后台线程运行）。
    /// - Parameters:
    ///   - progress: 进度回调（在调用线程上触发）
    ///   - cancellation: 取消令牌（大文件按分块检查，目录按项检查）
    @discardableResult
    static func executePaste(plan: PastePlan, into dir: URL,
                             presentErrors: Bool = true,
                             progress: ((TransferProgressUpdate) -> Void)? = nil,
                             cancellation: TransferCancellation? = nil) -> PasteResult {
        // 网络位置是虚拟目录：不能把文件粘贴进去
        guard !NetworkView.applies(to: dir), dir.isFileURL else { return PasteResult() }
        let urls = plan.urls
        let copy = plan.copy
        var result = PasteResult()
        guard !urls.isEmpty else { return result }
        let fm = FileManager.default
        /// 记录"搬过来的东西从哪来"，撤销时按原路搬回去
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
            let sameDir = PathUtil.sameDirectory(u.deletingLastPathComponent(), dir)
            // 同目录粘贴：一律当作"生成副本"，自动加序号（与访达一致）
            let isMove = !copy && !sameDir

            // 不能把文件移到自己里面（剪切文件夹后，进入该文件夹再粘贴）
            if isMove, isDescendant(dir, of: u) { continue }

            let dest = FileNaming.availableURL(for: u, in: dir)
            do {
                if isMove {
                    try TransferEngine.moveItem(from: u, to: dest, reporter: tracker,
                                                cancellation: cancellation)
                    movedFrom.append((dest, u))
                    // 移动成功：源目录内容变了，必须刷新
                    result.affectedSourceDirs.insert(u.deletingLastPathComponent().standardizedFileURL)
                } else {
                    try TransferEngine.copyItem(from: u, to: dest, reporter: tracker,
                                                cancellation: cancellation)
                }
                result.created.append(dest)
            } catch is TransferCancelledError {
                // 取消：引擎已清理当前项的半成品；保留此前已完成的项
                if fm.fileExists(atPath: dest.path), fm.fileExists(atPath: u.path) {
                    try? fm.removeItem(at: dest)
                }
                result.cancelled = true
                break
            } catch {
                // 清掉可能留下的半成品（availableURL 已保证目标原本不存在）
                if fm.fileExists(atPath: dest.path), fm.fileExists(atPath: u.path) {
                    try? fm.removeItem(at: dest)
                }
                result.failed.append(u)
                result.failureMessages.append("「\(u.lastPathComponent)」\(error.localizedDescription)")
                if presentErrors {
                    let show = { presentError(error, title: isMove ? "移动失败" : "粘贴失败") }
                    if Thread.isMainThread { show() } else { DispatchQueue.main.async(execute: show) }
                }
            }
        }
        tracker?.finish()
        result.bytesMoved = tracker?.completedBytes ?? 0

        // 记一步撤销：复制 = 删掉粘贴出来的；移动 = 把文件搬回原目录
        if !result.created.isEmpty {
            let created = result.created
            let moved = movedFrom
            let title = created.count == 1
                ? (copy ? "粘贴「\(created[0].lastPathComponent)」"
                        : "移动「\(created[0].lastPathComponent)」")
                : (copy ? "粘贴 \(created.count) 项" : "移动 \(created.count) 项")
            UndoHistory.shared.record(title) {
                if copy {
                    UndoSupport.remove(created)
                } else {
                    for p in moved { UndoSupport.moveBack(p.dest, to: p.source) }
                }
            }
        }
        postClipboardChangedOnMain()
        return result
    }

    /// 剪贴板状态变化通知：后台执行时也要回到主线程投递（界面观察者更新 UI）
    static func postClipboardChangedOnMain() {
        let post = { NotificationCenter.default.post(name: .finderxClipboardChanged, object: nil) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }
}

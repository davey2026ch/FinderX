import AppKit
import Foundation

// MARK: - 加密压缩 / 带密码解压
//
// 7z（AES-256、加密文件名）与 zip（ZipCrypto，macOS 自带解压也能打开）都交给内置的
// `7zz`（7-Zip 官方命令行，放在 App 包 Contents/Resources/7zz）。
//
// 为什么内置 7zz 而不是自己写格式：
// - 7z 的 AES-256 加密 + 压缩头加密（-mhe=on）格式复杂，自己实现风险极高；
// - macOS 没有自带 7z 写入工具，`/usr/bin/zip` 又不支持 AES，且系统 `unzip` 解不了 AES 加密的 zip；
// - 7zz 是单个动态库依赖只有 libSystem/libc++ 的自包含可执行文件，随包分发最稳。

enum ArchiveFormat: String, CaseIterable {
    case sevenZ = "7z"
    case zip = "zip"

    var ext: String { rawValue }
    var displayName: String { self == .sevenZ ? "7z（默认）" : "zip" }

    init?(ext: String) {
        switch ext.lowercased() {
        case "7z": self = .sevenZ
        case "zip": self = .zip
        default: return nil
        }
    }
}

enum ArchiveError: LocalizedError {
    case toolMissing
    case emptyPassword
    case noInputs
    case wrongPassword
    case destinationExists(URL)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .toolMissing:
            return "找不到内置的 7-Zip 组件（7zz），无法处理加密压缩包。"
        case .emptyPassword:
            return "密码不能为空。"
        case .noInputs:
            return "没有选择要压缩的文件。"
        case .wrongPassword:
            return "密码不正确。"
        case .destinationExists(let url):
            return "目标位置已存在：\(url.lastPathComponent)"
        case .failed(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "7-Zip 执行失败。" : "7-Zip 执行失败：\n\(trimmed)"
        }
    }
}

// MARK: - 调用内置 7zz

enum ArchiveTool {
    struct RunResult {
        let status: Int32
        let output: String
        /// 进程是否真的启动成功（找不到可执行文件时为 false）
        let launched: Bool
    }

    /// 内置 7zz 的路径（发布包在 Contents/Resources；开发时退回本机可能存在的安装）
    static var executableURL: URL? {
        if let u = Bundle.main.url(forResource: "7zz", withExtension: nil),
           FileManager.default.isExecutableFile(atPath: u.path) {
            return u
        }
        // 自检 / 命令行开发时：可执行文件可能不在 .app 包里
        let exeDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let candidates = [
            exeDir.appendingPathComponent("7zz"),
            exeDir.deletingLastPathComponent().appendingPathComponent("Resources/7zz"),
            URL(fileURLWithPath: "/opt/homebrew/bin/7zz"),
            URL(fileURLWithPath: "/usr/local/bin/7zz"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// 同步执行 7zz，合并 stdout/stderr 一起返回（防止管道写满卡死）
    static func run(_ args: [String], cwd: URL? = nil) -> RunResult {
        guard let exe = executableURL else {
            return RunResult(status: -1, output: "missing 7zz", launched: false)
        }
        let proc = Process()
        proc.executableURL = exe
        proc.arguments = args
        if let cwd = cwd { proc.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"      // 固定英文输出，便于判断错误类型
        proc.environment = env
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        proc.standardInput = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return RunResult(status: -1, output: error.localizedDescription, launched: false)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
        return RunResult(status: proc.terminationStatus, output: text, launched: true)
    }

    // MARK: 文件头判断

    static func looksLikeSevenZip(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let head = (try? fh.read(upToCount: 6)) ?? Data()
        return head == Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])
    }

    static func looksLikeZip(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        let head = (try? fh.read(upToCount: 4)) ?? Data()
        return head.count == 4 && head[head.startIndex] == 0x50 && head[head.startIndex + 1] == 0x4B
            && (head[head.startIndex + 2] == 0x03 || head[head.startIndex + 2] == 0x05
                || head[head.startIndex + 2] == 0x07)
    }
}

// MARK: - 加密压缩 / 解压核心

enum EncryptedArchive {
    /// 选中项所在的目录（压缩包输出到哪里）
    static func outputDirectory(for urls: [URL]) -> URL {
        urls.first?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// 压缩包名字：单个文件/文件夹用它的名字（去掉扩展名），多选用「归档」
    static func archiveURL(for urls: [URL], format: ArchiveFormat) -> URL {
        let dir = outputDirectory(for: urls)
        let base: String
        if urls.count == 1 {
            base = FileNaming.split(urls[0].lastPathComponent).base
        } else {
            base = "归档"
        }
        return FileNaming.uniqueURL(in: dir, base: base, ext: format.ext)
    }

    /// 带密码压缩。成功返回生成的压缩包路径。
    static func compress(urls: [URL], password: String, format: ArchiveFormat) throws -> URL {
        guard !urls.isEmpty else { throw ArchiveError.noInputs }
        guard !password.isEmpty else { throw ArchiveError.emptyPassword }
        guard let tool = ArchiveTool.executableURL else { throw ArchiveError.toolMissing }
        _ = tool

        let fm = FileManager.default
        for u in urls where !fm.fileExists(atPath: u.path) {
            throw ArchiveError.failed("找不到文件：\(u.lastPathComponent)")
        }

        let dir = outputDirectory(for: urls)
        let target = archiveURL(for: urls, format: format)

        // 多个来源不在同一目录（例如全盘搜索结果）时，先复制到暂存目录再整体打包，
        // 与原有「压缩」的归档结构保持一致。暂存只放 ~/.FinderX/cache/tmp，用完删除。
        var staging: URL?
        defer { if let s = staging { try? fm.removeItem(at: s) } }

        let cwd: URL
        let names: [String]
        if urls.allSatisfy({ PathUtil.sameDirectory($0.deletingLastPathComponent(), dir) }) {
            cwd = dir
            names = urls.map { $0.lastPathComponent }
        } else {
            let temp = AppPaths.makeScratchDir("encrypt") ?? fm.temporaryDirectory
                .appendingPathComponent("finderx-encrypt-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            for u in urls {
                let dst = temp.appendingPathComponent(u.lastPathComponent)
                if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
                try fm.copyItem(at: u, to: dst)
            }
            staging = temp
            cwd = temp
            names = urls.map { $0.lastPathComponent }
        }

        var args = ["a", "-y"]
        if format == .sevenZ {
            // -mhe=on：连文件名一起加密（没有密码连列表都看不到）
            args += ["-t7z", "-mhe=on", "-mx=5"]
        } else {
            // zip 用默认 ZipCrypto：macOS 自带解压也能打开（AES zip 系统解压不支持）
            args += ["-tzip", "-mx=5"]
        }
        args += ["-p\(password)", "-bso0", "-bsp0", "--", target.path] + names

        let res = ArchiveTool.run(args, cwd: cwd)
        let ok = res.launched && res.status == 0
            && fm.fileExists(atPath: target.path)
            && ((try? fm.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? 0) > 0
        if !ok {
            try? fm.removeItem(at: target)
            if !res.launched { throw ArchiveError.toolMissing }
            throw ArchiveError.failed(res.output)
        }
        return target
    }

    /// 判断压缩包是否加密（7z 加密头或条目加密 / zip 有加密条目）
    static func isEncrypted(_ url: URL) -> Bool {
        guard ArchiveTool.executableURL != nil else { return false }
        // 给一个必然错误的密码，避免 7zz 在标准输入上等密码；加密头会直接报错
        let res = ArchiveTool.run(["l", "-slt", "-p__finderx_probe__", "--", url.path])
        guard res.launched else { return false }
        let out = res.output
        if out.contains("Encrypted = +") { return true }
        let lower = out.lowercased()
        if lower.contains("wrong password") || lower.contains("cannot open encrypted archive")
            || lower.contains("can not open encrypted archive") { return true }
        return false
    }

    /// 解压目标文件夹：压缩包旁边的同名文件夹（重名自动加序号）
    static func defaultDestination(for archive: URL) -> URL {
        let dir = archive.deletingLastPathComponent()
        let base = FileNaming.split(archive.lastPathComponent).base
        return FileNaming.uniqueURL(in: dir, base: base.isEmpty ? "解压" : base, ext: "")
    }

    /// 解压到指定文件夹（必须尚不存在；失败会把半成品文件夹删掉）
    @discardableResult
    static func extract(_ archive: URL, password: String?, to destination: URL) throws -> URL {
        guard let tool = ArchiveTool.executableURL else { throw ArchiveError.toolMissing }
        _ = tool
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            throw ArchiveError.destinationExists(destination)
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        var args = ["x", "-y", "-bso0", "-bsp0", "-o\(destination.path)"]
        if let password = password, !password.isEmpty {
            args.append("-p\(password)")
        }
        args += ["--", archive.path]
        let res = ArchiveTool.run(args)
        if res.launched && res.status == 0 {
            return destination
        }
        try? fm.removeItem(at: destination)
        if !res.launched { throw ArchiveError.toolMissing }
        let lower = res.output.lowercased()
        if lower.contains("wrong password") || lower.contains("encrypted archive")
            || lower.contains("data error in encrypted") {
            throw ArchiveError.wrongPassword
        }
        throw ArchiveError.failed(res.output)
    }
}

// MARK: - 密码 / 格式对话框

enum ArchivePrompt {
    /// 新建加密压缩包：输入两次密码 + 选格式（7z 默认，备选 zip）
    static func askNewPassword(itemCount: Int) -> (password: String, format: ArchiveFormat)? {
        var hint: String?
        while true {
            let alert = NSAlert()
            alert.messageText = "加密压缩"
            alert.informativeText = hint ?? "为选中的 \(itemCount) 个项目设置解压密码。"
            alert.addButton(withTitle: "开始压缩")
            alert.addButton(withTitle: "取消")

            let box = NSView(frame: NSRect(x: 0, y: 0, width: 330, height: 92))

            func label(_ text: String, y: CGFloat) -> NSTextField {
                let l = NSTextField(labelWithString: text)
                l.font = .systemFont(ofSize: 12)
                l.frame = NSRect(x: 0, y: y, width: 74, height: 18)
                l.alignment = .right
                return l
            }
            let fmtLabel = label("压缩格式", y: 64)
            let popup = NSPopUpButton(frame: NSRect(x: 82, y: 59, width: 190, height: 26), pullsDown: false)
            popup.addItems(withTitles: ArchiveFormat.allCases.map { $0.displayName })
            popup.selectItem(at: 0)

            let pwLabel = label("密码", y: 34)
            let pw = NSSecureTextField(frame: NSRect(x: 82, y: 32, width: 240, height: 24))
            pw.placeholderString = "输入压缩密码"
            let confirmLabel = label("确认密码", y: 6)
            let confirm = NSSecureTextField(frame: NSRect(x: 82, y: 4, width: 240, height: 24))
            confirm.placeholderString = "再次输入密码"

            box.addSubview(fmtLabel); box.addSubview(popup)
            box.addSubview(pwLabel); box.addSubview(pw)
            box.addSubview(confirmLabel); box.addSubview(confirm)
            alert.accessoryView = box
            alert.window.initialFirstResponder = pw

            let resp = alert.runModal()
            guard resp == .alertFirstButtonReturn else { return nil }
            let password = pw.stringValue
            if password.isEmpty {
                hint = "密码不能为空，请重新输入。"
                continue
            }
            if password != confirm.stringValue {
                hint = "两次输入的密码不一致，请重新输入。"
                continue
            }
            let format: ArchiveFormat = popup.indexOfSelectedItem == 1 ? .zip : .sevenZ
            return (password, format)
        }
    }

    /// 解压加密压缩包：输入一次密码
    static func askPassword(for archive: URL, retry: Bool) -> String? {
        var hint: String? = retry ? "密码不正确，请重试。" : nil
        while true {
            let alert = NSAlert()
            alert.messageText = "输入解压密码"
            alert.informativeText = hint ?? "「\(archive.lastPathComponent)」已加密，请输入密码后解压。"
            alert.addButton(withTitle: "解压")
            alert.addButton(withTitle: "取消")
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.placeholderString = "密码"
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            let resp = alert.runModal()
            guard resp == .alertFirstButtonReturn else { return nil }
            let pw = field.stringValue
            if pw.isEmpty {
                hint = "请输入密码。"
                continue
            }
            return pw
        }
    }
}

// MARK: - 菜单动作 / 双击打开压缩包

enum EncryptedArchiveAction {
    /// 右键「加密压缩…」：弹框 → 压缩 → 记撤销。返回生成的压缩包
    static func promptAndCompress(urls: [URL]) -> URL? {
        guard !urls.isEmpty else { return nil }
        guard let cfg = ArchivePrompt.askNewPassword(itemCount: urls.count) else { return nil }
        do {
            let target = try EncryptedArchive.compress(urls: urls, password: cfg.password, format: cfg.format)
            UndoHistory.shared.record("加密压缩「\(target.lastPathComponent)」") {
                UndoSupport.remove([target])
            }
            return target
        } catch {
            FileActions.presentError(error, title: "加密压缩失败")
            return nil
        }
    }
}

/// 双击 / 回车打开压缩包时的分派：
/// - `.7z`：始终用内置 7zz 解压（加密的先问密码；没装 7-Zip 的机器双击也能解）
/// - `.zip`：只有**加密的** zip 才接管（先问密码再解压）；普通 zip 仍交给系统解压
enum ArchiveOpenHandler {
    static func handles(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "7z" {
            return ArchiveTool.looksLikeSevenZip(url)
        }
        if ext == "zip" {
            return ArchiveTool.looksLikeZip(url) && EncryptedArchive.isEncrypted(url)
        }
        return false
    }

    /// 返回 true 表示已接管（用户看到过密码框或结果提示），false 表示交回默认应用打开
    static func open(_ url: URL, tab: FolderTab) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard ext == "7z" || ext == "zip" else { return false }
        let isSevenZ = ArchiveTool.looksLikeSevenZip(url)
        let isZip = ArchiveTool.looksLikeZip(url)
        guard isSevenZ || isZip else { return false }
        let encrypted = EncryptedArchive.isEncrypted(url)
        if ext == "zip" && !encrypted {
            // 普通 zip 保持系统默认行为
            return false
        }

        var retry = false
        while true {
            var password: String? = nil
            if encrypted {
                guard let pw = ArchivePrompt.askPassword(for: url, retry: retry) else {
                    return true    // 用户取消
                }
                password = pw
            }
            let dest = EncryptedArchive.defaultDestination(for: url)
            do {
                try EncryptedArchive.extract(url, password: password, to: dest)
                tab.reload(force: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    tab.selectedURLs = [dest]
                }
                return true
            } catch ArchiveError.wrongPassword {
                retry = true
                continue
            } catch {
                FileActions.presentError(error, title: "解压失败")
                return true
            }
        }
    }
}

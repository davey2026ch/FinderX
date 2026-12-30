import AppKit
import Foundation

/// 文件操作（基础动作）。
///
/// 按职责拆成了三个文件，对外仍然是同一个 `FileActions` 命名空间：
/// - `FileActions.swift`     打开 / 重命名 / 废纸篓 / 副本 / 压缩 / 标签 / 终端 / 错误提示
/// - `FileClipboard.swift`   剪贴板读写与「待移动（剪切未粘贴）」状态
/// - `FileTransfer.swift`    拖放数据格式、可移动性判断、批量移动 / 复制
enum FileActions {
    // MARK: - 打开

    static func open(_ url: URL, reveal: Bool = false) {
        if reveal {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            NSWorkspace.shared.open(url)
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(url, configuration: cfg, completionHandler: nil)
    }

    /// 弹出「打开方式」菜单（列出能打开该文件的应用）
    static func openWith(_ url: URL) {
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
        let menu = NSMenu(title: "打开方式")
        var added = 0
        for app in apps.prefix(30) {
            let name = FileManager.default.displayName(atPath: app.path)
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = app
            item.target = OpenWithHelper.shared
            item.action = #selector(OpenWithHelper.openApp(_:))
            item.image = NSWorkspace.shared.icon(forFile: app.path)
            item.image?.size = NSSize(width: 16, height: 16)
            menu.addItem(item)
            added += 1
        }
        if added == 0 {
            menu.addItem(withTitle: "没有可用的应用", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        let finderPath = "/System/Library/CoreServices/Finder.app"
        let finder = NSMenuItem(title: "访达", action: #selector(OpenWithHelper.openApp(_:)), keyEquivalent: "")
        finder.target = OpenWithHelper.shared
        finder.representedObject = URL(fileURLWithPath: finderPath)
        finder.image = NSWorkspace.shared.icon(forFile: finderPath)
        menu.addItem(finder)

        OpenWithHelper.shared.currentFile = url
        if let event = NSApp.currentEvent, let view = NSApp.keyWindow?.contentView,
           event.type == .rightMouseDown || event.type == .leftMouseDown {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    static func revealInFinder(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: - 新建 / 重命名 / 删除

    /// 新建文件夹（自动避开重名）
    @discardableResult
    static func newFolder(in dir: URL, name: String = "新建文件夹") -> URL? {
        // 网络位置是虚拟的（/Network 不一定是真实目录），不能往里建东西
        guard !NetworkView.applies(to: dir) else { return nil }
        let url = FileNaming.uniqueURL(in: dir, base: name)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            UndoHistory.shared.record("新建「\(url.lastPathComponent)」") {
                UndoSupport.remove([url])
            }
            return url
        } catch {
            presentError(error, title: "无法创建文件夹")
            return nil
        }
    }

    /// 新建空白文本文件（.txt），自动避开重名；创建后选中它。
    /// 默认名沿用 Windows 习惯「新建文本文档.txt」，同名依次为「新建文本文档 2.txt」…
    @discardableResult
    static func newTextFile(in dir: URL, name: String = "新建文本文档.txt") -> URL? {
        guard !NetworkView.applies(to: dir) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let (base0, ext0) = FileNaming.split(trimmed.isEmpty ? "新建文本文档.txt" : trimmed)
        let base = base0.isEmpty ? "新建文本文档" : base0
        let ext = ext0.isEmpty ? "txt" : ext0
        let url = FileNaming.uniqueURL(in: dir, base: base, ext: ext)
        do {
            try Data().write(to: url, options: [.withoutOverwriting])
            UndoHistory.shared.record("新建「\(url.lastPathComponent)」") {
                UndoSupport.remove([url])
            }
            return url
        } catch {
            presentError(error, title: "无法新建文本文件")
            return nil
        }
    }

    /// 重命名文件
    /// - Parameter presentErrors: 是否弹窗提示。自检 / 批量操作里传 false，
    ///   否则会在无人值守时弹模态框把流程卡住（曾因此反复弹"已存在同名项目"）。
    static func rename(_ url: URL, to newName: String, presentErrors: Bool = true) -> URL? {
        guard url.isFileURL else { return nil }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != url.lastPathComponent else { return nil }
        let safe = trimmed.replacingOccurrences(of: "/", with: ":")
        let newURL = url.deletingLastPathComponent().appendingPathComponent(safe)
        guard !FileManager.default.fileExists(atPath: newURL.path) else {
            if presentErrors {
                let alert = NSAlert()
                alert.messageText = "已存在同名项目"
                alert.informativeText = "“\(safe)” 已经存在，请换一个名称。"
                alert.runModal()
            }
            return nil
        }
        do {
            try FileManager.default.moveItem(at: url, to: newURL)
            UndoHistory.shared.record("重命名「\(url.lastPathComponent)」") {
                UndoSupport.moveBack(newURL, to: url)
            }
            return newURL
        } catch {
            if presentErrors { presentError(error, title: "重命名失败") }
            return nil
        }
    }

    /// 移到废纸篓（可撤销：从废纸篓搬回原处）
    static func trash(_ urls: [URL]) {
        let urls = urls.filter { $0.isFileURL }
        guard !urls.isEmpty else { return }
        var failures: [Error] = []
        var trashed: [(back: URL, original: URL)] = []
        for u in urls {
            var resulting: NSURL?
            do {
                try FileManager.default.trashItem(at: u, resultingItemURL: &resulting)
                if let back = resulting as URL? {
                    trashed.append((back, u))
                }
            } catch {
                failures.append(error)
            }
        }
        if !trashed.isEmpty {
            let pairs = trashed
            let title = pairs.count == 1
                ? "移到废纸篓「\(pairs[0].original.lastPathComponent)」"
                : "移到废纸篓 \(pairs.count) 项"
            UndoHistory.shared.record(title) {
                for p in pairs { UndoSupport.restore(fromTrash: p.back, to: p.original) }
            }
        }
        if let first = failures.first {
            presentError(first, title: "无法移到废纸篓")
        }
    }

    /// 永久删除（⌘⌫ + ⌥）。会先弹确认框。
    static func deleteImmediately(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "确定要永久删除吗？"
        alert.informativeText = "「\(urls[0].lastPathComponent)」\(urls.count > 1 ? "等 \(urls.count) 项" : "")将无法从废纸篓恢复。"
        alert.addButton(withTitle: "永久删除")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for u in urls { try? FileManager.default.removeItem(at: u) }
    }

    // MARK: - 副本 / 压缩

    static func duplicate(_ urls: [URL]) {
        var created: [URL] = []
        for u in urls {
            let dest = FileNaming.duplicateURL(for: u)
            do {
                try FileManager.default.copyItem(at: u, to: dest)
                created.append(dest)
            } catch {
                presentError(error, title: "无法复制")
            }
        }
        if !created.isEmpty {
            let made = created
            let title = made.count == 1
                ? "生成副本「\(made[0].lastPathComponent)」"
                : "生成 \(made.count) 个副本"
            UndoHistory.shared.record(title) { UndoSupport.remove(made) }
        }
    }

    /// 用 ditto 打包成与访达一致的 .zip
    ///
    /// 打包结构对齐访达：
    /// - 选一个**文件夹** → `文件夹.zip` 里装着 `文件夹/…`（保留它自己这一层）
    /// - 选一个**文件** → `one.zip` 里就是 `one.txt`（不带父目录）
    /// - 选**多个**项目 → `归档.zip`，各项目平铺在最外层
    ///
    /// 注意：`ditto` 一次只能打包一个源（多给几个源会报 "Can't archive multiple sources"），
    /// 所以多选时先把它们复制进一个临时目录，再把这一层整体打包
    /// （大文件多选时会有一次额外的临时拷贝开销，换的是与访达一致的压缩包结构）。
    static func compress(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let fm = FileManager.default
        let dir = urls[0].deletingLastPathComponent()
        let (base, _) = urls.count == 1
            ? FileNaming.split(urls[0].lastPathComponent)
            : ("归档", "")
        let target = FileNaming.uniqueURL(in: dir, base: base, ext: "zip")

        // 多选用的临时暂存目录，打包完就删
        var staging: URL?
        defer { if let s = staging { try? fm.removeItem(at: s) } }

        let source: URL
        let keepParent: Bool
        if urls.count == 1 {
            source = urls[0]
            let isDir = (try? urls[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            keepParent = isDir
        } else {
            // 多选要先把文件凑到一处才能整体打包，这里是一份**完整副本**，
            // 所以放 `~/.FinderX/cache/tmp`，不散落到系统临时目录。
            let temp = AppPaths.makeScratchDir("zip") ?? fm.temporaryDirectory
            for u in urls {
                try? fm.copyItem(at: u, to: temp.appendingPathComponent(u.lastPathComponent))
            }
            staging = temp
            source = temp
            keepParent = false
        }

        var args = ["-c", "-k", "--sequesterRsrc"]
        if keepParent { args.append("--keepParent") }
        args += [source.path, target.path]

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = args
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                UndoHistory.shared.record("压缩「\(target.lastPathComponent)」") {
                    UndoSupport.remove([target])
                }
            } else {
                presentError(NSError(domain: "FinderX", code: Int(proc.terminationStatus),
                                     userInfo: [NSLocalizedDescriptionKey:
                                                    "ditto 退出码 \(proc.terminationStatus)"]),
                             title: "压缩失败")
            }
        } catch {
            presentError(error, title: "压缩失败")
        }
    }

    // MARK: - 标签

    /// 设置 Finder 标签颜色（通过扩展属性 com.apple.metadata:_kMDItemUserTags 的 plist）
    static func setTag(_ urls: [URL], colorIndex: Int?) {
        let name = "com.apple.metadata:_kMDItemUserTags"
        for u in urls {
            u.withUnsafeFileSystemRepresentation { path -> Void in
                guard let path = path else { return }
                if let c = colorIndex {
                    let tags = [tagNameForSystem(c)]
                    guard let data = try? PropertyListSerialization.data(
                        fromPropertyList: tags, format: .binary, options: 0) else { return }
                    _ = data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Int32 in
                        setxattr(path, name, buf.baseAddress, buf.count, 0, 0)
                    }
                } else {
                    // 清空标签必须删除扩展属性，写入空数组不会生效
                    _ = removexattr(path, name, 0)
                }
            }
        }
    }

    static func tagNameForSystem(_ idx: Int) -> String {
        ["Gray", "Green", "Purple", "Blue", "Yellow", "Red", "Orange"][max(0, min(6, idx))]
    }

    // MARK: - 路径 / 终端

    /// 拷贝路径到剪贴板。
    ///
    /// `quoted: true` 会给每条路径包上**英文双引号** —— 右键菜单「拷贝路径」用这个，
    /// 因为粘到终端 / 脚本里时，名字带空格的路径（如 `新建文件夹 2`）不加引号会被拆成两个参数。
    /// 地址栏那个「复制路径」按钮不加引号（那里是给自己看的地址，加了反而碍事）。
    static func copyPath(_ urls: [URL], quoted: Bool = false) {
        let paths = urls.map { $0.path }
        let s = quoted ? paths.map { "\"\($0)\"" }.joined(separator: "\n")
                       : paths.joined(separator: "\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
        // 让地址栏弹出「路径已复制」提示（2 秒自动消失）
        NotificationCenter.default.post(name: .finderxPathCopied, object: nil)
    }

    /// 「在终端中打开」= 生成 `cd "绝对路径"` 放进剪贴板，并把「终端」带到前台。
    ///
    /// 不依赖 Terminal 的 `--workingDirectory` 参数（那个参数在部分系统版本 /
    /// 第三方终端上不生效，用户反馈"点了没反应"）。现在用户粘一下回车就进去了，
    /// 换 iTerm 之类的终端也一样能用。
    static func openInTerminal(_ url: URL) {
        let cmd = cdCommand(for: url)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(cmd, forType: .string)
        NotificationCenter.default.post(name: .finderxPathCopied,
                                        object: "cd 命令已复制，粘到终端回车即可")
        activateTerminal()
    }

    /// 生成 `cd "路径"`（英文双引号；带空格的路径也不会被拆开）
    static func cdCommand(for url: URL) -> String {
        let dir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            ? url : url.deletingLastPathComponent()
        return "cd \"\(dir.path)\""
    }

    /// 把「终端」带到前台；没在运行就启动它。已在运行时不新开窗口 ——
    /// 路径已经在剪贴板里，用户自己粘贴。
    private static func activateTerminal() {
        let bid = "com.apple.Terminal"
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
            if #available(macOS 14.0, *) {
                app.activate(from: .current, options: [])
            } else {
                app.activate(options: [.activateIgnoringOtherApps])
            }
            return
        }
        if let term = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            NSWorkspace.shared.openApplication(at: term,
                                               configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: - 错误提示

    static func presentError(_ error: Error, title: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.runModal()
    }
}

final class OpenWithHelper: NSObject {
    static let shared = OpenWithHelper()
    /// 当前要打开的文件
    var currentFile: URL?

    @objc func openApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL, let file = currentFile else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: cfg, completionHandler: nil)
    }
}

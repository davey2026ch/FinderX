import AppKit
import Foundation

/// 左侧边栏「位置」里的虚拟位置：**网络**。
///
/// 和「应用程序」一样是特殊位置，但不要求磁盘上真的存在 `/Network` 目录：
/// 列表内容由「已挂载的网络共享卷」+「局域网发现的服务器（Bonjour）」拼出来。
enum NetworkView {
    /// 虚拟路径（统一用 `/Network`，标题显示为「网络」）
    static let url = URL(fileURLWithPath: "/Network")
    static let title = "网络"
    static let connectMenuTitle = "连接服务器…"

    /// 这个目录是不是「网络」虚拟位置
    static func applies(to directory: URL) -> Bool {
        directory.isFileURL && directory.standardizedFileURL.path == "/Network"
    }

    /// 这一项是不是还没挂载的服务器（smb:// 等非本地文件地址）
    static func isServerItem(_ item: FileItem) -> Bool { item.isNetworkServer }

    /// 组装「网络」位置里的条目：
    /// - 已挂载的网络卷（本地外接盘不在这里重复出现，它们已经在侧边栏单独列出）
    /// - 发现的网络服务器
    /// 统一按名称自然排序（和普通文件夹一致）
    static func items(servers: [NetworkServer] = NetworkDiscoveryStore.shared.servers,
                      volumes: [RemovableVolume] = RemovableVolumesStore.shared.volumes) -> [FileItem] {
        var out: [FileItem] = []
        for v in volumes where v.isNetwork {
            var it = FileItem(url: v.url, name: v.name, isDirectory: true)
            it.symbolOverride = "network"
            it.kind = "网络共享"
            out.append(it)
        }
        for s in servers {
            var it = FileItem(url: s.url, name: s.name, isDirectory: true)
            it.symbolOverride = "network"
            it.kind = "网络服务器"
            out.append(it)
        }
        return out.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - 地址整理

    /// 把用户输入整理成可连接的服务器地址（纯函数，自检直接验证）。
    ///
    /// 支持：
    /// - 纯主机 / IP：`192.168.1.10` → `smb://192.168.1.10`
    /// - 主机 + 共享：`mini.local/共享` → `smb://mini.local/共享`
    /// - 已带协议：`smb://mini.local`、`afp://...`、`nfs://...`、`ftp://...` 原样保留
    /// - 带引号 / 前后空格的粘贴文本
    static func normalizeServerAddress(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("//") {
            s = "smb:" + s
        } else if !s.contains("://") {
            s = "smb://" + s
        }
        // 地址里带空格（如 `smb://server/共享 文件夹`）时先转义再解析
        let allowed = ["smb", "afp", "nfs", "cifs", "ftp", "sftp", "http", "https"]
        func parse(_ str: String) -> URL? {
            guard let c = URLComponents(string: str),
                  let scheme = c.scheme?.lowercased(),
                  allowed.contains(scheme),
                  let host = c.host, !host.isEmpty,
                  !host.contains(where: { $0.isWhitespace }) else { return nil }
            var fixed = c
            // cifs 统一按 smb 连接
            fixed.scheme = scheme == "cifs" ? "smb" : scheme
            return fixed.url
        }
        if let u = parse(s) { return u }
        return parse(s.replacingOccurrences(of: " ", with: "%20"))
    }

    // MARK: - 动作

    /// 连接服务器（交给系统挂载；成功后挂载的网络卷会出现在「网络」里）
    static func connect(to url: URL) {
        NSWorkspace.shared.open(url)
    }

    /// 弹出输入框，让用户输入服务器地址并连接
    static func promptConnect() {
        let alert = NSAlert()
        alert.messageText = connectMenuTitle.replacingOccurrences(of: "…", with: "")
        alert.informativeText = "输入服务器地址或共享文件夹，例如 smb://192.168.1.10/共享"
        alert.addButton(withTitle: "连接")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "smb://服务器/共享文件夹"
        field.stringValue = Prefs.shared.string("lastServerAddress") ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let target = normalizeServerAddress(field.stringValue) else {
            let bad = NSAlert()
            bad.messageText = "地址无效"
            bad.informativeText = "请输入类似 smb://192.168.1.10 或 smb://server/共享 的地址。"
            bad.addButton(withTitle: "好")
            bad.runModal()
            return
        }
        Prefs.shared.set(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                         forKey: "lastServerAddress")
        connect(to: target)
    }

    /// 推出（卸载）一个网络共享卷
    static func eject(_ url: URL, completion: ((Error?) -> Void)? = nil) {
        FileManager.default.unmountVolume(at: url, options: []) { error in
            DispatchQueue.main.async {
                if let error = error {
                    let alert = NSAlert()
                    alert.messageText = "无法推出“\(url.lastPathComponent)”"
                    alert.informativeText = error.localizedDescription
                    alert.addButton(withTitle: "好")
                    alert.runModal()
                }
                completion?(error)
            }
        }
    }
}

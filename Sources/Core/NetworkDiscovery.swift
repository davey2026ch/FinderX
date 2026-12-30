import AppKit
import Combine
import Foundation
import SystemConfiguration

// MARK: - 局域网服务器发现（Bonjour）

extension Notification.Name {
    /// 网络位置的内容变了（发现了 / 移除了服务器，或挂载 / 卸载了网络卷）
    static let finderxNetworkChanged = Notification.Name("com.finderx.networkChanged")
}

/// 一条 Bonjour 服务记录（摊平成纯数据，便于自检）
struct DiscoveredService: Equatable {
    var name: String
    /// 解析出来的主机名（如 `mini.local`）；还没解析完时为 nil
    var host: String?
    var serviceType: String
}

/// 侧边栏「网络」里显示的一台服务器
struct NetworkServer: Identifiable, Equatable {
    let name: String
    /// 连接用的主机名（解析出 hostName 就用它，否则退回服务名）
    let host: String
    let scheme: String
    let url: URL

    var id: String { url.absoluteString }
}

/// 监听局域网里的文件共享服务（SMB / AFP / NFS），供「网络」位置列出。
///
/// 只在用户第一次打开「网络」时启动（避免应用一启动就弹本地网络权限框）。
final class NetworkDiscoveryStore: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let shared = NetworkDiscoveryStore()

    @Published private(set) var servers: [NetworkServer] = []
    /// 是否已经开始浏览（幂等）
    private(set) var isStarted = false
    /// 累计发现过的服务条数（诊断 / 自检用）
    private(set) var discoveredCount = 0
    /// Bonjour 搜索失败的原因（没有本地网络权限等；诊断 / 自检用）
    private(set) var lastSearchError: String?

    static let serviceTypes = ["_smb._tcp.", "_afpovertcp._tcp.", "_nfs._tcp."]

    /// ⚠️ 一个 NetServiceBrowser 同时只能跑一个搜索（第二个类型会报 -72003 ActivityInProgress
    /// 并把整个搜索取消掉），所以每种服务类型各用一个 browser。
    private var browsers: [NetServiceBrowser] = []
    private var services: [ObjectIdentifier: NetService] = [:]
    private var entries: [ObjectIdentifier: DiscoveredService] = [:]

    private override init() { super.init() }

    /// 开始浏览（幂等；只能在主线程调用，内部会自动切回主线程）
    func start() {
        guard !isStarted else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.start() }
            return
        }
        isStarted = true
        lastSearchError = nil
        for type in Self.serviceTypes {
            let b = NetServiceBrowser()
            b.delegate = self
            browsers.append(b)
            b.searchForServices(ofType: type, inDomain: "local.")
        }
    }

    /// 重新发起一轮搜索（例如用户在系统设置里刚打开了本地网络权限）
    func restart() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.restart() }
            return
        }
        for b in browsers { b.stop() }
        browsers.removeAll()
        services.removeAll()
        entries.removeAll()
        isStarted = false
        start()
        refreshServers()
    }

    /// 本机主机名（LocalHostName，如 `mini`）。用来把自己从「网络」里排除掉。
    static func localHostName() -> String? {
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty {
            return name.lowercased()
        }
        let h = ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? ""
        if h.isEmpty || h.lowercased() == "localhost" { return nil }
        return h.lowercased()
    }

    // MARK: 纯逻辑：服务类型 → 协议 / 优先级，以及合并去重

    static func serviceScheme(_ type: String) -> String {
        let t = type.lowercased()
        if t.contains("_smb") || t.contains("_cifs") || t.contains("_microsoft-ds") { return "smb" }
        if t.contains("_afpovertcp") { return "afp" }
        if t.contains("_nfs") { return "nfs" }
        return "smb"
    }

    static func servicePriority(_ type: String) -> Int {
        switch serviceScheme(type) {
        case "smb": return 0
        case "afp": return 1
        case "nfs": return 2
        default: return 3
        }
    }

    /// 把原始服务记录整理成界面用的服务器列表：
    /// - 同一台主机同时广播多种服务（smb + afp）只留一条，优先 smb
    /// - 排除本机（`excludingHost` 传 LocalHostName，如 `mini`）
    /// - 按名称自然排序（同名再按地址排，保证稳定）
    static func makeServers(from entries: [DiscoveredService],
                            excludingHost: String? = nil) -> [NetworkServer] {
        let exclude = excludingHost?
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            .lowercased()

        struct Picked {
            var name: String
            var host: String?
            var scheme: String
            var priority: Int
        }
        var picked: [String: Picked] = [:]

        for e in entries {
            let name = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let rawHost = (e.host ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            let hostLabel = rawHost.lowercased().split(separator: ".").first.map(String.init) ?? ""
            if let ex = exclude, !ex.isEmpty,
               hostLabel == ex || rawHost.lowercased() == ex {
                continue
            }
            let key = rawHost.isEmpty ? "name:" + name.lowercased() : "host:" + rawHost.lowercased()
            let scheme = serviceScheme(e.serviceType)
            let priority = servicePriority(e.serviceType)
            let candidate = Picked(name: name,
                                   host: rawHost.isEmpty ? nil : rawHost,
                                   scheme: scheme,
                                   priority: priority)
            if let old = picked[key] {
                if priority < old.priority {
                    picked[key] = candidate
                } else if priority == old.priority, old.host == nil, candidate.host != nil {
                    picked[key] = candidate
                }
            } else {
                picked[key] = candidate
            }
        }

        var out: [NetworkServer] = []
        for p in picked.values {
            let host = p.host ?? p.name
            let encoded = host.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? host
            guard let url = URL(string: "\(p.scheme)://\(encoded)") else { continue }
            out.append(NetworkServer(name: p.name, host: host, scheme: p.scheme, url: url))
        }
        out.sort {
            let c = $0.name.localizedStandardCompare($1.name)
            if c != .orderedSame { return c == .orderedAscending }
            return $0.id < $1.id
        }
        return out
    }

    private func refreshServers() {
        let fresh = Self.makeServers(from: Array(entries.values),
                                     excludingHost: Self.localHostName())
        if fresh != servers {
            servers = fresh
            NotificationCenter.default.post(name: .finderxNetworkChanged, object: nil)
        }
    }

    // MARK: NetServiceBrowserDelegate

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let id = ObjectIdentifier(service)
        services[id] = service
        entries[id] = DiscoveredService(name: service.name, host: nil, serviceType: service.type)
        discoveredCount += 1
        service.delegate = self
        service.resolve(withTimeout: 4.0)
        refreshServers()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let id = ObjectIdentifier(service)
        services.removeValue(forKey: id)
        entries.removeValue(forKey: id)
        refreshServers()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        // 没有本地网络权限 / Bonjour 不可用：保持现有列表，不弹错（诊断信息留给自己）
        lastSearchError = "\(errorDict)"
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didStopSearch errorDict: [String: NSNumber]) {
        if !errorDict.isEmpty { lastSearchError = "\(errorDict)" }
    }

    // MARK: NetServiceDelegate

    func netServiceDidResolveAddress(_ sender: NetService) {
        let id = ObjectIdentifier(sender)
        guard var e = entries[id] else { return }
        if let h = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")),
           !h.isEmpty {
            e.host = h
        }
        entries[id] = e
        refreshServers()
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        // 解析失败时保留"按服务名"的条目，用户仍可尝试连接
    }
}

import AppKit
import Combine
import Foundation

// MARK: - 外接磁盘 / 可移动卷（左侧边栏「位置」下方显示）

struct RemovableVolume: Identifiable, Equatable {
    let url: URL
    let name: String
    /// 网络卷（用地球/网络图标区分）
    let isNetwork: Bool
    var id: URL { url }
    var symbol: String { isNetwork ? "network" : "externaldrive" }
}

/// 供扫描与自检使用的卷描述（把系统属性摊平成纯数据，方便验证过滤规则）
struct VolumeCandidate {
    var url: URL
    var name: String?
    var isInternal: Bool?
    var isBrowsable: Bool?
    var isLocal: Bool?
    var isRoot: Bool?
}

/// 监听并维护当前挂载的外接卷列表。
///
/// 之前左侧边栏只有写死的「桌面 / 文稿 / 下载 / 图片 / 主目录 / Macintosh HD」，
/// 外接移动硬盘插上后系统挂载在 `/Volumes/xxx`，侧边栏完全不知情。
/// 这里从系统挂载卷里筛出「非内置、可浏览、位于 /Volumes 下」的卷，并监听挂载/卸载通知实时刷新。
final class RemovableVolumesStore: ObservableObject {
    static let shared = RemovableVolumesStore()

    @Published private(set) var volumes: [RemovableVolume] = []
    /// 刷新次数（自检用：确认挂载通知真的触发了刷新）
    private(set) var refreshCount = 0

    private var observers: [NSObjectProtocol] = []
    private var started = false

    private init() {}

    /// 开始监听（幂等）
    func start() {
        guard !started else { return }
        started = true
        refresh()
        let nc = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification,
        ]
        for name in names {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        }
    }

    /// 重新扫描当前挂载卷
    func refresh() {
        refreshCount += 1
        let fresh = Self.scan()
        if fresh != volumes {
            volumes = fresh
            // 「网络」位置里也列出挂载的网络卷，挂载 / 卸载后要跟着刷新
            NotificationCenter.default.post(name: .finderxNetworkChanged, object: nil)
        }
    }

    deinit {
        let nc = NSWorkspace.shared.notificationCenter
        for o in observers { nc.removeObserver(o) }
    }

    // MARK: 扫描 / 过滤（纯逻辑，可自检）

    static func scan() -> [RemovableVolume] {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeIsInternalKey, .volumeIsBrowsableKey,
            .volumeIsLocalKey, .volumeIsRootFileSystemKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                          options: [.skipHiddenVolumes]) ?? []
        let keySet = Set(keys)
        let candidates: [VolumeCandidate] = urls.map { url in
            let v = try? url.resourceValues(forKeys: keySet)
            return VolumeCandidate(url: url,
                                   name: v?.volumeName,
                                   isInternal: v?.volumeIsInternal,
                                   isBrowsable: v?.volumeIsBrowsable,
                                   isLocal: v?.volumeIsLocal,
                                   isRoot: v?.volumeIsRootFileSystem)
        }
        return externalVolumes(from: candidates)
    }

    /// 从系统卷列表里挑出应该显示在侧边栏的「外接设备」：
    /// - 不要根卷 `/`、不要内置盘、不要系统内部卷 `/System/Volumes/*`
    /// - 只要可浏览、挂载在 `/Volumes/` 下的卷（外置硬盘、U 盘、磁盘映像、网络卷）
    /// - 按名称排序（本地化自然排序）
    static func externalVolumes(from candidates: [VolumeCandidate]) -> [RemovableVolume] {
        var out: [RemovableVolume] = []
        for c in candidates {
            let path = c.url.standardizedFileURL.path
            guard path != "/" else { continue }
            guard path.hasPrefix("/Volumes/") else { continue }
            if c.isRoot == true { continue }
            if c.isInternal == true { continue }
            if c.isBrowsable == false { continue }
            let trimmedName = c.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = trimmedName.isEmpty ? c.url.lastPathComponent : trimmedName
            out.append(RemovableVolume(url: c.url, name: name, isNetwork: c.isLocal == false))
        }
        out.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return out
    }
}

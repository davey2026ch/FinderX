import AppKit
import UniformTypeIdentifiers

/// 统一的系统图标（文件夹 / 应用程序），带缓存。
///
/// 文件夹图标取自 macOS 自带的 `public.folder` 类型图标，
/// 与访达显示的是同一套资源，比手绘的蓝色方块自然得多。
final class SystemIcons {
    static let shared = SystemIcons()

    private let folder: NSImage
    private var appCache: [String: NSImage] = [:]
    private let lock = NSLock()

    private init() {
        let base = NSWorkspace.shared.icon(for: .folder)
        base.size = NSSize(width: 128, height: 128)
        folder = base
    }

    /// 文件夹图标：统一使用系统标准文件夹图标
    func folderIcon(for url: URL) -> NSImage { folder }

    /// 应用程序图标：带缓存，避免滚动时反复问 Launch Services
    func applicationIcon(for url: URL) -> NSImage {
        let key = url.path
        lock.lock()
        if let hit = appCache[key] { lock.unlock(); return hit }
        lock.unlock()

        let img = NSWorkspace.shared.icon(forFile: key)
        img.size = NSSize(width: 128, height: 128)
        lock.lock()
        if appCache.count > 800 { appCache.removeAll(keepingCapacity: true) }
        appCache[key] = img
        lock.unlock()
        return img
    }
}

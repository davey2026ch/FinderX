import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 原生拖放（绕过 SwiftUI onDrag/onDrop 的数据丢失问题）
//
// 🔴 为什么必须这么做（2026-12-03 实测结论）：
// SwiftUI 的 `.onDrag { NSItemProvider }` 在传给 `.onDrop` 时，
// **会把 provider 里的自定义类型全部过滤掉，只留 public.file-url**。
// 实测日志：
//   发起：[public.file-url, public.url, com.test.dragpaths]   ← 三个类型都在
//   接收：[public.file-url]                                  ← 只剩一个
// 同窗口、跨窗口都一样。
// 后果就是用户反复遇到的：「框选多个拖过去 → 变成复制、而且只搬 1 个」
// （因为自定义的"整组路径"和"移动意图"都丢了，接收方只能按外部拖入处理）。
//
// 换用 AppKit 的 NSDraggingSource / NSDraggingDestination 后，
// 同一份数据能完整送达（实测 3 个路径全部收到）。
// 因此：**拖拽源和拖放目标都用 AppKit 实现，SwiftUI 只负责显示。**

/// 拖拽数据的类型标识
enum DragPasteboard {
    /// 整组路径，每行一个（系统标准的多文件格式）
    static let paths = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    /// 本应用自己的整组路径（同样每行一个），用于明确区分"内部拖拽"
    static let finderxPaths = NSPasteboard.PasteboardType("com.finderx.paths")

    /// 从拖放信息里取出全部路径（按优先级尝试）
    static func urls(from info: NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard

        // ① 本应用自己写的（能确定是"移动"）
        if let s = pb.string(forType: finderxPaths) {
            let list = parse(s)
            if !list.isEmpty { return list }
        }
        // ② 系统标准的文件列表（访达等多文件拖拽就是用它）
        if let s = pb.string(forType: paths) {
            let list = parse(s)
            if !list.isEmpty { return list }
        }
        // ③ 属性列表形式的文件列表
        if let plist = pb.propertyList(forType: paths) as? [String] {
            let list = plist.compactMap { existingURL($0) }
            if !list.isEmpty { return list }
        }
        // ④ 单个或多个 file-url
        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return urls
        }
        return []
    }

    /// 从「拖拽专用剪贴板」直接取路径。
    ///
    /// SwiftUI 的 `onDrop` 只给 NSItemProvider，而 provider 是在拖拽数据外面包了一层，
    /// 我们写的 `com.finderx.paths` / `NSFilenamesPboardType` 到那一层往往读不出来
    /// （表现为"松手没反应"）。拖拽过程中系统剪贴板 `.drag` 一直是有效的，
    /// 直接从它读最可靠。
    static func urlsFromDragPasteboard() -> [URL] {
        let pb = NSPasteboard(name: .drag)
        if let s = pb.string(forType: finderxPaths) {
            let urls = parse(s)
            if !urls.isEmpty { return urls }
        }
        // ⚠️ 系统会自动把 public.file-url 合成为 NSFilenamesPboardType，
        // 而 `string(forType:)` 读到的是一份属性列表 XML 文本（不是"一行一个路径"），
        // parse 出来是空的。以前直接 return，导致外部拖入的多文件被读成 0 个；
        // 空了要继续走下面的 propertyList / file-url。
        if let s = pb.string(forType: paths) {
            let urls = parse(s)
            if !urls.isEmpty { return urls }
        }
        if let list = pb.propertyList(forType: paths) as? [String] {
            let urls = list.compactMap { existingURL($0) }
            if !urls.isEmpty { return urls }
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty { return urls }
        return []
    }

    /// 当前正在进行的拖拽（在 `performDrop` 里读最可靠）。
    ///
    /// 返回 `(路径列表, 是否本应用发起)`。**所有接收端都应该先用它**，
    /// 再用 NSItemProvider 做兜底 —— provider 那一层读不出我们写的路径，
    /// 这是"跨窗口拖动没反应"的根因。
    static func currentDrag() -> (urls: [URL], isInternal: Bool) {
        let pb = NSPasteboard(name: .drag)
        let internalDrag = pb.string(forType: finderxPaths) != nil
        return (urlsFromDragPasteboard(), internalDrag)
    }

    /// 这次拖拽是不是本应用发起的（决定"移动"还是"复制"）
    static func isInternal(_ info: NSDraggingInfo) -> Bool {
        info.draggingPasteboard.string(forType: finderxPaths) != nil
    }

    private static func parse(_ s: String) -> [URL] {
        s.split(separator: "\n")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .compactMap { existingURL($0) }
    }

    private static func existingURL(_ p: String) -> URL? {
        let expanded = (p as NSString).expandingTildeInPath
        return FileManager.default.fileExists(atPath: expanded)
            ? URL(fileURLWithPath: expanded) : nil
    }
}

// MARK: - 拖拽源

/// 给 SwiftUI 视图登记"这一块可以拖出去"。
///
/// 它**不接管任何鼠标事件**（`hitTest` 恒返回 nil），
/// 只负责把自己登记给 `DragTrigger`（位置在命中时由 `DragTrigger` 现算，不缓存）。
/// 真正的拖拽判定由应用级监听器完成 —— 这样点击选中、双击打开、框选都不受影响。

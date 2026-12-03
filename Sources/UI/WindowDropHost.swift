import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 窗口级兜底落点（收藏栏 / 标签栏等）
final class WindowDropHost: NSView {
    private weak var state: TabState?
    /// 当前是否高亮"收藏栏"（只在状态变化时发通知，避免每帧都刷界面）
    private var favoritesHighlight = false

    static func attach(to container: NSView, state: TabState) {
        // 移除旧的，避免重复
        container.subviews.compactMap { $0 as? WindowDropHost }.forEach { $0.removeFromSuperview() }

        let host = WindowDropHost(frame: container.bounds)
        host.state = state
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.registerForDraggedTypes([DragPasteboard.finderxPaths, DragPasteboard.paths,
                                      .fileURL, NSPasteboard.PasteboardType("public.file-url")])
        // 放在最底层：不挡任何点击
        container.addSubview(host, positioned: .below, relativeTo: nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
            NSLog("[FXDROP] WindowDropHost entered")
        }
        updateFavoritesTarget(sender)
        // 落在收藏栏 = 收藏（不改动文件），光标显示"可放入"
        if isInFavoritesBar(sender) { return .copy }
        return DragPasteboard.isInternal(sender) ? .move : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateFavoritesTarget(sender)
        if isInFavoritesBar(sender) { return .copy }
        return DragPasteboard.isInternal(sender) ? .move : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setFavoritesHighlight(false)
    }

    /// 只有"状态变了"才发通知，别每一帧都让 SwiftUI 重绘
    private func updateFavoritesTarget(_ sender: NSDraggingInfo) {
        setFavoritesHighlight(isInFavoritesBar(sender))
    }

    private func setFavoritesHighlight(_ on: Bool) {
        guard favoritesHighlight != on else { return }
        favoritesHighlight = on
        NotificationCenter.default.post(name: .finderxFavoritesDragTarget, object: on)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
            NSLog("[FXDROP] WindowDropHost conclude")
        }
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
            NSLog("[FXDROP] WindowDropHost prepare")
        }
        return true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = DragPasteboard.urls(from: sender)
        if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
            NSLog("[FXDROP] perform urls=%d internal=%d", urls.count, DragPasteboard.isInternal(sender) ? 1 : 0)
        }
        guard !urls.isEmpty, let state = state else { return false }

        // 落在"收藏夹那一行"里 = 收藏，而不是把文件搬进当前目录。
        //
        // 这一层是窗口最底层的兜底接收者：SwiftUI 那边（收藏栏自己的 onDrop）
        // 如果因为内部的横向滚动视图把拖拽事件接走而没收到，就会落到这里。
        // 以前落到这里一律按"移进当前目录"处理 —— 拖到收藏栏上没反应（或文件原地不动），
        // 用户看到的就是"拖到收藏夹经常失败"。
        if isInFavoritesBar(sender) {
            setFavoritesHighlight(false)
            for url in urls {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                let folder = isDir.boolValue ? url : url.deletingLastPathComponent()
                _ = FavoritesStore.shared.add(url: folder)
            }
            if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
                NSLog("[FXDROP] 收藏 %d 项", urls.count)
            }
            return true
        }

        // 落到哪个标签页：用窗口坐标判断鼠标在哪个窗口；目录就用该窗口当前选中的标签
        guard let dest = state.selectedTab?.listingURL else { return false }

        let result: FileActions.DropResult
        if DragPasteboard.isInternal(sender) {
            result = FileActions.moveItems(urls, into: dest)
        } else {
            result = FileActions.copyItems(urls, into: dest)
        }
        state.refreshTabs(around: result.affectedDirs)
        for t in state.tabs { t.reload(force: true) }
        return !result.moved.isEmpty
    }

    /// 拖拽落点是否落在「收藏夹那一行」。
    /// 布局从上到下是：标签栏 TitleBarMetrics.height → 收藏栏 favoritesBarHeight → 工具栏。
    private func isInFavoritesBar(_ sender: NSDraggingInfo) -> Bool {
        guard let window = self.window, let content = window.contentView else { return false }
        // draggingLocation 是窗口坐标（左下原点），换算成"距离窗口顶部的距离"
        let fromTop = content.bounds.height - sender.draggingLocation.y
        return Self.isFavoritesBarDrop(fromTop: fromTop)
    }

    /// 纯几何判断（单独抽出来便于自检）：从窗口顶部往下 `fromTop` 点，是不是收藏栏那一行
    static func isFavoritesBarDrop(fromTop: CGFloat) -> Bool {
        fromTop >= TitleBarMetrics.height
            && fromTop <= TitleBarMetrics.height + TitleBarMetrics.favoritesBarHeight
    }
}

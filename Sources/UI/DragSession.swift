import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 拖拽手势触发与拖拽会话生命周期
final class DragTrigger {
    static let shared = DragTrigger()

    /// 一个可拖拽区域：**只登记视图身份**，位置在命中那一刻现算。
    ///
    /// 🔴 以前把窗口矩形缓存在这里（视图 layout 时上报一次），这是个会"长出文件"的坑：
    /// SwiftUI 回收格子 / 内容滚动 / 换目录 / 改窗口大小之后，缓存下来的矩形就成了幽灵区域，
    /// 还停在原来那格的位置上。于是用户在**空白处**按下拖动，反而命中一个早就搬走（甚至已经删除）
    /// 的文件 —— 拖起来凭空冒出一个文件夹 / 文件 / App 的图标，松手还会把它真的移动/复制到当前目录
    /// （用户反馈的"无缘无故出现一个文件夹"）。
    /// 现算就不可能过期：视图一旦离开窗口，它的矩形也自然命中不到了。
    struct Region {
        weak var owner: NSView?
        var urls: () -> [URL]
    }

    private var regions: [Region] = []
    private var monitor: Any?
    private var active: (region: Region, start: NSPoint)?
    private var dragging = false

    /// 真正发起系统拖拽会话。自检里换成记录器，避免真的拉起一次拖放。
    var sessionStarter: ([URL], NSEvent, NSWindow) -> Void = { urls, event, window in
        NativeDragSession.start(urls: urls, event: event, window: window)
    }

    /// 登记 / 更新一个视图的可拖拽区域（用视图身份做键，位置现算）
    func add(owner: NSView, urls: @escaping () -> [URL]) {
        prune()
        if let idx = regions.firstIndex(where: { $0.owner === owner }) {
            regions[idx].urls = urls
        } else {
            regions.append(Region(owner: owner, urls: urls))
        }
        // 安全阀：正常情况一个窗口几十个格子，超过 2000 说明异常，清掉旧的
        if regions.count > 2000 { regions.removeFirst(regions.count - 1000) }
        install()
    }

    /// 视图离开窗口 / 被销毁时注销。不注销就会留下"点得到、其实不存在"的拖拽区。
    func remove(owner: NSView) {
        regions.removeAll { $0.owner == nil || $0.owner === owner }
    }

    /// 清掉已经失效的登记（视图没了、或者已经不在任何窗口里）。
    ///
    /// ⚠️ 这里**不**清"被隐藏"的登记：SwiftUI 可能只是临时藏起来（切标签、过渡动画），
    /// 藏起来时清掉的话，重新显示时如果没有再走一次 layout，这个格子就永远拖不动了。
    /// 隐藏的登记在命中判定里跳过即可（见 `region(at:in:)`）。
    private func prune() {
        regions.removeAll { r in
            guard let v = r.owner else { return true }
            return v.window == nil
        }
    }

    /// 鼠标下面的可拖拽区域（后登记的优先，等同于后画的在上层）。
    /// 位置是**现算**的，所以不会命中已经滚走 / 被回收的格子。
    private func region(at p: NSPoint, in win: NSWindow) -> Region? {
        for r in regions.reversed() {
            guard let v = r.owner, v.window === win, !v.isHiddenOrHasHiddenAncestor else { continue }
            let rect = v.convert(v.bounds, to: nil)     // 窗口坐标系（左下原点）
            guard rect.width > 1, rect.height > 1, rect.contains(p) else { continue }
            return r
        }
        return nil
    }

    private func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] e in
            self?.handle(e)
            return e   // 不拦截，事件继续正常派发
        }
    }

    /// 这个窗口坐标点是不是落在**正在编辑的文本框**里。
    ///
    /// 为什么必须判断：重命名时输入框正好压在同一格文件名的拖拽区上（同一份几何），
    /// 而 `DragTrigger` 是应用级事件监听，只看坐标、不看 hitTest ——
    /// 用户在输入框里按下左键往旁边轻轻一拖，就被当成"拖这个文件"拉起了拖拽会话；
    /// 松手时投放目标又是这块输入框，文本编辑器接过 file-url 直接把它写进框里。
    /// 于是名字变成「PlayerX/Users/davey/Downloads/PlayerX」（用户反馈）。
    /// 在文本框里拖动必须是"选文字"，所以拖拽起点和框选起点都要绕开这里。
    func isTextInputPoint(_ p: NSPoint, in win: NSWindow) -> Bool {
        if let content = win.contentView {
            var v = content.hitTest(content.convert(p, from: nil))
            while let cur = v {
                if let tf = cur as? NSTextField { return tf.isEditable }
                if let tv = cur as? NSTextView { return tv.isEditable }
                v = cur.superview
            }
        }
        // 兜底：field editor 是窗口的 firstResponder，个别情况下命中测试会落回
        // SwiftUI 的宿主视图而不是文本框本身。按"焦点窗口的编辑器矩形"再判一次。
        if let tv = win.firstResponder as? NSTextView, tv.isEditable,
           tv.convert(tv.bounds, to: nil).contains(p) { return true }
        if let tf = win.firstResponder as? NSTextField, tf.isEditable,
           tf.convert(tf.bounds, to: nil).contains(p) { return true }
        return false
    }

    private func handle(_ e: NSEvent) {
        guard let win = e.window else { return }
        let p = e.locationInWindow

        switch e.type {
        case .leftMouseDown:
            active = nil
            dragging = false
            prune()
            // 文本框（重命名输入框 / 地址栏 / 搜索框）里按下拖动 = 选文字，绝不拖文件
            if isTextInputPoint(p, in: win) {
                if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
                    NSLog("[FXDRAG] down p=%@ in text input → 不登记拖拽", NSStringFromPoint(p))
                }
                return
            }
            active = region(at: p, in: win).map { ($0, p) }
            if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
                NSLog("[FXDRAG] down p=%@ regions=%d hit=%d", NSStringFromPoint(p), regions.count, active == nil ? 0 : 1)
            }

        case .leftMouseDragged:
            guard let a = active, !dragging else { return }
            guard hypot(p.x - a.start.x, p.y - a.start.y) >= 4 else { return }
            // 起拖前再确认一次：按下之后布局可能已经变了（滚动、刷新目录、窗口缩放），
            // 那时就不能假装还在拖它 —— 只检查视图是否还在窗口里，
            // **不**要求鼠标仍在那个矩形内（拖快一点会一下跨出图标，那是正常操作）。
            guard let v = a.region.owner, v.window === win, !v.isHiddenOrHasHiddenAncestor else {
                active = nil
                return
            }
            dragging = true
            let urls = a.region.urls()
            if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
                NSLog("[FXDRAG] begin drag urls=%d", urls.count)
            }
            guard !urls.isEmpty else { return }
            sessionStarter(urls, e, win)
            active = nil

        case .leftMouseUp:
            active = nil
            dragging = false

        default:
            break
        }
    }

    // MARK: - 自检 / 框选共用

    /// 这个点是否落在某个"可以拖走的文件"上（图标或文件名那一块）。
    ///
    /// 框选控制器用它区分「按在文件上（选中/拖动）」和「按在空白处（起框选）」。
    /// **和拖拽判定用同一份实时几何**，所以不会出现"拖拽区和框选区错开十几像素、
    /// 落进缝里时两边同时启动"的老问题。
    func isOverDragRegion(at p: NSPoint, in win: NSWindow) -> Bool {
        region(at: p, in: win) != nil
    }

    /// 这个窗口里有没有登记过拖拽区（首帧/空窗口时用来决定是否回退到旧判定）
    func hasRegions(in win: NSWindow) -> Bool {
        prune()
        return regions.contains { $0.owner?.window === win }
    }

    /// 直接走真实的事件处理路径（绕过 NSEvent 的投递）
    func handleForTest(_ e: NSEvent) { handle(e) }

    func resetForTest() {
        regions.removeAll()
        active = nil
        dragging = false
    }

    var regionCountForTest: Int { regions.count }

    /// 这个点会不会命中某个拖拽区（也就是"按下拖动会拖到文件"）
    func hasRegionForTest(at p: NSPoint, in win: NSWindow) -> Bool {
        isOverDragRegion(at: p, in: win)
    }
}

// MARK: - 原生拖拽会话

enum NativeDragSession {
    /// 生成拖拽剪贴板条目：**一个文件一个条目，每个条目各写一份 public.file-url**。
    ///
    /// 🔴 为什么不能只建一个条目：外部应用（WPS Word、聊天框、网页画布等）读拖进来的文件，
    /// 用的是系统的标准方式 `readObjects(forClasses: [NSURL.self],
    /// options: [.urlReadingFileURLsOnly: true])`，它按条目逐个收集 `public.file-url`。
    /// 以前只有一个条目、且 `public.file-url` 只写了第一张（整组路径塞在自定义类型和
    /// NSFilenamesPboardType 里），所以本应用之间能读全，出了本应用就只剩 1 张
    /// （用户反馈"全选 3 张图拖到 WPS / 对话框，只过去 1 张"）。
    ///
    /// 整组路径与"内部拖拽"标记仍写在第一个条目上：
    /// 本应用接收端（`DragPasteboard.urls` / `currentDrag`）照旧一次取全并识别为移动。
    static func pasteboardItems(for urls: [URL]) -> [NSPasteboardItem] {
        var items: [NSPasteboardItem] = []
        items.reserveCapacity(urls.count)
        for (idx, url) in urls.enumerated() {
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            if idx == 0 {
                // 多文件列表（每行一个）：本应用接收端优先读它
                item.setString(urls.map { $0.path }.joined(separator: "\n"),
                               forType: DragPasteboard.finderxPaths)
                // 系统旧式多文件列表（属性列表数组）：给只认 NSFilenamesPboardType 的接收方
                item.setPropertyList(urls.map { $0.path }, forType: DragPasteboard.paths)
            }
            items.append(item)
        }
        return items
    }

    /// 发起一次系统级拖拽
    static func start(urls: [URL], event: NSEvent, window: NSWindow) {
        guard !urls.isEmpty else { return }
        let items = pasteboardItems(for: urls)

        // 拖拽图标必须**跟着鼠标**：用系统的鼠标位置（屏幕坐标，左下原点），
        // 不要用事件里的 locationInWindow 再换算 —— 快速起拖时那个值可能已经落后，
        // 图标就会和光标拉开距离（用户看到"图标在顶上、鼠标在收藏栏"）。
        let pt = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pt) } ?? NSScreen.main
        var origin = CGPoint(x: pt.x - 22, y: pt.y - 22)
        if let vis = screen?.frame {
            origin.x = min(max(origin.x, vis.minX), vis.maxX - 44)
            origin.y = min(max(origin.y, vis.minY), vis.maxY - 44)
        }

        // 每个文件各一张自己的图标、略微错开（多选拖出去像访达那样是一摞）
        var draggingItems: [NSDraggingItem] = []
        draggingItems.reserveCapacity(urls.count)
        for (idx, url) in urls.enumerated() {
            let img = NSImage(size: NSSize(width: 44, height: 44))
            img.lockFocus()
            NSWorkspace.shared.icon(forFile: url.path)
                .draw(in: NSRect(x: 0, y: 0, width: 44, height: 44))
            img.unlockFocus()

            let draggingItem = NSDraggingItem(pasteboardWriter: items[idx])
            let shift = CGFloat(min(idx, 4)) * 4
            draggingItem.setDraggingFrame(
                NSRect(x: origin.x + shift, y: origin.y - shift, width: 44, height: 44),
                contents: img)
            draggingItems.append(draggingItem)
        }

        // 用一个临时视图承载拖拽会话
        guard let contentView = window.contentView else { return }
        let holder = DragSessionHolder(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        contentView.addSubview(holder)
        let session = holder.beginDraggingSession(with: draggingItems, event: event, source: holder)
        session.draggingFormation = .pile
    }
}

/// 只用来提供 NSDraggingSource 的空视图
final class DragSessionHolder: NSView, NSDraggingSource {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.move, .copy]
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        removeFromSuperview()
    }
}

extension Notification.Name {
    /// 拖拽进入 / 离开「收藏夹那一行」时发出（object: Bool）
    static let finderxFavoritesDragTarget = Notification.Name("com.finderx.favoritesDragTarget")
}

// MARK: - 窗口级拖放兜底

/// 挂在窗口 contentView 上、铺满整个窗口的拖放接收层。
///
/// 为什么需要它：SwiftUI 的 `.onDrop` 会丢弃自定义拖拽类型（实测），
/// 而 SwiftUI 内部生成的 AppKit 视图也不一定让拖拽冒泡到我们自己的 overlay。
/// 直接注册在窗口层最可靠 —— 只要拖到窗口范围内，就至少有一个接收者。
///
/// ⚠️ 这一层放在 SwiftUI 内容的**下面**，所以完全不挡点击；
/// 拖拽事件是 NSView 体系从"最深的可接收视图"开始冒泡，
/// SwiftUI 内部没人接收时会落到这里。

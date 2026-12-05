import AppKit
import SwiftUI

/// 框选控制器。
///
/// 为什么不用 SwiftUI 的 DragGesture：
/// 挂在 ScrollView 内部时，拖拽手势会和滚动视图、文件项的拖拽互相竞争，
/// 表现为「有时能框选、有时没反应」。改用 AppKit 的本地事件监听，
/// 只观察鼠标、不拦截事件分发，和 SwiftUI 的手势系统完全解耦。
///
/// 坐标系：SwiftUI 的 `frame(in: .global)` 在这个 NSHostingView 里
/// 实际返回的是窗口内容坐标（与 NSEvent.locationInWindow 同一原点，但 y 轴方向相反），
/// 所以统一翻转 y 后用 locationInWindow 做命中判定，绝不能混用屏幕坐标。
///
/// ⚠️ **必须做区域判定**：本地监听器会收到整个窗口的鼠标事件，
/// 包括右侧预览栏、分隔手柄、侧边栏。如果不判断落点是否在文件区内，
/// 在预览栏拖动滚动条 / 拖分隔手柄时，控制器会把这些拖拽当成框选，
/// 把文件区里的选中项替换成「矩形盖到的图标」——用户看到的就是
/// 「调宽度 / 拖滚动条之后，左边选中的文件丢了」。
/// 所以下面用 `contentArea`（由单元格外接矩形推出）严格限定范围。
///
/// ⚠️ **每个文件视图都装了一个监听器，必须只认自己窗口的事件**：
/// `NSEvent.addLocalMonitorForEvents` 是**应用级**的，每个窗口里的
/// 文件视图（每个标签页各一个）都会收到**所有窗口**的鼠标事件。
/// 不做窗口归属判断的话，在一个窗口里框选，其它窗口的控制器也会按自己的
/// 坐标系算出落点、画出框、改掉自己的选中项 ——
/// 用户看到的就是「框选右边窗口，左边窗口也在框」。
final class MarqueeController: ObservableObject {
    /// 当前框选矩形（视图本地坐标，左上原点）；nil = 没在框选
    @Published private(set) var rect: CGRect? = nil

    private weak var tab: FolderTab?
    private var itemFrames: [URL: CGRect] = [:]   // 窗口内容坐标（左上原点），**整格**：用于判定"框住了哪些项"
    /// 每项"真正可交互"的区域（图标 + 文件名），由视图上报。
    /// 用于判定"是否按在文件上"，与拖拽区严格一致，避免框选和拖拽抢同一片区域。
    private var hitRects: [CGRect] = []
    private var viewOrigin: CGPoint = .zero        // 视图在窗口内容里的左上角
    /// 文件区视图自身的矩形（窗口内容坐标，左上原点）。用它做区域判定，
    /// 比用「所有单元格外接矩形」准得多：后者在文件少时只覆盖到下边一点，
    /// 在文件多时又会溢出，都不代表用户眼里的"文件区"。
    private var areaRect: CGRect = .zero
    /// 同一个文件区在**窗口坐标**（左下原点）里的矩形，由视图上报。
    /// 有了它就不必再猜"内容区左上原点、y 向下"这种假设 ——
    /// 标题栏高度、`fullSizeContentView`、内容视图有没有被包一层，全都不影响换算。
    private var areaWindowRect: CGRect = .null
    private var monitor: Any?
    private var dragging = false
    private var start: CGPoint = .zero
    private var base: Set<URL> = []
    private var additive = false

    deinit { uninstall() }

    /// 绑定当前要操作的标签页。
    ///
    /// ⚠️ 视图**每次 body 求值**都要调用它（不能只靠 onAppear / onChange）：
    /// 切换标签页时 SwiftUI 会复用同一个 IconsView 实例，onAppear 不再触发；
    /// onChange(of: tab.id) 在批量更新时也不保证触发。
    /// 结果就是控制器还握着上一个标签页的 FolderTab：
    /// 用户在 A 标签框选，改的却是 B 标签的选中项，
    /// 表现为「界面没反应 / 状态栏数字对不上 / 框选像失灵」。
    /// 这里做成幂等：同一个对象直接返回，开销可忽略。
    func attach(_ tab: FolderTab) {
        if self.tab === tab { return }
        // 换标签时先收尾，避免上一个标签的拖拽状态残留
        dragging = false
        rect = nil
        self.tab = tab
    }

    /// itemFrames 与 viewOrigin 都来自 SwiftUI 的 .global 坐标（实为窗口内容坐标，左上原点）。
    func update(itemFrames: [URL: CGRect], hitRects: [CGRect] = [], viewOrigin: CGPoint,
                area: CGRect, windowRect: CGRect = .null) {
        self.itemFrames = itemFrames
        self.hitRects = hitRects
        self.viewOrigin = viewOrigin
        if area.width > 1, area.height > 1 { self.areaRect = area }
        if windowRect.width > 1, windowRect.height > 1 { self.areaWindowRect = windowRect }
    }

    /// 鼠标位置（窗口坐标，左下原点）→ 视图用的坐标（左上原点）。
    ///
    /// 两套坐标的对应关系**用实测的两块矩形算**，不用固定公式：
    /// `areaRect` 是文件区在 SwiftUI 坐标系里的位置，`areaWindowRect` 是同一块区域
    /// 在窗口坐标系里的位置。两者一配，偏移量就出来了。
    ///
    /// 之前写死 `内容高度 - y`，前提是"内容视图和窗口等高、左上角对齐"。
    /// 这个前提一旦不成立（换窗口样式、内容视图被包一层），
    /// 所有命中判定就会整体错位几十像素 —— 表现正是"紧贴文件就框不住"。
    func globalPoint(fromWindow p: CGPoint, in window: NSWindow) -> CGPoint {
        if areaRect.width > 1, areaWindowRect.width > 1 {
            return CGPoint(x: areaRect.minX + (p.x - areaWindowRect.minX),
                           y: areaRect.maxY - (p.y - areaWindowRect.minY))
        }
        let h = window.contentView?.bounds.height ?? window.frame.height
        return CGPoint(x: p.x, y: h - p.y)
    }

    /// 文件区可用范围。
    ///
    /// 右边收 12pt：分隔手柄（7pt 宽）与竖向滚动条都贴在文件区右边缘。
    private var contentArea: CGRect? {
        if areaRect.width > 1, areaRect.height > 1 {
            return CGRect(x: areaRect.minX, y: areaRect.minY,
                          width: max(1, areaRect.width - 12), height: areaRect.height)
        }
        guard !itemFrames.isEmpty else { return nil }
        var r = itemFrames.values.first!
        for f in itemFrames.values.dropFirst() { r = r.union(f) }
        return r.insetBy(dx: -60, dy: -60)
    }

    /// 这个落点是否真的压在某个文件**图标/名字**上（= 用户想选中 / 拖动这个文件）。
    ///
    /// ① 首选**拖拽登记表**（`DragTrigger`）：那里是每组格子实时算出来的矩形，
    ///    和"能不能拖动"是同一份几何 —— 可拖动的地方就不可起框，两边永远不抢。
    ///    以前这里读的是视图用 `ItemHitRectsKey` 上报的数组，而那个数组在 SwiftUI
    ///    只刷新部分格子时会**丢条目**（实测：改一次选中后十个格子只剩一个的两条），
    ///    于是"按在文件上"被误判成空白 → 框选和拖拽同时启动，选中集合被框选覆盖 ——
    ///    用户看到的正是"框选时好时坏 / 一拖就只剩一个"。
    /// ② 没有登记（首帧、视图还没布局）时，退回视图上报的 hitRects。
    /// ③ 连 hitRects 也没有（纯逻辑测试）时，按格子形状估算。
    private func isOnItem(_ p: CGPoint) -> Bool {
        if let win = tab?.owner?.windowController?.window,
           DragTrigger.shared.hasRegions(in: win) {
            return DragTrigger.shared.isOverDragRegion(at: windowPoint(fromGlobal: p, in: win), in: win)
        }
        if !hitRects.isEmpty {
            return hitRects.contains { $0.contains(p) }
        }
        // 兜底：按格子形状估算。图标格约 120×138，只算中间「图标 + 文件名」那一块；
        // 列表行只有 26pt 高，按 dy:20 收缩会得到负高度（contains 恒 false），
        // 所以要单独处理。
        for f in itemFrames.values {
            let hit: CGRect
            if f.height <= 40 {
                hit = f.insetBy(dx: 6, dy: 3)
            } else {
                hit = f.insetBy(dx: f.width * 0.26, dy: 20)
            }
            if hit.contains(p) { return true }
        }
        return false
    }

    /// `globalPoint(fromWindow:in:)` 的逆变换：视图坐标（左上原点）→ 窗口坐标（左下原点）。
    /// 同样用**实测的两块矩形**换算，不写死公式。
    private func windowPoint(fromGlobal g: CGPoint, in window: NSWindow) -> CGPoint {
        if areaRect.width > 1, areaWindowRect.width > 1 {
            return CGPoint(x: areaWindowRect.minX + (g.x - areaRect.minX),
                           y: areaWindowRect.minY + (areaRect.maxY - g.y))
        }
        let h = window.contentView?.bounds.height ?? window.frame.height
        return CGPoint(x: g.x, y: h - g.y)
    }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            self?.handle(event)
            return event   // 不拦截：点击、双击、右键、拖文件、滚动全部照常
        }
        startSafetyTimer()
        MarqueeProbe.register(self, window: tab?.owner?.windowController?.window)
    }

    /// 自检入口：直接走真实的事件处理路径（绕过 NSEvent 的投递），
    /// 这样窗口归属判断、区域判断、坐标换算、选中替换全都能验到。
    func handleForTest(_ event: NSEvent) { handle(event) }

    /// 兜底：鼠标按键已经松开但状态还没复位时，强制清掉框。
    ///
    /// 为什么需要：抬起事件不保证一定送到（鼠标在窗口外松开、事件被别的视图吃掉、
    /// 目录刷新导致 itemFrames 短暂为空等），一旦漏掉，界面上就会一直挂着一个框。
    /// 用户实际遇到过"框选后留着个蓝色矩形"。
    private var safetyTimer: Timer?

    private func startSafetyTimer() {
        guard safetyTimer == nil else { return }
        let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            // 没有框在画就不用管
            guard self.rect != nil || self.dragging else { return }
            // 鼠标左键已经全部松开 → 说明抬起事件丢了，强制复位
            if NSEvent.pressedMouseButtons & 1 == 0 {
                self.dragging = false
                self.rect = nil
            }
        }
        RunLoop.main.add(t, forMode: .common)
        safetyTimer = t
    }

    // MARK: - 测试专用（不参与正常运行）

    enum TestEvent { case down, dragged, up }

    /// 直接驱动框选状态机（绕过 NSEvent，供自检使用）
    func simulateForTest(_ kind: TestEvent, at p: CGPoint) {
        switch kind {
        case .down:
            rect = nil
            dragging = false
            guard let area = contentArea, area.contains(p) else { return }
            guard !isOnItem(p) else { return }
            dragging = true
            start = p
            base = tab?.selectedURLs ?? []
        case .dragged:
            guard dragging else { return }
            let r = CGRect(x: min(start.x, p.x), y: min(start.y, p.y),
                           width: abs(p.x - start.x), height: abs(p.y - start.y))
            var chosen = additive ? base : Set<URL>()
            for (url, frame) in itemFrames where frame.intersects(r) { chosen.insert(url) }
            tab?.selectedURLs = chosen
            rect = r.offsetBy(dx: -viewOrigin.x, dy: -viewOrigin.y)
        case .up:
            dragging = false
            rect = nil
        }
    }

    /// 触发兜底清理（模拟定时器发现鼠标已松开）
    func forceCleanupForTest() {
        dragging = false
        rect = nil
    }

    func uninstall() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        safetyTimer?.invalidate()
        safetyTimer = nil
        dragging = false
        rect = nil
    }

    private func handle(_ e: NSEvent) {
        // ⚠️ 抬起必须**无条件**先把状态清干净，不能放在任何 guard 后面。
        //
        // 曾经的 bug：下面那句 `guard ... !itemFrames.isEmpty else { return }` 在
        // 某些时机（目录刷新、itemFrames 短暂为空）会把抬起事件整个吞掉，
        // 于是 `rect` 残留下来 —— 界面上就一直挂着一个框（用户看到"框选后留着个矩形"）。
        if e.type == .leftMouseUp {
            dragging = false
            rect = nil
            return
        }

        guard let tab = tab, !itemFrames.isEmpty else { return }
        // 只处理"自己所在窗口"的事件。多窗口下其它窗口的控制器必须完全忽略。
        //
        // 直接比较窗口对象本身（NSWindow 是引用类型，`===` 判同一实例），
        // **不要**比较 frame 坐标：窗口刚被移动/缩放时 frame 可能还停在旧值，
        // 会导致归属判断出错（实测看到过 -160、506,0 这类过期坐标）。
        guard let myWindow = tab.owner?.windowController?.window,
              let eventWindow = e.window,
              myWindow === eventWindow else { return }
        let p = globalPoint(fromWindow: e.locationInWindow, in: eventWindow)

        switch e.type {
        case .leftMouseDown:
            rect = nil
            dragging = false
            // 起点必须在文件区内（排除预览栏 / 分隔手柄 / 侧边栏 / 工具栏）
            guard let area = contentArea, area.contains(p) else { return }
            // 起点在文本框里（重命名输入框 / 地址栏 / 搜索框）= 用户要选文字，不框选。
            // 列表模式下重命名框前面没有拖拽登记，只靠 `isOnItem` 兜不住：
            // 那时会一边选文字一边冒出一个框选矩形，还会把选中项改掉。
            guard !DragTrigger.shared.isTextInputPoint(e.locationInWindow, in: eventWindow) else { return }
            // 起点压在图标/文件名上 = 用户想拖这个是文件，不框选
            guard !isOnItem(p) else { return }
            dragging = true
            start = p
            base = tab.selectedURLs
            additive = e.modifierFlags.contains(.shift)

        case .leftMouseDragged:
            guard dragging else { return }
            let r = CGRect(x: min(start.x, p.x), y: min(start.y, p.y),
                           width: abs(p.x - start.x), height: abs(p.y - start.y))
            var chosen = additive ? base : Set<URL>()
            for (url, frame) in itemFrames where frame.intersects(r) { chosen.insert(url) }
            tab.selectedURLs = chosen
            // 视觉框：换算成视图本地坐标（都是左上原点，直接减原点）
            rect = r.offsetBy(dx: -viewOrigin.x, dy: -viewOrigin.y)

        case .leftMouseUp:
            // 无论之前是什么状态，抬起都要清掉，避免状态残留：
            // 残留的 dragging=true 会让"下一次不相干的拖动"（比如拖分隔手柄）
            // 走进框选分支，把文件区里的选中项替换成矩形盖到的图标。
            dragging = false
            rect = nil

        default:
            break
        }
    }
}

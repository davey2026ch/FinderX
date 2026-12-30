import AppKit
import SwiftUI

// MARK: - 文件点击（单选 / ⌘ 复选 / ⇧ 连选 / 双击打开 / 单击已选项重命名）
//
// 为什么不用 SwiftUI 的 onTapGesture：
// 1. 实测（以及用户反馈）按住 ⌘ / ⇧ 点击时 SwiftUI 点击手势不保证触发，多选时好时坏；
// 2. 旧实现在手势回调里读 `NSEvent.modifierFlags`（全局"当前"按键状态），
//    手势回调是延后执行的，用户松手快一点就读成"没按修饰键"，于是变成单选；
// 3. 监听 AppKit 鼠标事件可以直接拿到事件自带的 `event.modifierFlags`，
//    和 DragTrigger / MarqueeController 一样走本地监听，行为确定、也能在自检里合成事件验证。
//
// 职责边界：
// - 只负责"左键点击文件项"（图标 + 文件名、列表整行）；
// - 空白处点击（取消选中 / 框选）仍由各视图原有的逻辑处理；
// - 右键菜单、拖拽仍走原来的通道，互不干扰。
final class ItemClickController {
    static let shared = ItemClickController()

    struct Region {
        weak var owner: NSView?
        var url: () -> URL?
        var tab: () -> FolderTab?
    }

    /// 单击已选项进入重命名前的等待时间：要短于双击间隔，双击第二下会取消它
    static let renameDelay: TimeInterval = 0.28

    private var regions: [Region] = []
    private var monitor: Any?
    private var pendingRename: DispatchWorkItem?
    /// 按下时记住的信息：抬起时如果没拖动，再决定"收起多选 / 重命名"
    private struct Press {
        let window: NSWindow
        let url: URL
        weak var tab: FolderTab?
        let point: NSPoint
        /// 按下的位置本来就是"已选中集合里的某一项"（多选状态下按住它准备拖走）
        let wasInSelection: Bool
    }
    private var press: Press?

    private init() {}

    // MARK: 登记

    func add(owner: NSView, url: @escaping () -> URL?, tab: @escaping () -> FolderTab?) {
        prune()
        if let idx = regions.firstIndex(where: { $0.owner === owner }) {
            regions[idx].url = url
            regions[idx].tab = tab
        } else {
            regions.append(Region(owner: owner, url: url, tab: tab))
        }
        if regions.count > 2000 { regions.removeFirst(regions.count - 1000) }
        install()
    }

    func remove(owner: NSView) {
        regions.removeAll { $0.owner == nil || $0.owner === owner }
    }

    private func prune() {
        regions.removeAll { r in
            guard let v = r.owner else { return true }
            return v.window == nil
        }
    }

    private func region(at p: NSPoint, in win: NSWindow) -> Region? {
        for r in regions.reversed() {
            guard let v = r.owner, v.window === win, !v.isHiddenOrHasHiddenAncestor else { continue }
            let rect = v.convert(v.bounds, to: nil)   // 窗口坐标（左下原点），现算不会过期
            guard rect.width > 1, rect.height > 1, rect.contains(p) else { continue }
            return r
        }
        return nil
    }

    private func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]
        ) { [weak self] e in
            self?.handle(e)
            return e
        }
    }

    // MARK: 事件处理

    func cancelPendingRename() {
        pendingRename?.cancel()
        pendingRename = nil
    }

    private func handle(_ e: NSEvent) {
        if e.type == .rightMouseDown {
            // 右键弹菜单前，不要过一会儿突然冒出重命名输入框
            cancelPendingRename()
            press = nil
            return
        }
        guard let win = e.window else { return }
        let p = e.locationInWindow

        switch e.type {
        case .leftMouseDown:
            cancelPendingRename()
            press = nil
            // 在文本框（重命名框 / 地址栏 / 搜索框）里点击 = 选文字，不选中文件
            guard !DragTrigger.shared.isTextInputPoint(p, in: win) else { return }
            prune()
            guard let r = region(at: p, in: win),
                  let url = r.url(), let tab = r.tab() else { return }
            // 只处理当前这个窗口里正在显示的标签页
            if let ownerWin = tab.owner?.windowController?.window, ownerWin !== win { return }
            if let owner = tab.owner, owner.selectedTabID != tab.id { return }

            AppDelegate.pullFocusToFiles(isEditingPath: tab.isEditingPath, renaming: tab.renamingURL != nil)

            if e.clickCount >= 2 {
                // 双击 = 打开（第一下已经选中了它）
                if let item = tab.items.first(where: { $0.url == url }) {
                    RowActions.open(item, tab: tab)
                }
                return
            }

            let flags = e.modifierFlags
            if flags.contains(.command) {
                // ⌘ + 点击：逐个增减，锚点跟着走
                tab.clickSelect(url, command: true)
                return
            }
            if flags.contains(.shift) {
                // ⇧ + 点击：从锚点连选到这一项
                tab.shiftSelect(to: url)
                return
            }

            // 普通单击：
            // - 点的是"没选中"的项 → 立刻只选中它（接着拖动也能直接拖走这一项）
            // - 点的是"已选中（可能多选）"的项 → 按下时**先保持整组选中**，
            //   这样框选一批之后按住其中一项往别处拖，才能整组一起走；
            //   如果最后只是点一下没拖动，抬起时再收成单选（见 leftMouseUp）。
            let wasInSelection = tab.selectedURLs.contains(url)
            if !wasInSelection {
                tab.clickSelect(url, command: false)
                press = Press(window: win, url: url, tab: tab, point: p, wasInSelection: false)
            } else {
                press = Press(window: win, url: url, tab: tab, point: p, wasInSelection: true)
                // 只有"本来就只选中这一项"时，单击才进入重命名（给双击留出时间）
                if tab.selectedURLs == [url] { scheduleRename(for: url, tab: tab) }
            }

        case .leftMouseDragged:
            guard let p0 = press, p0.window === win else { return }
            if hypot(p.x - p0.point.x, p.y - p0.point.y) >= 4 {
                // 开始拖动文件了：取消重命名，也不要再在抬起时把多选收成单选
                cancelPendingRename()
                press = nil
            }

        case .leftMouseUp:
            // 没有拖动就抬起了：多选状态下单击其中一项 → 收成只选这一项（访达行为）
            if let p0 = press, p0.wasInSelection, let tab = p0.tab,
               tab.selectedURLs.contains(p0.url), tab.selectedURLs != [p0.url] {
                tab.clickSelect(p0.url, command: false)
            }
            press = nil

        default:
            break
        }
    }

    private func scheduleRename(for url: URL, tab: FolderTab) {
        cancelPendingRename()
        // 网络位置里的项（服务器 / 挂载点）不能重命名
        guard !NetworkView.applies(to: tab.listingURL) else { return }
        let name = tab.items.first(where: { $0.url == url })?.name ?? url.lastPathComponent
        let work = DispatchWorkItem { [weak self, weak tab] in
            guard let self = self, let tab = tab else { return }
            guard tab.selectedURLs == [url], tab.renamingURL == nil else { return }
            if let owner = tab.owner, owner.selectedTabID != tab.id { return }
            tab.renameDraft = name
            tab.renamingURL = url
            self.pendingRename = nil
        }
        pendingRename = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.renameDelay, execute: work)
    }

    // MARK: 自检入口

    func handleForTest(_ e: NSEvent) { handle(e) }
    func resetForTest() {
        regions.removeAll()
        cancelPendingRename()
        press = nil
    }
    var regionCountForTest: Int { regions.count }
    var hasPendingRenameForTest: Bool { pendingRename != nil }
}

// MARK: - 上报「可点击区域」的透明视图

struct ItemClickRegion: NSViewRepresentable {
    let url: URL
    let tab: FolderTab

    func makeNSView(context: Context) -> ClickRegionNSView {
        let v = ClickRegionNSView()
        v.url = url
        v.tab = tab
        return v
    }

    func updateNSView(_ nsView: ClickRegionNSView, context: Context) {
        nsView.url = url
        nsView.tab = tab
        nsView.register()
    }
}

final class ClickRegionNSView: NSView {
    var url: URL?
    weak var tab: FolderTab?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 不拦截任何点击，只负责登记几何（与 DragSourceNSView 同一套做法）
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        register()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            ItemClickController.shared.remove(owner: self)
        } else {
            register()
        }
    }

    deinit {
        ItemClickController.shared.remove(owner: self)
    }

    func register() {
        guard window != nil, bounds.width > 1, bounds.height > 1 else {
            ItemClickController.shared.remove(owner: self)
            return
        }
        ItemClickController.shared.add(owner: self,
                                      url: { [weak self] in self?.url },
                                      tab: { [weak self] in self?.tab })
    }
}

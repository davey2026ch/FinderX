import AppKit
import Combine
import SwiftUI

// MARK: - 窗口控制器

final class FolderWindowController: NSWindowController, NSWindowDelegate {
    let state: TabState

    /// 默认一行放几个图标（用户要求：启动后一行正好 10 个）
    static let defaultColumns = 10
    /// 窗口最小尺寸（和 window.minSize 保持一致）
    static let minWindowWidth: CGFloat = 860

    /// 预览栏在该窗口里最宽能到多少：给内容区留出至少 240pt。
    /// 拖动上限（`PreviewResizeHandle`）和"配置里存着旧的大值"都用这一个口径。
    static func maxPreviewWidth(windowWidth: CGFloat, showSidebar: Bool) -> CGFloat {
        max(220, windowWidth - (showSidebar ? 211 : 0) - 7 - 240)
    }

    /// 把配置里的预览宽度夹到当前窗口允许的范围内。
    /// （以前上限是写死的 700pt，现在放开，但窗口变窄时旧的大值会把内容区挤成 0。）
    private func clampPreviewWidth() {
        guard let win = window, let content = win.contentView else { return }
        let maxW = Self.maxPreviewWidth(windowWidth: content.bounds.width,
                                        showSidebar: state.showSidebar)
        if AppState.shared.previewWidth > maxW {
            AppState.shared.previewWidth = maxW
        }
    }

    /// 一行放 `columns` 个图标所需的窗口宽度。
    ///
    /// 必须和 `IconsView.cols` 的算法一致，否则算出来的宽度会差一列：
    ///   `cols = floor((内容区宽度 - 26) / cellWidth)`
    ///   `cellWidth = max(104, iconSize + 24)`
    ///   26 = 左边距 10 + 右边距 16
    /// 再按三栏的固定开销补上：左侧导航栏 210 + 分隔线 1；
    /// 右侧预览栏 = 拖动手柄 7 + 预览宽度；预览收起时是分隔线 1 + 展开按钮条 26。
    static func widthForColumns(_ columns: Int, iconSize: CGFloat,
                                showSidebar: Bool, showPreview: Bool,
                                previewWidth: CGFloat) -> CGFloat {
        let cell = max(104, iconSize + 24)
        // +4 是余量：宽度刚好卡在边界上时，取整/字体度量的一点点误差就会把第 10 个挤到下一行
        var w = CGFloat(columns) * cell + 26 + 4
        if showSidebar { w += 210 + 1 }
        if showPreview { w += 7 + previewWidth } else { w += 1 + 26 }
        return w
    }

    init(paths: [URL], selectedIndex: Int) {
        let modeRaw = Prefs.shared.string("viewMode") ?? ""
        let initialMode = ViewMode(rawValue: modeRaw) ?? .icons
        let tabs = paths.map { FolderTab(directory: $0, viewMode: initialMode) }
        self.state = TabState(tabs: tabs, selectedIndex: selectedIndex)

        // 初始尺寸：宽度按「一行 10 个图标」算，再限制在屏幕可用区域内
        // （屏幕不够宽时不硬撑，用户仍可自己拖动调整宽高）
        let vis = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let wantedWidth = Self.widthForColumns(Self.defaultColumns,
                                               iconSize: state.iconSize,
                                               showSidebar: state.showSidebar,
                                               showPreview: state.showPreview,
                                               previewWidth: AppState.shared.previewWidth)
        let initialW = min(max(Self.minWindowWidth, wantedWidth), vis.width - 12)
        let initialH = min(max(600, vis.height * 0.80), 900)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: initialW, height: initialH),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "FinderX"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 860, height: 520)
        window.backgroundColor = Theme.winBg
        window.appearance = nil

        super.init(window: window)
        state.windowController = self
        window.delegate = self
        // 登记到全局表：文件在别的窗口被移走时，本窗口的标签页也要能跟着刷新
        state.registerLive()

        attachContent(to: window)

        restoreFrame()
        // 窗口尺寸定了之后再夹一次预览宽度（配置里可能存着旧的大值）
        clampPreviewWidth()
        updateTitle()
        observeTabs()

        // 红绿灯与标签图标垂直对齐。
        // 需要等窗口真正显示、按钮就位后再调，否则标准窗口按钮可能还没创建。
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.alignTrafficLights()
            // 窗口还没完成布局时按钮位置会被系统重置，稍后再对一次
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.alignTrafficLights()
            }
        }


    }

    convenience init(detachedTab: FolderTab) {
        self.init(paths: [detachedTab.currentDirectory], selectedIndex: 0)
        remembersFrame = false
        // 用真正的原标签替换（保留历史、视图设置）
        detachedTab.owner = state
        state.tabs = [detachedTab]
        state.selectedTabID = detachedTab.id
        // 重建视图以绑定新标签
        if let win = window {
            attachContent(to: win)
            alignTrafficLights()
            // 窗口尺寸/全屏变化后系统可能重置按钮位置，再对一次
            DispatchQueue.main.async { [weak self] in self?.alignTrafficLights() }
        }
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 把 SwiftUI 根视图挂到窗口内容区。
    ///
    /// 注意：**不要**直接写 `window.contentView = hosting`。
    /// 那样会替换掉系统为 `.fullSizeContentView` 准备的容器，
    /// 标题栏就不再"透明延伸"，标签栏会被挤到红绿灯下面一行去
    /// （表现为「标签和红绿灯不在同一行」）。
    /// 正确做法是往现有 contentView 里加子视图。
    private func attachContent(to win: NSWindow) {
        guard let container = win.contentView else { return }
        container.subviews.forEach { $0.removeFromSuperview() }

        // 窗口级拖放接收（兜底）：
        // SwiftUI 的 .onDrop 会丢弃自定义拖拽类型，而 SwiftUI 内部的 AppKit 视图
        // 也不一定让拖拽冒泡出来。直接在 contentView 上注册，
        // 只要 SwiftUI 那边没接住，就会落在这里。
        WindowDropHost.attach(to: container, state: state)

        // RootView 已经自己安排了标题栏那一行（标签栏），
        // 必须忽略安全区，否则 SwiftUI 会把内容推到标题栏下方，
        // 标签就会掉到红绿灯下一行去。
        let hosting = NSHostingView(rootView: RootView(state: state))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.wantsLayer = true
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    /// 把系统红绿灯往下移，与标签栏内容垂直居中。
    ///
    /// 系统默认把红绿灯贴在窗口顶部（约 y=4），而我们的标签栏是 48pt 高、
    /// 内容居中，两者差约 12pt，看起来"红绿灯偏高、和标签不对齐"。
    /// 这里直接调整三个按钮的 frame —— 系统允许改 position。
    /// 红绿灯下移，使圆点与标签页里的蓝色文件夹图标垂直居中。
    ///
    /// 做法是**试探校正**：先往一个方向挪 1pt，量一下圆点（按钮中心）是否朝目标靠近，
    /// 以此确定坐标系方向，再按实际偏差一次挪到位。
    /// 不猜 `isFlipped` —— 之前猜错过两次，把按钮顶到窗口外。
    func alignTrafficLights() {
        guard let win = window,
              let close = win.standardWindowButton(.closeButton),
              let mini = win.standardWindowButton(.miniaturizeButton),
              let zoom = win.standardWindowButton(.zoomButton) else { return }

        let buttons = [close, mini, zoom]
        // 目标：蓝文件夹图标中心在窗口顶下 24.5pt（实测）。
        // 实测发现红绿灯**圆点中心**与按钮 frame 中心基本一致，
        // 不需要额外偏移 —— 之前加 9 反而把圆点推低了 8pt。
        let wanted: CGFloat = 24.5

        func currentInset() -> CGFloat {
            let r = close.convert(close.bounds, to: nil)
            return win.frame.height - r.midY
        }
        func nudge(_ dy: CGFloat) {
            for b in buttons {
                var f = b.frame
                f.origin.y += dy
                b.frame = f
            }
        }

        let before = currentInset()
        if abs(before - wanted) < 0.5 { return }

        // 试探：+1 看方向
        nudge(1)
        let afterPlus = currentInset()
        let sign: CGFloat = (afterPlus > before) ? 1 : -1   // 哪个方向让 inset 增大
        nudge(-1)                                            // 还原

        // 现在已知：nudge(sign * d) 让 inset 增加 d
        let need = wanted - before            // 需要增加的 inset
        nudge(sign * need)
    }

    func show() {
        // ⚠️ 不要用 `NSApp.activate(ignoringOtherApps: true)`。
        // 它会把整个应用**强行提到所有其它软件前面**，而且每次 show() 都做一次 ——
        // 开了多个 FinderX 窗口后，用户切到别的软件，一有窗口显示/重建就又被顶回最前，
        // 感觉像"FinderX 始终置顶，影响其它软件操作"（用户反馈过）。
        //
        // 正确做法：窗口只是"排到本应用窗口的最前面"；
        // 只有在应用本来就已经是当前活跃应用时，才把窗口设成主窗口。
        // 这样不会把用户正在用的别的软件挤下去。
        window?.orderFront(nil)
        if NSApp.isActive {
            window?.makeKey()
        }
    }

    func windowControllerClose() {
        close()
        AppDelegate.shared?.windowDidClose(self)
    }

    // MARK: - 标题

    private var titleObserver: AnyCancellable?
    private var extraObservers: [AnyCancellable] = []

    private func observeTabs() {
        titleObserver = state.$selectedTabID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateTitle() }
        extraObservers.append(state.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateTitle() }
        })
    }

    private func updateTitle() {
        guard let tab = state.selectedTab else {
            window?.title = "FinderX"
            window?.representedURL = nil
            return
        }
        window?.title = tab.title
        window?.representedURL = tab.currentDirectory
        window?.subtitle = PathUtil.prettyPath(tab.currentDirectory)
    }

    // MARK: - 主动作

    func newFolderAction() {
        guard let tab = state.selectedTab else { return }
        guard let url = FileActions.newFolder(in: tab.listingURL) else { return }
        tab.reload(force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            tab.selectedURLs = [url]
        }
    }

    func openSelection(useDefaultApp: Bool) {
        guard let tab = state.selectedTab else { return }
        let sel = tab.selectedItems
        if sel.count == 1 {
            tab.open(sel[0], useDefaultApp: useDefaultApp)
        } else if sel.count > 1 {
            sel.forEach { NSWorkspace.shared.open($0.url) }
        }
    }

    func beginEditingPath() {
        guard let tab = state.selectedTab else { return }
        tab.beginEditingPath()
    }

    func copyPathAction() {
        guard let tab = state.selectedTab else { return }
        // 菜单里的「拷贝路径」（⌘⇧C）跟右键菜单保持一致：带英文双引号
        if tab.selectedURLs.isEmpty {
            FileActions.copyPath([tab.listingURL], quoted: true)
        } else {
            FileActions.copyPath(Array(tab.selectedURLs), quoted: true)
        }
    }

    func copyNameAction() {
        guard let tab = state.selectedTab else { return }
        let names = tab.selectedItems.map { $0.name }
        let s = (names.isEmpty ? [tab.listingURL.lastPathComponent] : names).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    // MARK: - 窗口尺寸记忆

    /// 只有「主窗口」记尺寸；拖出来的新窗口按屏幕居中摆放
    var remembersFrame = true

    private func restoreFrame() {
        guard let win = window, remembersFrame else { return }
        let key = "mainWindowFrame"
        let str = Prefs.shared.string(key) ?? ""
        if !str.isEmpty {
            var frame = NSRectFromString(str)
            if frame.width > 200 && frame.height > 200 {
                let vis = NSScreen.main?.visibleFrame ?? frame
                // 一次性迁移：老版本默认宽度是 860 / 屏幕 72%，一行放不下 10 个图标。
                // 这里只**自动放宽一次**，之后再启动就完全尊重用户拖出来的尺寸
                // （否则用户每次手调都会被改回去）。
                let migrateKey = "frameWidenedFor10Columns.v1"
                if !Prefs.shared.bool(migrateKey) {
                    Prefs.shared.set(true, forKey: migrateKey)
                    let target = Self.widthForColumns(Self.defaultColumns,
                                                      iconSize: state.iconSize,
                                                      showSidebar: state.showSidebar,
                                                      showPreview: state.showPreview,
                                                      previewWidth: AppState.shared.previewWidth)
                    let capped = min(max(Self.minWindowWidth, target), vis.width - 12)
                    if frame.width < capped {
                        frame.size.width = capped
                        frame.origin.x = min(frame.origin.x, vis.maxX - frame.width - 8)
                    }
                }
                // 保证在屏幕内
                if let screen = NSScreen.main {
                    let v = screen.visibleFrame
                    frame.origin.x = min(max(frame.origin.x, v.minX), v.maxX - 200)
                    frame.origin.y = min(max(frame.origin.y, v.minY), v.maxY - 150)
                }
                win.setFrame(frame, display: false)
            }
        }
    }

    // 系统在窗口显示 / 缩放后可能把红绿灯按钮位置重置回默认位置。
    // 只靠 init 里那两次对齐不够稳（用户截图就出现过红绿灯明显偏高），
    // 这里在窗口成为主窗口、尺寸变化后再兜底对齐。
    func windowDidBecomeKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.alignTrafficLights() }
    }

    func windowDidResize(_ notification: Notification) {
        clampPreviewWidth()
        DispatchQueue.main.async { [weak self] in self?.alignTrafficLights() }
    }

    func windowWillClose(_ notification: Notification) {
        if remembersFrame, let win = window, win.frame.width > 200 {
            Prefs.shared.set(NSStringFromRect(win.frame), forKey: "mainWindowFrame")
        }
        AppDelegate.shared?.windowDidClose(self)
    }
}

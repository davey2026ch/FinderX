import AppKit
import Combine
import Foundation

// MARK: - 每个窗口的标签集合

final class TabState: ObservableObject {
    @Published var tabs: [FolderTab] = []
    @Published var selectedTabID: UUID?
    /// 是否显示右侧预览栏 / 左侧导航栏。
    ///
    /// 初值**必须**从 `WindowPrefs`（配置文件）读，不能直接写 `= true`：
    /// 写死 true 的话，用户上次关掉预览栏、退出、再打开，界面又会全部展开，
    /// 配置文件虽然写进去了却没人读 —— 这正是之前的行为。
    @Published var showPreview: Bool
    @Published var showSidebar: Bool
    @Published var iconSize: CGFloat = 96
    @Published var searchFocusedToken = 0
    @Published var renamingTabID: UUID?
    @Published var spacePressed = false

    weak var windowController: NSWindowController?

    /// 界面偏好的读写入口（默认是真实配置文件）
    private let prefs: WindowPrefs
    private var prefObservers: [AnyCancellable] = []

    private var pathMemory: [UUID: URL] = [:]
    private var selectionMemory: [UUID: [URL]] = [:]
    private var saveWork: DispatchWorkItem?

    init(tabs: [FolderTab], selectedIndex: Int, prefs: WindowPrefs = .shared) {
        self.prefs = prefs
        self.showPreview = prefs.showPreview
        self.showSidebar = prefs.showSidebar
        self.tabs = tabs
        for t in tabs { t.owner = self }
        self.selectedTabID = tabs.indices.contains(selectedIndex) ? tabs[selectedIndex].id : tabs.first?.id
        observeVisibilityPrefs()
    }

    /// 任何来源改动显示状态（快捷键、工具栏、右键菜单、别的窗口同步）
    /// 都立刻写回配置文件，确保退出前就已经落盘。
    private func observeVisibilityPrefs() {
        $showSidebar.dropFirst().removeDuplicates()
            .sink { [weak self] v in self?.prefs.showSidebar = v }
            .store(in: &prefObservers)
        $showPreview.dropFirst().removeDuplicates()
            .sink { [weak self] v in self?.prefs.showPreview = v }
            .store(in: &prefObservers)
    }

    var selectedTab: FolderTab? {
        guard let id = selectedTabID else { return tabs.first }
        return tabs.first { $0.id == id } ?? tabs.first
    }

    var selectedIndex: Int {
        guard let id = selectedTabID, let i = tabs.firstIndex(where: { $0.id == id }) else { return 0 }
        return i
    }

    // MARK: - 标签操作

    /// 界面上的粘贴入口（⌘V / 右键菜单）：后台搬运 + 进度条 + 完成提示 + 自动刷新。
    /// 同步版本 `performPaste` 保留给自检与旧调用点。
    @discardableResult
    func performPasteInteractive(into dir: URL) -> TransferJob? {
        let isCut = FileActions.hasLivePendingCut() || FileActions.pasteboardIsCut()
        return TransferCenter.shared.startPaste(into: dir, copy: !isCut, owner: self)
    }

    /// 执行粘贴（剪切→移动 / 复制→拷贝），并刷新所有受影响的目录（同步版本）。
    ///
    /// 移动会改变**源目录**内容，所以不能只刷新当前标签页 ——
    /// 否则用户还能看到已经被移走的文件，要手动刷新才消失。
    @discardableResult
    func performPaste(into dir: URL) -> [URL] {
        // 先剔除已经不在磁盘上的待移动路径，再判断是"剪切"还是"复制"
        let isCut = FileActions.hasLivePendingCut() || FileActions.pasteboardIsCut()
        let result = FileActions.paste(into: dir, copy: !isCut)

        // 刷新所有相关标签页（含**其它窗口**的）——
        // 之前只在本窗口 tabs 里找，跨窗口粘贴/剪切后源窗口不刷新，
        // 用户看到的还是旧列表，再点删除就报「文件不存在」。
        // 源目录与目标目录一起传进去，两边的标签页都会被刷新
        // （refreshTabs 内部还会把"父目录"也算作相关）。
        var affected = result.affectedSourceDirs
        affected.insert(dir.standardizedFileURL)
        refreshTabs(around: affected)
        return result.created
    }

    /// 拖放 / 剪切粘贴完成后刷新所有相关标签页。
    ///
    /// 「相关」= 正在显示源目录、源目录的父目录、或目标目录的标签页。
    ///
    /// 关键：**必须跨窗口**。文件从「窗口A的标签1」移动到「窗口B的标签2」后，
    /// 窗口A的标签1如果不刷新，用户看到的还是搬走前的旧列表 ——
    /// 再去点删除就会报「文件不存在」（用户实际遇到过）。
    /// 之前只在 `owner?.tabs` 里找，跨窗口时 owner 是另一个 TabState，漏掉。
    func refreshTabs(around dirs: Set<URL>) {
        guard !dirs.isEmpty else { return }
        // 1) 本窗口内的标签页
        for t in tabs {
            if Self.tabShowsAny(t, dirs: dirs) { t.reload(force: true) }
        }
        // 2) 其它窗口的标签页（通过全局注册表）
        for other in TabState.allLiveStates where other !== self {
            for t in other.tabs where Self.tabShowsAny(t, dirs: dirs) {
                t.reload(force: true)
            }
        }
    }

    /// 某个标签页是否正在显示 dirs 中的目录（或它们的父目录）
    private static func tabShowsAny(_ t: FolderTab, dirs: Set<URL>) -> Bool {
        dirs.contains { d in
            PathUtil.sameDirectory(t.listingURL, d)
            || PathUtil.sameDirectory(t.listingURL, d.deletingLastPathComponent())
        }
    }

    /// 刷新所有窗口里与 dirs 相关的标签页（找不到具体 owner 时用）
    static func refreshEverywhere(around dirs: Set<URL>) {
        guard !dirs.isEmpty else { return }
        for state in allLiveStates {
            for t in state.tabs where tabShowsAny(t, dirs: dirs) {
                t.reload(force: true)
            }
        }
    }

    // MARK: - 全局活跃标签页注册表

    /// 当前存在的所有 TabState（每个窗口一个）。用于跨窗口刷新。
    ///
    /// ⚠️ 不要在视图渲染路径里读或写，只在事件回调/生命周期里增删。
    static var allLiveStates: [TabState] = []

    func registerLive() {
        if !TabState.allLiveStates.contains(where: { $0 === self }) {
            TabState.allLiveStates.append(self)
        }
    }

    func unregisterLive() {
        TabState.allLiveStates.removeAll { $0 === self }
    }

    @discardableResult
    func addTab(at url: URL) -> FolderTab {
        // 未挂载的服务器地址（smb:// 等）不是目录：直接交给系统连接，不开标签页
        if !url.isFileURL {
            RecentsPrivacy.open(url)
            if let cur = selectedTab { return cur }
        }
        let tab = FolderTab(directory: url, viewMode: selectedTab?.viewMode ?? .icons)
        // 新标签页继承当前标签的隐藏文件显示设置，避免行为突变
        if let cur = selectedTab { tab.showHidden = cur.showHidden }
        tab.owner = self
        let idx = min(tabs.count, selectedIndex + 1)
        tabs.insert(tab, at: idx)
        selectedTabID = tab.id
        scheduleSave()
        return tab
    }

    func closeTab(_ id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasSelected = selectedTabID == id
        tabs.remove(at: idx)
        if wasSelected {
            let newIdx = min(idx, tabs.count - 1)
            selectedTabID = tabs.indices.contains(newIdx) ? tabs[newIdx].id : nil
        }
        scheduleSave()
    }

    func closeSelectedTab() {
        guard let id = selectedTabID else { return }
        closeTab(id)
    }

    func selectTab(_ id: UUID) {
        selectedTabID = id
        scheduleSave()
    }

    func selectNextTab() {
        guard tabs.count > 1 else { return }
        let i = (selectedIndex + 1) % tabs.count
        selectedTabID = tabs[i].id
    }

    func selectPrevTab() {
        guard tabs.count > 1 else { return }
        let i = (selectedIndex - 1 + tabs.count) % tabs.count
        selectedTabID = tabs[i].id
    }

    /// 把标签从本窗口摘下（拖出成窗时调用）
    func takeTab(_ id: UUID) -> FolderTab? {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        let tab = tabs[idx]
        tabs.remove(at: idx)
        if selectedTabID == id {
            let newIdx = min(idx, tabs.count - 1)
            selectedTabID = tabs.indices.contains(newIdx) ? tabs[newIdx].id : nil
        }
        scheduleSave()
        return tab
    }

    /// 把标签从本窗口摘下，准备让它变成独立窗口。
    ///
    /// 原窗口只剩这一个标签时，**补一个同目录的新标签** ——
    /// 原窗口保持原样继续显示这个文件夹，被拖走的那个跟着鼠标走，
    /// 于是「按住页签往上 / 往下拖」在任何情况下都会得到两个窗口
    /// （之前只有一个标签时直接不处理，用户怎么拖都没反应）。
    func detachTab(_ id: UUID) -> FolderTab? {
        guard let tab = takeTab(id) else { return nil }
        if tabs.isEmpty {
            let fresh = FolderTab(directory: tab.currentDirectory, viewMode: tab.viewMode)
            fresh.showHidden = tab.showHidden
            fresh.owner = self
            tabs = [fresh]
            selectedTabID = fresh.id
            scheduleSave()
        }
        return tab
    }

    func moveTab(_ id: UUID, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: from)
        let target = max(0, min(tabs.count, index > from ? index - 1 : index))
        tabs.insert(tab, at: target)
        scheduleSave()
    }

    // MARK: - 左侧导航栏 / 右侧预览栏的显示与隐藏
    //
    // 这两个状态是**全局**的：写在配置文件里，所有窗口共用同一份。
    // 所以在一个窗口里切换后，其它已打开的窗口也跟着变，
    // 否则会出现「窗口A隐藏了、窗口B还显示，重启后到底按哪个」的混乱。

    func togglePreview() { setPreviewVisible(!showPreview) }
    func toggleSidebar() { setSidebarVisible(!showSidebar) }

    func setPreviewVisible(_ visible: Bool) {
        guard showPreview != visible else { return }
        showPreview = visible                    // 写入配置文件（见 observeVisibilityPrefs）
        for other in TabState.allLiveStates where other !== self {
            other.showPreview = visible
        }
    }

    func setSidebarVisible(_ visible: Bool) {
        guard showSidebar != visible else { return }
        showSidebar = visible
        for other in TabState.allLiveStates where other !== self {
            other.showSidebar = visible
        }
    }

    // MARK: - 记忆

    func rememberPath(_ url: URL, for id: UUID) { pathMemory[id] = url }
    func rememberSelection(_ urls: [URL], for id: UUID) { selectionMemory[id] = urls }
    func savedSelection(for id: UUID) -> [URL]? { selectionMemory[id] }

    // MARK: - 持久化

    func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    func save() {
        AppState.shared.updateWindowTabs(self)
    }

    func snapshot() -> SavedWindow {
        SavedWindow(tabs: tabs.map { SavedTab(url: $0.currentDirectory) },
                    selectedIndex: selectedIndex)
    }
}

// MARK: - 全局应用状态

struct SavedTab: Codable, Equatable {
    var url: URL
}

struct SavedWindow: Codable, Equatable {
    var tabs: [SavedTab]
    var selectedIndex: Int
}

final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var showSettings = false
    @Published var defaultDirectoryPath: String
    /// 右侧预览栏宽度（可拖动调整，持久化）
    @Published var previewWidth: CGFloat
    private var windows: [SavedWindow] = []

    private let prefs = Prefs.shared
    private var cancellables = Set<AnyCancellable>()

    init() {
        let saved = prefs.string("defaultDirectory") ?? ""
        defaultDirectoryPath = saved.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path : saved

        // 预览栏宽度与「显示/隐藏」状态都走 WindowPrefs（同一份配置文件）
        previewWidth = WindowPrefs.shared.previewWidth
        $previewWidth.sink { w in
            WindowPrefs.shared.previewWidth = w
        }.store(in: &cancellables)

        if let decoded = prefs.decode([SavedWindow].self, forKey: "savedWindows") {
            windows = decoded
        }
    }

    var savedTabs: [SavedTab] {
        windows.first?.tabs ?? []
    }

    var selectedTabIndex: Int {
        windows.first?.selectedIndex ?? 0
    }

    func defaultDirectory() -> URL {
        let url = URL(fileURLWithPath: (defaultDirectoryPath as NSString).expandingTildeInPath)
        return FileManager.default.fileExists(atPath: url.path) ? url : FileManager.default.homeDirectoryForCurrentUser
    }

    func setDefaultDirectory(_ url: URL) {
        defaultDirectoryPath = url.path
        prefs.set(url.path, forKey: "defaultDirectory")
    }

    func updateWindowTabs(_ state: TabState) {
        let snap = state.snapshot()
        windows = [snap]
        scheduleTabsSave()
    }

    private var saveWork: DispatchWorkItem?

    func scheduleTabsSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveTabsNow() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    func saveTabsNow() {
        prefs.encode(windows, forKey: "savedWindows")
    }
}

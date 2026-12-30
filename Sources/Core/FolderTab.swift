import AppKit
import Combine
import Foundation

// MARK: - 视图模式

enum ViewMode: String, Codable {
    case icons, list
}

enum FolderKindFilter: String, CaseIterable {
    case all, folders, files, apps
    var label: String {
        switch self {
        case .all: return "全部"
        case .folders: return "文件夹"
        case .files: return "文件"
        case .apps: return "应用程序"
        }
    }
    var symbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .folders: return "folder"
        case .files: return "doc"
        case .apps: return "app.badge"
        }
    }
}

// MARK: - 单个标签页

final class FolderTab: ObservableObject, Identifiable {
    let id: UUID = UUID()
    /// 当前目录
    @Published private(set) var currentDirectory: URL
    /// 打开的包（如 .app）—— 用于显示「xx 的内容」
    @Published private(set) var openedPackage: URL?
    /// 当前列出的目录（currentDirectory 或 openedPackage）
    @Published private(set) var listingURL: URL {
        didSet { pathRevision &+= 1 }
    }
    @Published private(set) var items: [FileItem] = [] {
        didSet { itemsRevision &+= 1 }
    }
    /// 列表内容版本号：任何对 items 的赋值都会自增，用于复用「过滤 + 排序」结果
    private var itemsRevision = 0
    @Published var selectedURLs: Set<URL> = []
    /// Shift 连选的锚点：第一次点下的那一项。Shift+点另一项时选中两者之间的连续区间。
    @Published var selectionAnchor: URL? = nil
    @Published var isLoading = false
    @Published var searchText: String = ""
    @Published var viewMode: ViewMode = .icons
    @Published var sortKey: SortKey = .name
    @Published var ascending = true
    @Published var kindFilter: FolderKindFilter = .all
    /// 是否显示隐藏文件（.开头的文件与系统标记为隐藏的项）
    /// 持久化到偏好设置，下次启动保持用户的选择
    @Published var showHidden: Bool = Prefs.shared.bool("showHiddenFiles") {
        didSet {
            Prefs.shared.set(showHidden, forKey: "showHiddenFiles")
        }
    }
    /// 正在重命名的文件（nil 表示没有）
    @Published var renamingURL: URL? = nil
    /// 重命名输入框的草稿
    @Published var renameDraft: String = ""

    /// 对当前选中的第一个项目进入重命名
    func beginRenameSelected() {
        // 网络位置里的项要么是虚拟服务器地址，要么是挂载卷挂载点 —— 都不该被重命名
        if NetworkView.applies(to: listingURL) { NSSound.beep(); return }
        guard let u = selectedURLs.first else { NSSound.beep(); return }
        let name = u.lastPathComponent
        renameDraft = name
        renamingURL = u
    }

    /// 提交重命名
    func commitRename() {
        guard let u = renamingURL else { return }
        let newName = renameDraft
        renamingURL = nil
        if let newURL = FileActions.rename(u, to: newName) {
            reload(force: true)
            selectedURLs = [newURL]
        }
    }

    func cancelRename() {
        renamingURL = nil
    }

    /// 按标签筛选（nil 表示不筛选）
    @Published var tagFilter: Int? = nil
    /// 递归搜索结果（输入搜索词时填充）
    @Published private(set) var deepResults: [FileItem] = [] {
        didSet { deepResultsRevision &+= 1 }
    }
    private var deepResultsRevision = 0
    @Published private(set) var isSearchingDeep = false
    private var searchWork: DispatchWorkItem?
    private var search: DeepSearch?
    /// 地址栏内容版本号（目录变化时自增，用于强制刷新地址栏视图）
    @Published private(set) var pathRevision = 0
    /// 地址栏编辑态
    @Published var isEditingPath = false
    @Published var pathDraft = ""
    @Published private(set) var history: [URL] = []
    @Published private(set) var forwardHistory: [URL] = []

    weak var owner: TabState?

    private var watcher: DirectoryWatcher?
    /// 「应用程序」位置要同时盯 /System/Applications（合并进来的那部分）
    private var extraWatcher: DirectoryWatcher?
    /// 网络位置的内容刷新（发现服务器 / 挂载卸载网络卷）
    private var networkObserver: NSObjectProtocol?
    private var generation = 0
    private var didInitialLoad = false

    init(directory: URL, viewMode: ViewMode = .icons) {
        let normalized = PathUtil.normalize(directory)
        self.currentDirectory = normalized
        self.openedPackage = nil
        self.listingURL = normalized
        self.viewMode = viewMode
        load()
        // 网络位置：发现服务器 / 挂载卸载网络卷后，如果当前正停在这里就跟着刷新
        networkObserver = NotificationCenter.default.addObserver(
            forName: .finderxNetworkChanged, object: nil, queue: nil) { [weak self] _ in
                self?.handleNetworkChanged()
            }
        // ⚠️ 必须在这里就开始监听！
        // 之前只有 navigate/goBack/goUp 等导航操作才调 startWatching()，
        // 所以「应用启动后直接显示的那个目录」是**没有任何文件系统监听**的：
        // 文件被别的窗口剪切走 / 被访达移走，界面始终显示旧列表，
        // 用户再去点删除就报「文件不存在」（用户实际遇到过）。
        // 只有手动切换过一次目录，监听才开始工作 —— 表现极随机，很难复现。
        startWatching()
    }

    // MARK: - 派生属性

    var title: String {
        PathUtil.displayName(for: currentDirectory)
    }

    var canGoBack: Bool { !history.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }
    var canGoUp: Bool { currentDirectory.path != "/" || openedPackage != nil }

    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    /// 过滤 + 排序后的显示条目（**带缓存**）。
    ///
    /// 🔴 以前这里是个纯计算属性：每次访问都把整个目录过滤一遍、再用
    /// `localizedStandardCompare` 重新排序。SwiftUI 一次界面刷新会从
    /// IconsView / 状态栏 / ContentPanel 等处调用它几十次 —— 实测 440 项的目录里，
    /// 仅"点选一个文件"就要在主线程上重复排序到卡 150~280ms，
    /// 首次进入目录更是要 1 秒多才画完（用户反馈"进目录卡、点文件预览出来慢"）。
    /// 现在只要影响结果的输入没变，就直接返回缓存结果。
    private struct DisplaySignature: Equatable {
        var itemsRevision: Int
        var showHidden: Bool
        var kindFilter: FolderKindFilter
        var tagFilter: Int?
        var searchText: String
        var sortKey: SortKey
        var ascending: Bool
        var deepResultsRevision: Int
        var isSearchingDeep: Bool
    }
    private var displayedCache: [FileItem] = []
    private var displayedSignature: DisplaySignature?
    /// 真正执行「过滤 + 排序」的次数（自检用，确认重复访问命中缓存）
    private(set) var displayedComputeCount = 0

    var displayed: [FileItem] {
        let sig = DisplaySignature(itemsRevision: itemsRevision,
                                   showHidden: showHidden,
                                   kindFilter: kindFilter,
                                   tagFilter: tagFilter,
                                   searchText: searchText,
                                   sortKey: sortKey,
                                   ascending: ascending,
                                   deepResultsRevision: deepResultsRevision,
                                   isSearchingDeep: isSearchingDeep)
        if sig == displayedSignature { return displayedCache }
        displayedComputeCount += 1
        let result = computeDisplayed()
        displayedCache = result
        displayedSignature = sig
        return result
    }

    private func computeDisplayed() -> [FileItem] {
        var list = items
        if !showHidden {
            list = list.filter { !$0.isHidden && !($0.name.hasPrefix(".") && $0.name.count > 1) }
        }
        switch kindFilter {
        case .all: break
        case .folders: list = list.filter { $0.isFolderLike }
        case .files: list = list.filter { !$0.isFolderLike && !$0.isApplication }
        case .apps: list = list.filter { $0.isApplication }
        }
        if let tf = tagFilter {
            list = list.filter { $0.tagColors.contains(tf) }
        }
        let q = searchText.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            // 有递归结果就用递归结果（可搜到子文件夹里的文件与程序）
            if !deepResults.isEmpty || isSearchingDeep {
                list = deepResults
            } else {
                list = list.filter { $0.name.localizedCaseInsensitiveContains(q) }
            }
        }
        return sortItems(list, key: sortKey, ascending: ascending)
    }

    var selectedItems: [FileItem] {
        let all = items
        return all.filter { selectedURLs.contains($0.url) }
    }

    var primarySelection: FileItem? {
        guard let first = selectedURLs.first else { return nil }
        return items.first { $0.url == first }
    }

    // MARK: - 加载

    private func load() {
        generation += 1
        let gen = generation
        let target = listingURL
        if NetworkView.applies(to: target) { NetworkDiscoveryStore.shared.start() }

        // 首帧同步读取：一次 readdir 很快，同步做可以让界面立刻有内容，
        // 不会出现"切换目录后短暂空白"。
        //
        // 注意：**空目录也必须走这条同步路径**。之前写成 `if !syncList.isEmpty`
        // 才同步，于是"某个文件夹刚被移空"时界面会停留在旧列表上
        // （表现为「剪切粘贴后回到原文件夹，文件还在、还是灰的」）。
        items = FileLoader.quickListHeader(target)
        // 网络列表来自两个主线程上的 store：快照在这里取好，后台线程不再去读它们
        let networkSnapshot = NetworkView.applies(to: target) ? items : nil
        isLoading = false
        restoreSelectionIfFirstLoad()

        // 随后后台补全完整属性（大小、修改时间、种类等），再刷新一次
        BackgroundIO.queue.async { [weak self] in
            let list = networkSnapshot ?? FileLoader.quickList(target)
            DispatchQueue.main.async {
                guard let self = self, self.generation == gen else { return }
                self.items = list
                self.isLoading = false
                self.restoreSelectionIfFirstLoad()
            }
        }
    }

    /// 立即同步读取当前目录（用于首帧，避免出现空白或上一目录的残影）。
    /// 目录读取本身很快（一次 readdir），属性填充也可以同步完成；
    /// 大目录（上万项）时才需要退化成异步，见 load() 的判断。
    func loadSynchronously() {
        items = FileLoader.quickList(listingURL)
        isLoading = false
        debugLoadCount += 1
    }

    private(set) var debugLoadCount = 0

    /// 重新加载当前目录。
    /// - Parameter force: 保留给调用方表达"这是一次显式刷新"，目前与普通重载行为一致。
    func reload(force: Bool = false) {
        _ = force
        load()
    }

    /// 用户按「刷新」时走这里 —— 语义是**把当前目录重新打开一遍**。
    ///
    /// 和 `reload(force:)` 的区别：这个会**清空选中**（还有正在进行的重命名）。
    /// 用户预期很直接：框选了一批文件，按刷新，选中框应该消失、回到刚进目录的样子。
    /// 单纯 reload 会保留选中集合（那是文件操作后刷新该有的行为，不适用于手动刷新）。
    /// 清空选中、过滤之后的「重新打开当前目录」逻辑保持原样
    func refresh() {
        if renamingURL != nil { renamingURL = nil }
        if !selectedURLs.isEmpty { selectedURLs = [] }
        // 「重新打开当前目录」= 把临时的过滤也清掉，回到刚进这个目录的样子
        if !searchText.isEmpty { searchText = "" }
        if tagFilter != nil { tagFilter = nil }
        reload(force: true)
    }

    /// 轻量刷新（文件系统事件触发）
    private func softReload() {
        // 注意：轻量刷新不递增 generation。否则刚刚发起的「切换目录」加载会被
        // 文件系统事件触发的刷新判成过期而丢弃，界面就会停在空白状态。
        let gen = generation
        let target = listingURL
        BackgroundIO.queue.async { [weak self] in
            let list = FileLoader.quickList(target)
            DispatchQueue.main.async {
                guard let self = self, self.generation == gen else { return }
                guard self.listingURL == target else { return }
                self.applySoftList(list)
            }
        }
    }

    /// 把软刷新拿到的列表应用上去（同步执行，便于自检直接验证）
    ///
    /// 单独抽出来的原因：`softReload` 是异步的（后台读盘 + 主线程应用），
    /// 自检里很难可靠等待。这段"应用"逻辑是真正决定界面内容的部分，
    /// 单独抽出来就能直接断言「磁盘变了 → 列表跟着变」。
    func applySoftList(_ list: [FileItem]) {
        let oldSelection = selectedURLs
        items = list
        // 选中集合里已经不存在的项要剔掉，否则状态栏会显示"已选择 N 项"但看不到选中项
        selectedURLs = oldSelection.filter { u in list.contains { $0.url == u } }
        saveSelectionToState()
    }

    /// 主动校正：把当前显示的内容与磁盘对齐一次。
    ///
    /// 用于「不确定文件系统事件是否送达」的场合（例如应用重新激活、
    /// 或刚从一个标签页切到另一个）。同步读盘，只在少量目录上调用。
    func reconcileWithDisk() {
        let target = listingURL
        let list = FileLoader.quickList(target)
        guard listingURL == target else { return }
        // 内容完全一致就不用动，避免无谓重绘
        let oldURLs = Set(items.map { $0.url })
        let newURLs = Set(list.map { $0.url })
        if oldURLs == newURLs { return }
        applySoftList(list)
    }

    /// 当前是否处于"待移动"（剪切未粘贴）状态：用于「粘贴」菜单项是否可用
    var hasPendingCut: Bool { FileActions.hasLivePendingCut() }

    /// 网络位置的内容变化（发现/移除服务器、挂载/卸载网络卷）
    private func handleNetworkChanged() {
        guard NetworkView.applies(to: listingURL) else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleNetworkChanged() }
            return
        }
        let fresh = NetworkView.items()
        if fresh != items { applySoftList(fresh) }
    }

    private func startWatching() {
        watcher?.stop()
        extraWatcher?.stop()
        extraWatcher = nil
        let target = listingURL
        // 网络是虚拟位置（/Network 可能根本不存在），不挂磁盘监听，改由网络变化通知刷新
        if NetworkView.applies(to: target) {
            NetworkDiscoveryStore.shared.start()
            watcher = nil
            return
        }
        let w = DirectoryWatcher(url: target)
        w.onChange = { [weak self] in
            guard let self = self else { return }
            if ProcessInfo.processInfo.environment["FX_DEBUG_WATCH"] != nil {
                NSLog("[FXWATCH] change -> %@ (listURL=%@)", target.path, self.listingURL.path)
            }
            self.softReload()
        }
        w.start()
        watcher = w
        // 「应用程序」显示的是 /Applications + /System/Applications 的合并结果，
        // 系统目录里装了 / 删了 App 也要刷新，否则列表一直停在旧内容上。
        if ApplicationsView.applies(to: target) {
            let w2 = DirectoryWatcher(url: ApplicationsView.system)
            w2.onChange = { [weak self] in self?.softReload() }
            w2.start()
            extraWatcher = w2
        }
        if ProcessInfo.processInfo.environment["FX_DEBUG_WATCH"] != nil {
            NSLog("[FXWATCH] start watching %@", target.path)
        }
    }

    // MARK: - 导航

    /// 导航后把键盘焦点从任何文本框挪回内容区。
    ///
    /// 焦点留在搜索框 / 地址栏时，之后按 ⌘V / ⌘X 会被当成文本操作而不处理文件
    /// （表现为「粘贴没反应，回去一看文件还是灰的、没被剪走」）。
    private func resignTextFocus() {
        guard let win = owner?.windowController?.window else { return }
        if AppDelegate.isEditingText(win) {
            win.makeFirstResponder(nil)
        }
    }

    func navigate(to url: URL, recordHistory: Bool = true, openPackages: Bool = false) {
        let target = PathUtil.normalize(url)
        if openPackages && PathUtil.isBrowsablePackage(target) {
            openPackage(target)
            return
        }
        guard target != listingURL || openedPackage != nil else {
            searchText = ""
            reload(force: true)
            return
        }
        if recordHistory {
            history.append(listingURL)
            if history.count > 60 { history.removeFirst(history.count - 60) }
            forwardHistory.removeAll()
        }
        currentDirectory = target
        openedPackage = nil
        listingURL = target
        searchText = ""
        selectedURLs = []
        isEditingPath = false
        load()
        startWatching()
        resignTextFocus()

        if let state = owner {
            state.rememberPath(target, for: id)
        }
    }

    func openPackage(_ url: URL) {
        if listingURL != url {
            history.append(listingURL)
            forwardHistory.removeAll()
        }
        openedPackage = url
        listingURL = url
        currentDirectory = url
        searchText = ""
        selectedURLs = []
        isEditingPath = false
        load()
        startWatching()
    }

    func goBack() {
        guard let prev = history.popLast() else { return }
        forwardHistory.append(listingURL)
        let target = prev
        openedPackage = nil
        currentDirectory = target
        listingURL = target
        searchText = ""
        selectedURLs = []
        load()
        startWatching()
        resignTextFocus()
        owner?.rememberPath(target, for: id)
    }

    func goForward() {
        guard let next = forwardHistory.popLast() else { return }
        history.append(listingURL)
        openedPackage = nil
        currentDirectory = next
        listingURL = next
        searchText = ""
        selectedURLs = []
        load()
        startWatching()
        resignTextFocus()
        owner?.rememberPath(next, for: id)
    }

    func goUp() {
        if openedPackage != nil {
            let pkg = openedPackage!
            let parent = pkg.deletingLastPathComponent()
            openedPackage = nil
            currentDirectory = parent
            listingURL = parent
            load()
            startWatching()
            resignTextFocus()
            owner?.rememberPath(parent, for: id)
            return
        }
        guard listingURL.path != "/" else { return }
        navigate(to: listingURL.deletingLastPathComponent())
    }

    func parentForToolbar() -> URL? {
        if openedPackage != nil { return openedPackage?.deletingLastPathComponent() }
        if listingURL.path == "/" { return nil }
        return listingURL.deletingLastPathComponent()
    }

    /// 双击 / 回车时该做什么（纯判断，方便自检，不产生副作用）
    ///
    /// 与访达一致：
    /// - `.app` 一律**运行程序**（不是钻进去看包内容 —— 那要用右键「显示包内容」）
    /// - 其它包（.bundle / .framework / .xcodeproj / .rtfd）双击仍是进入查看
    /// - 普通文件夹进入；普通文件用默认应用打开
    enum OpenAction {
        case launch          // 运行 / 交给默认应用
        case browsePackage   // 进入包内部查看
        case navigate        // 进入文件夹
        case openFile        // 用本应用的方式打开文件（当前等同 launch）
    }

    static func openAction(for item: FileItem, useDefaultApp: Bool) -> OpenAction {
        // 网络位置里未挂载的服务器（smb:// 等）：双击 = 交给系统连接
        if item.isNetworkServer { return .launch }
        let ext = item.url.pathExtension.lowercased()
        // 应用：双击就是运行
        if item.isApplication || ext == "app" { return .launch }
        if item.isDirectory {
            if item.isPackage {
                // 其它类型的"包"双击是查看内容（访达也是这样）
                return useDefaultApp ? .launch : .browsePackage
            }
            return .navigate
        }
        if item.isPackagesOrApp {
            return useDefaultApp ? .launch : .browsePackage
        }
        return useDefaultApp ? .launch : .openFile
    }

    /// 进入选中的文件夹，或打开文件
    func open(_ item: FileItem, useDefaultApp: Bool = false) {
        switch Self.openAction(for: item, useDefaultApp: useDefaultApp) {
        case .launch:
            NSWorkspace.shared.open(item.url)
        case .browsePackage:
            openPackage(item.url)
        case .navigate:
            navigate(to: item.url)
        case .openFile:
            // 压缩包：加密的 7z / zip 先问密码再用内置 7zz 解压；普通 zip 交回系统默认应用
            if ArchiveOpenHandler.open(item.url, tab: self) { return }
            FileActions.open(item.url, reveal: false)
        }
    }

    func goToSelectedOrUp() {
        if let p = primarySelection {
            open(p)
        }
    }

    // MARK: - 选择

    private func restoreSelection() {
        guard let state = owner else { return }
        if let saved = state.savedSelection(for: id) {
            selectedURLs = Set(saved.filter { u in items.contains { $0.url == u } })
        }
    }

    /// 目录第一次加载完成时把上次的选中恢复回来（只做一次）
    private func restoreSelectionIfFirstLoad() {
        guard !didInitialLoad else { return }
        didInitialLoad = true
        restoreSelection()
    }

    private func saveSelectionToState() {
        owner?.rememberSelection(Array(selectedURLs), for: id)
    }

    func selectAll() { selectedURLs = Set(displayed.map { $0.url }) }

    /// 取消所有选中（点内容区任意空白处时调用）。
    ///
    /// 除了清空 selectedURLs，还要清掉**选择锚点** ——
    /// 否则取消选中后按 Shift 点一下，会从旧锚点连选一大片，用户会莫名其妙。
    func clearSelection() {
        guard !selectedURLs.isEmpty || selectionAnchor != nil else { return }
        selectedURLs.removeAll()
        selectionAnchor = nil
        saveSelectionToState()
    }

    /// 某个格子被右键 / 被拖动时，这次操作真正应该作用于「哪些项」。
    ///
    /// 访达式规则：被点的那一项**在已选中集合里** → 作用于整组选中项；
    /// 不在里面（用户直接对着某一个没选中的项操作）→ 只作用于它自己。
    ///
    /// ⚠️ **纯函数，只读，绝不修改任何状态。**
    /// 曾经这个函数在"不在选中集合"时会顺手 `selectedURLs = [item.url]`，
    /// 而它被 SwiftUI 的 `contextMenu` 构造过程调用（`IconCell.menuTargets`），
    /// 等于在渲染过程中修改 @Published → 立刻触发重绘 → 再构造菜单 → 再修改 → 死循环，
    /// 整个应用卡死（2026-12-03 实测，sample 调用栈确认）。
    /// **任何在 body / contextMenu 构造里被调用的函数都不许写状态。**
    /// 需要"顺便把选中改成它自己"的场景，请在真正的点击/拖动回调里调用
    /// `syncSelectionForAction(_:)`。
    func actionTargets(for item: FileItem) -> [URL] {
        if selectedURLs.contains(item.url) {
            // 按显示顺序返回，保证粘贴 / 移动后的顺序稳定
            let ordered = displayed.map { $0.url }.filter { selectedURLs.contains($0) }
            return ordered.isEmpty ? [item.url] : ordered
        }
        return [item.url]
    }

    /// 用户真正对某一项发起操作（右键菜单要被使用 / 开始拖动）时，
    /// 把选中状态对齐到这一项。**只能在事件回调里调用，不能在渲染路径里调用。**
    func syncSelectionForAction(_ item: FileItem) {
        if !selectedURLs.contains(item.url) {
            selectedURLs = [item.url]
        }
    }

    /// 起拖那一刻用：取这次要带走的整组路径，并把"高亮"对齐到真正被拖的东西。
    ///
    /// 只在拖动开始时调用（`DragSourceOverlay` 的 urls 闭包），**不在渲染路径里**。
    /// 规则：
    /// - 被拖的项在选中集合里 → 带走整组（先取路径，再对齐选中；顺序反了会把整组缩成 1 个）
    /// - 被拖的项不在选中集合里 → 只带它自己，并把选中改成只选它。
    ///   否则会出现"5 行还是高亮的，结果只搬走 1 个"的错觉 —— 用户反馈过。
    func dragTargets(for item: FileItem) -> [URL] {
        let targets = actionTargets(for: item)
        if targets.count <= 1, !selectedURLs.contains(item.url) {
            selectedURLs = [item.url]
            selectionAnchor = item.url
        }
        return targets
    }

    /// 普通单击：无修饰键 = 只选这一项；⌘ = 逐个增减。
    /// 锚点始终更新为这次点中的项，供后续 Shift 连选用。
    func clickSelect(_ url: URL, command: Bool) {
        if command {
            if selectedURLs.contains(url) { selectedURLs.remove(url) }
            else { selectedURLs.insert(url) }
        } else {
            selectedURLs = [url]
        }
        selectionAnchor = url
    }

    /// Shift+单击：从锚点到目标之间「连续」的一段全部选中（访达式）。
    /// 没有锚点时退化为普通单选。
    func shiftSelect(to url: URL) {
        let list = displayed
        guard let anchor = selectionAnchor,
              let a = list.firstIndex(where: { $0.url == anchor }),
              let b = list.firstIndex(where: { $0.url == url }) else {
            selectedURLs = [url]
            selectionAnchor = url
            return
        }
        let lo = min(a, b), hi = max(a, b)
        selectedURLs = Set(list[lo...hi].map { $0.url })
    }

    /// 框选：把矩形内的项加入选中（按住 Shift 时保留已有选中）。
    /// 坐标是文件区容器坐标系（左上原点），frame 由每个单元格上报。
    func select(in rect: CGRect, frames: [URL: CGRect], additive: Bool) {
        var result = additive ? selectedURLs : Set<URL>()
        for (url, frame) in frames where frame.intersects(rect) { result.insert(url) }
        selectedURLs = result
    }

    /// 递归搜索：在当前目录及其子目录中查找文件名匹配的项
    /// 目录层数过深或文件过多时自动限制，保证界面不卡
    /// 全盘搜索（忽略大小写）。
    ///
    /// 与之前"只搜当前目录下 6 层"的区别：
    /// - 搜索范围是**整个磁盘**（从 `/` 出发，但跳过几个无意义的巨型系统目录）
    /// - 深度不再限制在 6 层
    /// - 结果**边搜边显示**，不必等扫完才看到东西
    /// - 找不到用户要的项就继续扫，直到扫完或用户改了关键词
    func runDeepSearch() {
        searchWork?.cancel()
        search?.cancel()
        let q = searchQuery
        guard !q.isEmpty else {
            deepResults = []
            isSearchingDeep = false
            return
        }
        isSearchingDeep = true

        let search = DeepSearch()
        self.search = search
        searchWork = search.start(query: q) { [weak self] batch in
            guard let self = self, self.searchQuery == q else { return }
            self.deepResults.append(contentsOf: batch)
        } onDone: { [weak self] found in
            guard let self = self, self.searchQuery == q else { return }
            self.deepResults = found
            self.isSearchingDeep = false
        }
    }

    /// 去掉首尾空白的搜索词
    private var searchQuery: String {
        searchText.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - 地址栏

    func beginEditingPath() {
        // 编辑态显示**绝对路径**（面包屑收起、变成可输入的一整条路径）。
        // 不再用 "~" 简写：用户点进来是为了看清/改真实路径，
        // 与 Windows 资源管理器 / 访达「前往文件夹」的习惯一致。
        pathDraft = currentDirectory.path
        isEditingPath = true
    }

    @discardableResult
    func commitPath() -> Bool {
        let raw = pathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        isEditingPath = false
        guard !raw.isEmpty else { return false }
        // 相对路径以当前所在目录为准；不做任何自动纠正
        guard let url = PathUtil.resolve(raw, relativeTo: currentDirectory) else {
            NSSound.beep()
            return false
        }
        navigate(to: url)
        return true
    }

    // MARK: - 摘要

    func summaryText(displayCount: Int) -> String {
        let folders = displayed.filter { $0.isFolderLike }.count
        let files = displayed.count - folders
        if isSearching {
            return "找到 \(displayed.count) 项"
        }
        if kindFilter != .all || NetworkView.applies(to: currentDirectory) {
            return "\(displayed.count) 项"
        }
        return "\(folders) 个文件夹，\(files) 个文件"
    }

    deinit {
        watcher?.stop()
        if let o = networkObserver { NotificationCenter.default.removeObserver(o) }
    }
}



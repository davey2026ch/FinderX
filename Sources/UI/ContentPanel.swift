import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 中间内容区

struct ContentPanel: View {
    /// 剪贴板变化时递增，用于强制重绘（让"待移动"半透明状态及时更新）
    @State private var refreshToken = 0
    /// 是否正有文件拖拽悬停在内容区上（用于高亮反馈）
    @State private var isFileDropTargeted = false
    @ObservedObject var state: TabState
    @ObservedObject var tab: FolderTab
    // 重命名状态放在 FolderTab 上，这样菜单栏 / 右键 / 快捷键都能触发

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 0).id(refreshToken)
            // 筛选条件条
            if tab.isSearching || tab.kindFilter != .all || tab.tagFilter != nil || tab.openedPackage != nil {
                FilterChips(tab: tab)
            }

            Group {
                if tab.displayed.isEmpty {
                    // 空目录 / 筛选后为空：显示 EmptyState 时没有 IconsView/ListView 里的
                    // DropZone，必须在这里补一个 AppKit 投放层，否则拖进来的文件"没反应"
                    // （只有复制粘贴能成功）。
                    EmptyState(tab: tab)
                        .background(
                            DropZoneOverlay(directory: tab.listingURL,
                                            resolveDestination: nil,
                                            owner: state)
                        )
                } else if tab.viewMode == .icons {
                    IconsView(state: state, tab: tab, renamingURL: $tab.renamingURL, renameDraft: $tab.renameDraft)
                } else {
                    ListView(state: state, tab: tab, renamingURL: $tab.renamingURL, renameDraft: $tab.renameDraft)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(Theme.winBg))
        }
        .background(Color(Theme.winBg))
        .onReceive(NotificationCenter.default.publisher(for: .finderxClipboardChanged)) { _ in
            // 剪贴板变了：重绘，让"待移动"半透明状态生效/取消
            refreshToken += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .finderxUndoStackChanged)) { _ in
            // 撤销历史变了：重绘，右键菜单里的「撤销 XXX」才会跟着变
            refreshToken += 1
        }
        // 传输进度卡 / 完成提示浮在内容区右上角（不挡其他点击）
        .overlay(alignment: .topTrailing) {
            TransferHUDView(ownerID: ObjectIdentifier(state))
                .padding(.top, 10)
                .padding(.trailing, 12)
        }
        // 拖文件悬停在内容区上时给出视觉反馈：边框高亮 + 顶部提示，
        // 让用户确切知道"松手会移到这里"
        .overlay(alignment: .top) {
            if isFileDropTargeted {
                Text("移到这里：\(tab.title)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color(Theme.accent).opacity(0.95))
                    )
                    .padding(.top, 10)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .overlay {
            if isFileDropTargeted {
                Rectangle()
                    .strokeBorder(Color(Theme.accent).opacity(0.9), lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        // 空目录兜底：有内容时由 IconsView/ListView 的 DropDelegate 处理
        // （那里能拿到每个格子的位置，才能区分"拖到文件夹图标上"和"拖到空白处"）
        .onDrop(of: [.item], isTargeted: $isFileDropTargeted) { providers in
            guard tab.displayed.isEmpty else { return false }
            return handleFileDrop(providers)
        }
        .dropDestination(for: String.self) { items, _ in
            // 从地址栏等拖动过来的文本路径
            guard let s = items.first, let u = PathUtil.resolve(s, relativeTo: tab.currentDirectory) else { return false }
            tab.navigate(to: u)
            return true
        }
        .contextMenu {
            // 让撤销项跟着历史变化（SwiftUI 的菜单内容会随视图重建而更新）
            let _ = refreshToken
            if NetworkView.applies(to: tab.listingURL) {
                // 网络是虚拟位置：只有「连接服务器」与「刷新」有意义
                Button(NetworkView.connectMenuTitle) { NetworkView.promptConnect() }
                Divider()
                Button("刷新 (F5)") { tab.refresh() }
            } else {
                Button(UndoHistory.shared.menuTitle) {
                    _ = UndoHistory.shared.undo()
                }
                .disabled(!UndoHistory.shared.canUndo)
                Divider()
                Button("新建文件夹") {
                    if let u = FileActions.newFolder(in: tab.listingURL) {
                        tab.reload(force: true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            tab.selectedURLs = [u]
                        }
                    }
                }
                Button("新建 TXT 文件") {
                    if let u = FileActions.newTextFile(in: tab.listingURL) {
                        tab.reload(force: true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            tab.selectedURLs = [u]
                        }
                    }
                }
                // 剪贴板变化会发通知重绘（见 ContentPanel.onReceive），
                // 所以这里的「粘贴」项会随剪切状态自动变灰 / 恢复
                Button("粘贴") {
                    // 内部会刷新目标目录与所有受影响的源目录
                    state.performPasteInteractive(into: tab.listingURL)
                }
                .disabled(!RowActions.canPaste(tab: tab))
                Divider()
                // 视图相关开关（列表/图标、预览面板、隐藏文件）统一放在工具栏的「视图选项」里，
                // 右键菜单不再重复一份 —— 用户反馈容易点错、也占地方。
                Button("刷新 (F5)") { tab.refresh() }
                Divider()
                Button("在访达中打开") { RecentsPrivacy.open(tab.listingURL) }
                // 等于在这个目录里 `cd` —— 终端直接用当前路径作为工作目录打开
                Button("在终端中打开") { FileActions.openInTerminal(tab.listingURL) }
                Button("复制当前路径") { FileActions.copyPath([tab.listingURL]) }
            }
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        // 实际的拖放处理在 IconsView / ListView 里（那里能拿到每个格子的位置，
        // 才能区分"拖到文件夹图标上"还是"拖到空白处"）。
        // 这里只作为空目录（displayed 为空）时的兜底：移进当前目录。
        guard !providers.isEmpty else { return false }
        return ContentDropExecutor.perform(providers, into: tab.listingURL, state: state)
    }
}

// MARK: - 筛选提示条

struct FilterChips: View {
    @ObservedObject var tab: FolderTab
    var body: some View {
        HStack(spacing: 8) {
            if tab.isSearching {
                chip(icon: "magnifyingglass", text: "全盘搜索：\(tab.searchText)", onRemove: { tab.searchText = "" })
            }
            if tab.kindFilter != .all {
                chip(icon: tab.kindFilter.symbol, text: tab.kindFilter.label, onRemove: { tab.kindFilter = .all })
            }
            if let tf = tab.tagFilter {
                chip(icon: "circle.fill", text: SidebarPrefsStore.shared.tagName(tf), onRemove: { tab.tagFilter = nil })
            }
            if let pkg = tab.openedPackage {
                chip(icon: "shippingbox", text: pkg.lastPathComponent + " 的内容", onRemove: { tab.goUp() })
            }
            // 扫描中提示：全盘搜索耗时较长，让用户知道还在找
            if tab.isSearchingDeep {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12)
                    Text("正在扫描磁盘… 已找到 \(tab.deepResults.count) 项")
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(Theme.textSecondary))
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Color(Theme.accentSoft).opacity(0.5))
        .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separator)).frame(height: 1) }
    }

    private func chip(icon: String, text: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold))
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
        }
        .foregroundColor(Color(Theme.accent))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color(Theme.inputBg)))
        .overlay(Capsule().stroke(Color(Theme.accent).opacity(0.3), lineWidth: 1))
    }
}

// MARK: - 空状态

struct EmptyState: View {
    @ObservedObject var tab: FolderTab
    var body: some View {
        VStack(spacing: 12) {
            if tab.isSearchingDeep {
                // 还在扫盘：不能显示"没找到"，那会自相矛盾
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(1.2)
            } else {
                Image(systemName: emptyIcon)
                    .font(.system(size: 46, weight: .ultraLight))
                    .foregroundColor(Color(Theme.textTertiary).opacity(0.7))
            }
            Text(emptyText)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(Color(Theme.textSecondary))
            if NetworkView.applies(to: tab.listingURL) {
                if !tab.isSearching {
                    Button(NetworkView.connectMenuTitle) { NetworkView.promptConnect() }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                }
            } else if !tab.isSearching && tab.kindFilter == .all {
                Button("新建文件夹") {
                    if FileActions.newFolder(in: tab.listingURL) != nil { tab.reload(force: true) }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyIcon: String {
        if tab.isSearchingDeep { return "magnifyingglass" }
        if tab.isSearching { return "doc.text.magnifyingglass" }
        if NetworkView.applies(to: tab.listingURL) { return "network" }
        if tab.openedPackage != nil { return "shippingbox" }
        if tab.kindFilter == .apps { return "app.badge" }
        return "folder"
    }

    private var emptyText: String {
        // 正在扫描磁盘时显示进度，扫完才说"没找到"
        if tab.isSearchingDeep { return "正在全盘搜索…" }
        if tab.isSearching { return "没有找到匹配的项" }
        if NetworkView.applies(to: tab.listingURL) { return "未发现网络中的电脑或共享文件夹" }
        if tab.openedPackage != nil { return "这个内容包是空的" }
        if tab.kindFilter == .apps { return "这里没有应用程序" }
        if tab.kindFilter == .folders { return "这里没有文件夹" }
        if tab.kindFilter == .files { return "这里没有文件" }
        return "这个文件夹是空的"
    }
}

// MARK: - 文件操作（右键菜单 / 双击）

enum RowActions {
    static func open(_ item: FileItem, tab: FolderTab, newTab: Bool = false) {
        if newTab, item.isFolderLike, item.url.isFileURL {
            tab.owner?.addTab(at: item.url)
            return
        }
        tab.open(item)
    }

    @ViewBuilder
    static func contextMenu(for items: [FileItem], tab: FolderTab, state: TabState,
                            renamingURL: Binding<URL?>, renameDraft: Binding<String>) -> some View {
        if NetworkView.applies(to: tab.listingURL) {
            networkContextMenu(for: items, tab: tab)
        } else {
            standardContextMenu(for: items, tab: tab, state: state,
                                renamingURL: renamingURL, renameDraft: renameDraft)
        }
    }

    /// 网络位置的右键菜单：只保留对网络项有意义的操作
    /// （不能重命名 / 删除挂载点，也不能把服务器当普通文件夹去压缩、标记颜色…）
    @ViewBuilder
    static func networkContextMenu(for items: [FileItem], tab: FolderTab) -> some View {
        if let single = items.first {
            if NetworkView.isServerItem(single) {
                Button("连接") { NetworkView.connect(to: single.url) }
                Divider()
                Button("拷贝地址") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(single.url.absoluteString, forType: .string)
                }
            } else {
                Button("打开") { tab.open(single) }
                Button("在新标签页中打开") { tab.owner?.addTab(at: single.url) }
                Button("在新窗口中打开") {
                    AppDelegate.shared?.openWindow(paths: [single.url], selectedIndex: 0)
                }
                Divider()
                Button("拷贝路径") { FileActions.copyPath([single.url]) }
                Button("在访达中显示") { FileActions.revealInFinder([single.url]) }
                Divider()
                Button("推出") { NetworkView.eject(single.url) }
            }
        }
    }

    @ViewBuilder
    static func standardContextMenu(for items: [FileItem], tab: FolderTab, state: TabState,
                                    renamingURL: Binding<URL?>, renameDraft: Binding<String>) -> some View {
        let single = items.first
        let urls = items.map { $0.url }
        if let single = single {
            if single.isFolderLike {
                Button("打开") { tab.open(single) }
                Button("在新标签页中打开") { tab.owner?.addTab(at: single.url) }
                Button("在新窗口中打开") {
                    AppDelegate.shared?.openWindow(paths: [single.url], selectedIndex: 0)
                }
                // 程序双击是"运行"；想看里面的文件走这里（与访达一致）
                if single.isPackagesOrApp {
                    Button("显示包内容") { tab.openPackage(single.url) }
                }
                Divider()
                // 粘贴到「被右键的那个文件夹里」——对着文件夹右键粘贴，比先打开再粘贴顺手
                Button("粘贴到此文件夹") {
                    state.performPasteInteractive(into: single.url)
                }
                .disabled(!RowActions.canPaste(tab: tab))
                Divider()
                Button("收藏该文件夹") {
                    _ = FavoritesStore.shared.add(url: single.url)
                }
                Divider()
            } else {
                Button("打开") { tab.open(single) }
                Button("用默认应用打开") { tab.open(single, useDefaultApp: true) }
                Button("打开方式…") { FileActions.openWith(single.url) }
                Divider()
            }
        }
        // 多选时在菜单顶部说明这批操作会作用于几项，避免再出现"以为剪了全部"
        if items.count > 1 {
            Text("已选 \(items.count) 项")
            Divider()
        }
        Button("重命名…") {
            if let s = single {
                // 先把选中项对齐到被右键的那一项，再进入重命名
                tab.selectedURLs = [s.url]
                renamingURL.wrappedValue = s.url
                renameDraft.wrappedValue = s.name
            }
        }
        Button("剪切") {
            // 取「这次操作真正作用的项」：右键的那一项若在选中集合里，就是整组
            FileActions.cutFileURLs(urls)
        }
        Button("复制") { FileActions.copyFileURLs(urls) }
        // 在文件行上右键也提供「粘贴」：
        // 用户反馈在 A 标签页复制/剪切后，切到 B 标签页经常"右键没有粘贴按钮" ——
        // 因为点在文件上弹的是这份行菜单（以前只有空白处菜单才有粘贴）。
        Button("粘贴") {
            state.performPasteInteractive(into: tab.listingURL)
        }
        .disabled(!RowActions.canPaste(tab: tab))
        Button("制作副本") { FileActions.duplicate(urls) }
        Button("拷贝路径") { FileActions.copyPath(urls, quoted: true) }
        Menu("标记颜色") {
            ForEach(0..<7, id: \.self) { i in
                Button(SidebarPrefsStore.shared.tagName(i)) {
                    FileActions.setTag(urls, colorIndex: i)
                    tab.reload(force: true)
                }
            }
            Divider()
            Button("清除颜色") {
                FileActions.setTag(urls, colorIndex: nil)
                tab.reload(force: true)
            }
        }
        Divider()
        Button("压缩") { FileActions.compress(urls); tab.reload(force: true) }
        Button("加密压缩…") {
            // 弹框输入密码（默认 7z，可选 zip）→ 带密码压缩 → 刷新并选中生成的压缩包
            if let archive = EncryptedArchiveAction.promptAndCompress(urls: urls) {
                tab.reload(force: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    tab.selectedURLs = [archive]
                }
            }
        }
        Divider()
        Button("在访达中显示") { FileActions.revealInFinder(urls) }
        if items.contains(where: { !$0.isDirectory }) {
            Button("清除最近使用痕迹") { AppDelegate.shared?.clearRecentUsageForSelection() }
        }
        if let single = single, single.isFolderLike {
            Button("在终端中打开") { FileActions.openInTerminal(single.url) }
        }
        Button("显示简介") { showInfo(urls) }
        Divider()
        Button("移到废纸篓") {
            FileActions.trash(urls)
            tab.clearSelection()
            tab.reload(force: true)
        }
    }

    /// 当前剪贴板里是否有可粘贴的东西（文件 / 待移动的剪切项）。
    /// 空白处菜单与文件行菜单共用同一判断，避免两处行为不一致。
    static func canPaste(tab: FolderTab) -> Bool {
        // hasPendingCut 只认内存里的"活着的"待移动项；复制（或应用重启后的剪切）看剪贴板
        tab.hasPendingCut || !FileActions.pasteboardURLs().isEmpty
    }

    static func showInfo(_ urls: [URL]) {
        guard let first = urls.first, first.isFileURL else { return }
        let urls = [first]
        let script = """
        tell application "Finder"
            open information window of (POSIX file "\(urls[0].path)" as alias)
        end tell
        """
        _ = script
        // 用系统自带的“显示简介”：通过 AppleScript 调 Finder
        let src = """
        set f to POSIX file "\(urls[0].path)" as alias
        tell application "Finder" to open information window of f
        """
        if let s = NSAppleScript(source: src) {
            var err: NSDictionary?
            s.executeAndReturnError(&err)
        }
    }
}

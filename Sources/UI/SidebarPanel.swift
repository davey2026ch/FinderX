import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 左侧导航栏

struct SidebarPanel: View {
    @ObservedObject var state: TabState
    @ObservedObject var store = FavoritesStore.shared
    @ObservedObject var prefs = SidebarPrefsStore.shared
    @ObservedObject var volumes = RemovableVolumesStore.shared
    @State private var renamingTagColor: Int?
    @State private var tagDraft = ""
    @State private var renamingPinnedID: UUID?
    @State private var pinnedDraft = ""

    /// 关键：当前标签页必须用 @ObservedObject 观察。
    /// 只写 `state.selectedTab?.listingURL` 时，视图只订阅了 TabState 的变化，
    /// 拿不到 FolderTab 内部 @Published 的更新 —— 表现就是「内容区已切到下载，
    /// 侧边栏高亮还停在文稿」。
    @ObservedObject var currentTab: FolderTab

    private var currentURL: URL? { currentTab.listingURL }

    /// 只有"当前正好在这个目录"才算选中。
    /// 不能只比字符串：`/Users/davey` 和 `/Users/davey/Documents` 是两条不同记录，
    /// 之前用 == 比较时因为路径标准化差异会出现两项同时高亮。
    private func isSelected(_ url: URL) -> Bool {
        guard let cur = currentURL else { return false }
        return cur.standardizedFileURL.path == url.standardizedFileURL.path
    }

    /// 位置区（应用程序 / 桌面 / 文稿 …）里是否已经有一项与当前目录相同。
    /// 「文稿」这类目录会同时出现在位置区和访达收藏区，
    /// 如果两边都高亮，用户会以为选了两项 —— 所以只让先出现的那一处亮。
    private var locationsContainCurrent: Bool {
        locations.contains { isSelected($0.url) }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // 个人收藏
                sectionHeader("个人收藏", collapsed: false) { }
                ForEach(store.items) { item in
                    droppableRow(icon: .symbol("folder.fill"),
                               title: item.displayName,
                               color: Theme.accent,
                               selected: !locationsContainCurrent && isSelected(item.target),
                               help: item.target.path,
                               target: item.target) {
                        if let t = store.resolvedTarget(of: item) {
                            state.selectedTab?.navigate(to: t)
                        }
                    }
                    .contextMenu {
                        Button("在新标签页中打开") {
                            if let t = store.resolvedTarget(of: item) { state.addTab(at: t) }
                        }
                        Button("从个人收藏移除") { store.remove(item.id) }
                    }
                }
                if store.items.isEmpty {
                    Text("点顶部 ☆ 收藏文件夹")
                        .font(.system(size: 11))
                        .foregroundColor(Color(Theme.textTertiary))
                        .padding(.leading, 28)
                        .padding(.vertical, 3)
                }

                // 位置（含网络、外接磁盘 / U 盘）
                sectionHeader("位置", collapsed: false) { }
                ForEach(locations) { loc in
                    if loc.isNetwork {
                        // 网络是虚拟位置：不能作为拖放目标（不能把文件"拖进 /Network"）
                        sidebarRow(icon: .symbol(loc.symbol),
                                   title: loc.name,
                                   color: Theme.textSecondary,
                                   selected: isSelected(loc.url),
                                   help: loc.help) {
                            state.selectedTab?.navigate(to: loc.url)
                        }
                        .contextMenu {
                            Button(NetworkView.connectMenuTitle) { NetworkView.promptConnect() }
                        }
                    } else {
                        droppableRow(icon: .symbol(loc.symbol),
                                   title: loc.name,
                                   color: Theme.textSecondary,
                                   selected: isSelected(loc.url),
                                   help: loc.url.path,
                                   target: loc.url) {
                            state.selectedTab?.navigate(to: loc.url)
                        }
                    }
                }

                // 标签
                sectionHeader("标签", collapsed: false) { }
                ForEach(prefs.tags) { tag in
                    if renamingTagColor == tag.colorIndex {
                        HStack(spacing: 8) {
                            Circle().fill(Color(FileLoader.tagColor(tag.colorIndex))).frame(width: 9, height: 9)
                            TextField("", text: $tagDraft)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .onSubmit {
                                    prefs.renameTag(tag.colorIndex, to: tagDraft)
                                    renamingTagColor = nil
                                }
                                .onExitCommand { renamingTagColor = nil }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 25)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(Theme.inputBg)))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 1)
                    } else {
                        sidebarRow(icon: .dot(FileLoader.tagColor(tag.colorIndex)),
                                   title: tag.name,
                                   color: Theme.textSecondary,
                                   selected: state.selectedTab?.tagFilter == tag.colorIndex,
                                   help: "按标签筛选") {
                            state.selectedTab?.searchText = ""
                            applyTagFilter(tag.colorIndex)
                        }
                        .contextMenu {
                            Button("重命名标签…") {
                                tagDraft = tag.name
                                renamingTagColor = tag.colorIndex
                            }
                        }
                    }
                }
                Button {
                    state.selectedTab?.tagFilter = nil
                    state.selectedTab?.reload(force: true)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "circle.dashed").font(.system(size: 11))
                        Text("显示所有标签项").font(.system(size: 12))
                    }
                    .foregroundColor(Color(Theme.textSecondary))
                    .padding(.leading, 12)
                    .frame(height: 25)
                }
                .buttonStyle(.plain)
                .padding(.top, 1)

                // 系统访达收藏
                if !store.systemSidebar.isEmpty {
                    sectionHeader("访达收藏", collapsed: false) { }
                    ForEach(store.systemSidebar, id: \.url) { s in
                        droppableRow(icon: .symbol("folder"),
                                   title: s.name,
                                   color: Theme.textTertiary,
                                   selected: !locationsContainCurrent && isSelected(s.url),
                                   help: s.url.path,
                                   target: s.url) {
                            state.selectedTab?.navigate(to: s.url)
                        }
                    }
                }

                Spacer(minLength: 20)
            }
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(Theme.card))
        .onDrop(of: [.item], isTargeted: nil) { providers in
            // 拖到侧边栏空白处 = 加入“个人收藏”
            // 先读拖拽剪贴板：本应用内部拖拽的路径在 NSItemProvider 里读不到
            let drag = DragPasteboard.currentDrag()
            if !drag.urls.isEmpty {
                for url in drag.urls {
                    var isDir: ObjCBool = false
                    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                    _ = store.add(url: isDir.boolValue ? url : url.deletingLastPathComponent())
                }
                return true
            }
            var handled = false
            for p in providers {
                guard p.canLoadObject(ofClass: URL.self) else { continue }
                handled = true
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url = url else { return }
                    DispatchQueue.main.async {
                        var isDir: ObjCBool = false
                        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                        _ = store.add(url: isDir.boolValue ? url : url.deletingLastPathComponent())
                    }
                }
            }
            return handled
        }
    }

    private func applyTagFilter(_ colorIndex: Int) {
        guard let tab = state.selectedTab else { return }
        tab.tagFilter = (tab.tagFilter == colorIndex) ? nil : colorIndex
        tab.reload(force: true)
    }

    private func sectionHeader(_ title: String, collapsed: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundColor(Color(Theme.textTertiary))
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(Color(Theme.textSecondary))
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    enum RowIcon {
        case symbol(String)
        case dot(NSColor)
    }

    private func sidebarRow(icon: RowIcon, title: String, color: NSColor, selected: Bool, help: String, action: @escaping () -> Void) -> some View {
        SidebarRow(icon: icon, title: title, color: color, selected: selected, help: help, action: action)
    }

    /// 侧边栏每一行都当成投放目标：把文件拖到「桌面」「下载」上 = 移进那个目录。
    ///
    /// ⚠️ 必须挂在行本身上。之前只在侧边栏空白处接了 onDrop，
    /// 拖到具体某一行时反而被外层当成"加入个人收藏"，与直觉完全相反。
    @ViewBuilder
    private func droppableRow(icon: RowIcon, title: String, color: NSColor,
                             selected: Bool, help: String, target: URL,
                             action: @escaping () -> Void) -> some View {
        SidebarRow(icon: icon, title: title, color: color, selected: selected,
                   help: help, action: action)
            .dropTarget(into: target) { result in
                state.refreshTabs(around: result.affectedDirs)
            }
    }

    private var locations: [SidebarLocation] {
        SidebarPanel.makeLocations(home: FileManager.default.homeDirectoryForCurrentUser,
                                   external: volumes.volumes)
    }

    /// 组装「位置」区的条目（纯函数，自检直接验证外接卷排在里面）
    static func makeLocations(home: URL, external: [RemovableVolume]) -> [SidebarLocation] {
        var list: [SidebarLocation] = []
        list.append(SidebarLocation(name: "应用程序", url: URL(fileURLWithPath: "/Applications"),
                                    symbol: "square.grid.3x3.fill"))
        let desktop = home.appendingPathComponent("Desktop")
        let docs = home.appendingPathComponent("Documents")
        let downloads = home.appendingPathComponent("Downloads")
        if FileManager.default.fileExists(atPath: desktop.path) {
            list.append(SidebarLocation(name: "桌面", url: desktop, symbol: "menubar.dock.rectangle"))
        }
        if FileManager.default.fileExists(atPath: docs.path) {
            list.append(SidebarLocation(name: "文稿", url: docs, symbol: "doc.text"))
        }
        if FileManager.default.fileExists(atPath: downloads.path) {
            list.append(SidebarLocation(name: "下载", url: downloads, symbol: "arrow.down.circle"))
        }
        let pictures = home.appendingPathComponent("Pictures")
        if FileManager.default.fileExists(atPath: pictures.path) {
            list.append(SidebarLocation(name: "图片", url: pictures, symbol: "photo"))
        }
        list.append(SidebarLocation(name: NSUserName(), url: home, symbol: "house"))
        list.append(SidebarLocation(name: "Macintosh HD", url: URL(fileURLWithPath: "/"),
                                    symbol: "internaldrive"))
        // 网络（虚拟位置：局域网服务器 + 已挂载的网络卷）
        list.append(SidebarLocation(name: NetworkView.title, url: NetworkView.url,
                                    symbol: "network"))
        // 外接磁盘 / U 盘 / 磁盘映像 / 网络卷（系统当前真实挂载的）
        for v in external {
            list.append(SidebarLocation(name: v.name, url: v.url, symbol: v.symbol))
        }
        return list
    }
}

struct SidebarLocation: Identifiable {
    let name: String
    let url: URL
    let symbol: String
    var id: URL { url }
    /// 是不是「网络」虚拟位置
    var isNetwork: Bool { NetworkView.applies(to: url) }
    var help: String { isNetwork ? "局域网中的服务器和共享文件夹" : url.path }
}

struct SidebarRow: View {
    let icon: SidebarPanel.RowIcon
    let title: String
    let color: NSColor
    let selected: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            switch icon {
            case .symbol(let s):
                Image(systemName: s)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(selected ? .white : Color(color))
                    .frame(width: 16)
            case .dot(let c):
                Circle().fill(Color(c)).frame(width: 9, height: 9).frame(width: 16)
            }
            Text(title)
                .font(.system(size: 12.5))
                .foregroundColor(selected ? .white : Color(Theme.textPrimary))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 25)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(selected ? Color(Theme.accent) : (hovering ? Color(Theme.hover) : Color.clear))
        )
        .padding(.vertical, 0.5)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: action)
        .help(help)
    }
}

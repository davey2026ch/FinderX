import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 收藏夹栏

struct FavoritesBarView: View {
    @ObservedObject var state: TabState
    @ObservedObject var store = FavoritesStore.shared
    @State private var isDropTarget = false
    @State private var hoverID: UUID?
    @State private var renamingID: UUID?
    @State private var renameDraft = ""
    @FocusState private var renameFocus: Bool
    /// 防止 onSubmit / 失焦 / Esc 重复触发提交
    @State private var renameCommitted = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "bookmark.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(Theme.star))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(store.items) { item in
                        favoriteChip(item)
                    }
                    if store.items.isEmpty {
                        Text("把文件夹拖到这里，或点右侧 ☆ 收藏当前文件夹")
                            .font(.system(size: 11))
                            .foregroundColor(Color(Theme.textTertiary))
                            .padding(.leading, 4)
                    }
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 4)
            }
            // 拖到标签正上方时，内部滚动视图会先接走拖拽 —— 这里也挂一份
            .onDrop(of: [.item], isTargeted: $isDropTarget) { _ in handleDrop() }


            Spacer(minLength: 2)

            if let tab = state.selectedTab {
                // ⚠️ 必须由这个子视图**自己观察 tab**。
                // 星标显示的是"当前文件夹有没有被收藏"，而 currentDirectory 是
                // FolderTab 内部的 @Published —— 只观察 TabState 的父视图收不到它的变化，
                // 于是切换目录后星标还停在上一个文件夹的状态（用户反馈"经常误判"）。
                FavoriteStar(tab: tab)
                    .padding(.trailing, 6)
            } else {
                StarButton(isOn: false, enabled: false) { }
            }
        }
        .padding(.leading, 12)
        .frame(height: TitleBarMetrics.favoritesBarHeight)
        .background(
            ZStack {
                Color(Theme.chromeBg)
                if isDropTarget {
                    Color(Theme.accentSoft).opacity(0.85)
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color(Theme.accent), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                        .padding(2)
                }
            }
        )
        .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separator)).frame(height: 1) }
        // 收进收藏的拖放**完全交给 AppKit 兜底层**（WindowDropHost）：
        // 它会按鼠标落点判断"是不是在收藏栏这一行"，是就直接收藏。
        //
        // 不用 SwiftUI 的 .onDrop 是因为那条路走不通：它接收的是 NSItemProvider，
        // 而我们内部拖拽写的是 NSFilenamesPboardType / com.finderx.paths，
        // 到 provider 这一层已经读不出路径 —— 表现为"虚线框亮了、光标带 + 号，
        // 松手却什么都没发生"。
        // 主路径：SwiftUI 的 onDrop 负责"亮虚线框 + 接住松手"，
        // 但取路径**不走 NSItemProvider**，直接读拖拽专用剪贴板（见 urlsFromDragPasteboard）。
        .onDrop(of: [.item], isTargeted: $isDropTarget) { _ in handleDrop() }
        // 兜底路径：万一这一行是被窗口底层接走的，高亮状态由那边发通知过来
        .onReceive(NotificationCenter.default.publisher(for: .finderxFavoritesDragTarget)) { note in
            isDropTarget = (note.object as? Bool) ?? false
        }
        .animation(.easeOut(duration: 0.12), value: isDropTarget)
    }

    @ViewBuilder
    private func favoriteChip(_ item: FavoriteItem) -> some View {
        let exists = item.targetExists
        let isHover = hoverID == item.id
        let isRenaming = renamingID == item.id

        HStack(spacing: 5) {
            Image(systemName: exists ? "folder.fill" : "folder.badge.questionmark")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(exists ? Color(Theme.accent) : Color(Theme.textTertiary))

            if isRenaming {
                TextField("", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .focused($renameFocus)
                    .frame(width: 100)
                    .onSubmit {
                        renameCommitted = true
                        commitRename(item)
                    }
                    // 点空白处失焦 = 确认改名（常规交互习惯）
                    .onChange(of: renameFocus) { _, isFocused in
                        guard !isFocused, !renameCommitted, renamingID == item.id else { return }
                        renameCommitted = true
                        commitRename(item)
                    }
                    .onExitCommand {
                        renameCommitted = true      // 取消不再触发失焦提交
                        renamingID = nil
                    }
                    .onAppear {
                        renameCommitted = false
                        renameDraft = item.displayName
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { renameFocus = true }
                    }
            } else {
                Text(item.displayName)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(exists ? Color(Theme.textPrimary) : Color(Theme.textTertiary))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isHover ? Color(Theme.hover) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 5))
        .onHover { hoverID = $0 ? item.id : (hoverID == item.id ? nil : hoverID) }
        .onTapGesture(count: 2) {
            // 双击 = 重命名收藏（只改替身文件名，原始文件夹不受影响）
            renamingID = item.id
        }
        .onTapGesture {
            guard !isRenaming else { return }
            open(item)
        }
        .contextMenu {
            Button("打开") { open(item) }
            Button("在新标签页中打开") {
                if let t = store.resolvedTarget(of: item) { state.addTab(at: t) }
            }
            Button("在新窗口中打开") {
                if let t = store.resolvedTarget(of: item) {
                    AppDelegate.shared?.openWindow(paths: [t], selectedIndex: 0)
                }
            }
            Divider()
            Button("重命名…") { renamingID = item.id }
            Button("在访达中显示替身文件") {
                NSWorkspace.shared.activateFileViewerSelecting([item.alias])
            }
            Divider()
            Button("移除收藏", role: .destructive) {
                withAnimation { store.remove(item.id) }
            }
        }
        .help(exists ? item.target.path : "原文件夹已不存在")
    }

    /// 松手：把被拖的文件夹收进收藏。
    /// 路径从**拖拽专用剪贴板**直接读 —— NSItemProvider 那一层读不到我们写的自定义类型。
    private func handleDrop() -> Bool {
        let urls = DragPasteboard.urlsFromDragPasteboard()
        guard !urls.isEmpty else { return false }
        for url in urls {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            let folder = isDir.boolValue ? url : url.deletingLastPathComponent()
            withAnimation { _ = store.add(url: folder) }
        }
        return true
    }

    private func open(_ item: FavoriteItem) {
        guard !isRenamingAllowed() else { return }
        if let target = store.resolvedTarget(of: item) {
            state.selectedTab?.navigate(to: target)
        } else {
            NSSound.beep()
            let alert = NSAlert()
            alert.messageText = "原始文件夹已不存在"
            alert.informativeText = "“\(item.displayName)” 指向的 \(item.target.path) 已被移动或删除。\n可以从收藏夹中移除它。"
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    private func isRenamingAllowed() -> Bool { renamingID != nil }

    private func commitRename(_ item: FavoriteItem) {
        renamingID = nil
        let newName = renameDraft
        guard !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            _ = store.rename(item.id, to: newName)
        }
    }

}

// MARK: - 星标按钮（单击收藏）

struct StarButton: View {
    let isOn: Bool
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false
    @State private var pulse = false

    var body: some View {
        // 用 Button 而不是 onTapGesture：
        // 这一行很窄，onTapGesture 挂在 Image 上时，点得稍微偏一点就什么都收不到
        // （用户反馈"不够灵敏"）。Button 有完整的按下/抬起处理，命中区也更规矩。
        Button {
            guard enabled else { return }
            action()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.5)) { pulse = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                withAnimation { pulse = false }
            }
        } label: {
            Image(systemName: isOn ? "star.fill" : "star")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(enabled ? (isOn ? Color(Theme.star) : Color(Theme.textSecondary))
                                         : Color(Theme.textTertiary).opacity(0.5))
                // 点击区放大到 34x30（图标本身只有 13pt，原来 26x22 太窄，经常点空）
                .frame(width: 34, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(hovering && enabled ? Color(Theme.hover) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .scaleEffect(pulse ? 1.25 : 1)
        .instantHelp(isOn ? "取消收藏当前文件夹" : "收藏当前文件夹")
    }
}

// MARK: - 当前文件夹的收藏星标
//
// 单独一个视图，**自己 @ObservedObject 观察 tab**：星标要根据当前目录判断
// "已收藏 / 未收藏"，而 currentDirectory 是 FolderTab 的 @Published。
// 只在父视图里读 state.selectedTab?.currentDirectory 的话，
// 切换目录后界面不会刷新 —— 星标停在旧状态，用户点了就"误判"。

private struct FavoriteStar: View {
    @ObservedObject var tab: FolderTab
    @ObservedObject var store = FavoritesStore.shared

    private var existing: FavoriteItem? { store.favorite(for: tab.currentDirectory) }

    @ViewBuilder
    var body: some View {
        if NetworkView.applies(to: tab.currentDirectory) {
            // 网络是虚拟位置，不能收藏（没有可替身的真实目录）
            EmptyView()
        } else {
            StarButton(isOn: existing != nil, enabled: true) {
                if let e = existing {
                    withAnimation { store.remove(e.id) }
                } else {
                    withAnimation { _ = store.add(url: tab.currentDirectory) }
                }
            }
        }
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 地址栏 + 操作区

struct AddressBarView: View {
    @ObservedObject var state: TabState
    @State private var showViewMenu = false
    @State private var showSortMenu = false
    @State private var showNewMenu = false
    @State private var searchText = ""
    @State private var searchDebounce: DispatchWorkItem?
    @State private var showCopiedToast = false
    @State private var toastText = "路径已复制"
    @State private var copiedToastWork: DispatchWorkItem?

    private var tab: FolderTab? { state.selectedTab }

    var body: some View {
        HStack(spacing: 6) {
            // 后退 / 前进
            IconButton(systemName: "chevron.left", size: 12, weight: .semibold,
                       help: "后退", enabled: tab?.canGoBack ?? false, tint: Theme.accent) {
                tab?.goBack()
            }
            .frame(width: 30)
            IconButton(systemName: "chevron.right", size: 12, weight: .semibold,
                       help: "前进", enabled: tab?.canGoForward ?? false, tint: Theme.accent) {
                tab?.goForward()
            }
            .frame(width: 26)

            // 上级目录
            IconButton(systemName: "arrow.up", size: 12, weight: .semibold,
                       help: "上一级目录", enabled: tab?.canGoUp ?? false) {
                tab?.goUp()
            }
            .frame(width: 26)

            // 新建
            Menu {
                Button {
                    (state.windowController as? FolderWindowController)?.newFolderAction()
                } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
                Button {
                    state.addTab(at: AppState.shared.defaultDirectory())
                } label: { Label("新建标签页", systemImage: "plus.rectangle.on.rectangle") }
                Divider()
                Button {
                    if let d = tab?.listingURL {
                        AppDelegate.shared?.openWindow(paths: [d], selectedIndex: 0)
                    }
                } label: { Label("新建窗口", systemImage: "macwindow.badge.plus") }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                }
                .foregroundColor(Color(Theme.textSecondary))
                .frame(width: 40, height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(Theme.card)))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(Theme.stroke), lineWidth: 1))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .instantHelp("新建")

            if let t = tab {
                AddressField(state: state, tab: t)
            } else {
                AddressField(state: state, tab: FolderTab(directory: AppState.shared.defaultDirectory()))
            }

            Spacer(minLength: 6)

            // 搜索
            SearchBox(text: $searchText, placeholder: "全局搜索文件、应用",
                      focusToken: state.searchFocusedToken)
                .frame(width: 250)
                .onChange(of: searchText) { _, newValue in
                    state.selectedTab?.searchText = newValue
                    // 输入停顿后再做递归搜索，避免每敲一个字就扫盘
                    searchDebounce?.cancel()
                    let w = DispatchWorkItem { [softTab = state.selectedTab] in
                        softTab?.runDeepSearch()
                    }
                    searchDebounce = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
                }
                .onChange(of: state.selectedTabID) { _, _ in
                    searchText = state.selectedTab?.searchText ?? ""
                }

            // 刷新
            IconButton(systemName: "arrow.clockwise", size: 12, weight: .medium,
                       help: "刷新 (F5)") {
                tab?.refresh()
            }
            .frame(width: 26)

            // 视图切换 / 排序：都拆成独立视图，让菜单内容跟着 FolderTab 的状态重建
            if let t = tab {
                ViewOptionsMenu(state: state, tab: t)
                SortOptionsMenu(tab: t)
            }

        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background(Color(Theme.chromeBg))
        .onReceive(NotificationCenter.default.publisher(for: .finderxPathCopied)) { note in
            // 通知可以带一句自定义文案（比如"cd 命令已复制，粘到终端回车即可"）
            toastText = (note.object as? String) ?? "路径已复制"
            flashCopied()
        }
        .overlay(alignment: .bottom) {
            if showCopiedToast {
                Text(toastText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.78)))
                    .offset(y: 30)
                    .zIndex(100)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: showCopiedToast)
    }

    /// 复制路径后的轻量提示：2 秒后自动消失，重复点击会重新计时。
    private func flashCopied() {
        copiedToastWork?.cancel()
        withAnimation { showCopiedToast = true }
        let work = DispatchWorkItem {
            withAnimation { showCopiedToast = false }
        }
        copiedToastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

}

// MARK: - 地址输入框（面包屑 / 可编辑）
//
// 两种形态：
//   1. 默认 = 面包屑（磁盘 › 目录 › 子目录 …），每一段可点，点了就跳到那一层；
//   2. 点空白处 = 切成可输入的整条路径（`/Users/davey/Downloads/新建文件夹`），回车直达。
//
// ⚠️ 可编辑的 `PathField` **一直在视图树里**，非编辑态只是透明且不接收点击。
// 不能写成 `if isEditing { PathField(...) }`：退出编辑时整个 NSView 被摘掉，
// 它那套「把键盘焦点从 field editor 挪走」的清理逻辑就不会执行，
// 之后 ⌘V 会被当成文本粘贴，文件粘贴失效（这个坑之前踩过）。

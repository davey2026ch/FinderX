import AppKit
import SwiftUI

// MARK: - 视图环境

struct RootView: View {
    @ObservedObject var state: TabState
    @ObservedObject private var app = AppState.shared
    @State private var showSettings = false

    var body: some View {
        let tab = state.selectedTab
        VStack(spacing: 0) {
            // 标签栏
            TabBarView(state: state)
            FavoritesBarView(state: state)
            Divider().overlay(Color(Theme.separator))
            // 工具栏
            AddressBarView(state: state)
                // “路径已复制”提示会短暂浮到内容区上方，必须保证绘制顺序在内容区之上
                .zIndex(20)
            Divider().overlay(Color(Theme.separator))

            // 主体三栏
            HStack(spacing: 0) {
                if state.showSidebar {
                    if let t = tab {
                        SidebarPanel(state: state, currentTab: t)
                            .frame(width: 210)
                    } else {
                        SidebarPanel(state: state,
                                     currentTab: FolderTab(directory: FileManager.default.homeDirectoryForCurrentUser))
                            .frame(width: 210)
                    }
                    Rectangle().fill(Color(Theme.separator)).frame(width: 1)
                }
                if let tab = tab {
                    // 每个标签页一份独立的内容视图。
                    // 之前所有标签页复用同一个 ContentPanel / IconsView 实例（只换 tab 对象），
                    // 滚动位置、懒加载状态、右键菜单闭包都会跨标签页串味：
                    // 典型表现就是「用着用着某个页签的文件看不见了，切走再切回来才恢复」。
                    ContentPanel(state: state, tab: tab)
                        .id(tab.id)
                } else {
                    EmptyTabsPlaceholder(state: state)
                }
                if state.showPreview, let tab = tab {
                    // 可拖动的分隔手柄：改变预览栏宽度
                    PreviewResizeHandle(width: $app.previewWidth,
                                        reservedLeft: state.showSidebar ? 211 : 0)
                    PreviewPanel(tab: tab, onCollapse: { state.togglePreview() })
                        .frame(width: app.previewWidth)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    // 预览栏收起时，右侧留一条窄边放展开按钮。
                    // 放在 HStack 里（而不是 overlay）才能稳定顶到内容区顶部，
                    // 和预览栏标题里的收起按钮保持同一高度。
                    Rectangle().fill(Color(Theme.separator)).frame(width: 1)
                    VStack(spacing: 0) {
                        ExpandPreviewButton { state.togglePreview() }
                            .frame(width: 26, height: 26)
                        Spacer(minLength: 0)
                    }
                    .frame(width: 26)
                }
            }
            .frame(maxHeight: .infinity)
            .background(Color(Theme.winBg))

            StatusBar(state: state)
        }
        .background(Color(Theme.chromeBg))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 窗口是 .fullSizeContentView：内容区已包含标题栏，
        // 这里必须忽略安全区，让标签栏真正落在标题栏那一行（和红绿灯同一行）。
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $app.showSettings) {
            SettingsView()
                .environmentObject(app)
        }
        .onAppear {
            // 让窗口获得键盘焦点
            DispatchQueue.main.async {
                if let w = NSApp.keyWindow { w.makeFirstResponder(nil) }
            }
        }
    }
}

struct EmptyTabsPlaceholder: View {
    @ObservedObject var state: TabState
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 54, weight: .light))
                .foregroundColor(Color(Theme.textTertiary))
            Text("没有打开的文件夹")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color(Theme.textSecondary))
            Button("新建标签页") {
                state.addTab(at: AppState.shared.defaultDirectory())
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(Theme.winBg))
    }
}

// MARK: - 底栏

struct StatusBar: View {
    @ObservedObject var state: TabState
    var body: some View {
        // ⚠️ 必须把内容拆到 `StatusContent` 里、由它 `@ObservedObject` 观察 tab。
        // 只观察 `TabState` 是不够的：`TabState` 不会因为子对象 `FolderTab` 的
        // `@Published`（listingURL / items / selectedURLs）变化而发通知，
        // 于是目录变了、选中变了，状态栏却停在旧文字上 ——
        // 表现为「状态栏说 18 个文件夹，但左边根本不是那个目录 / 框选了数字不变」。
        if let tab = state.selectedTab {
            StatusContent(tab: tab, state: state)
        } else {
            HStack { Spacer() }
                .padding(.horizontal, 14)
                .frame(height: 26)
                .background(Color(Theme.chromeBg))
                .overlay(alignment: .top) { Rectangle().fill(Color(Theme.separator)).frame(height: 1) }
        }
    }
}

private struct StatusContent: View {
    /// 单独观察当前标签：这样 listingURL / items / selectedURLs 一变就会重绘
    @ObservedObject var tab: FolderTab
    @ObservedObject var state: TabState

    var body: some View {
        HStack(spacing: 10) {
            Text(tab.summaryText(displayCount: tab.displayed.count))
                .font(.system(size: 11))
                .foregroundColor(Color(Theme.textSecondary))
            if tab.selectedURLs.count > 0 {
                Text("·").foregroundColor(Color(Theme.textTertiary)).font(.system(size: 11))
                Text("已选择 \(tab.selectedURLs.count) 项")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(Theme.accent))
            }
            Spacer()
            Text(PathUtil.prettyPath(tab.listingURL))
                .font(.system(size: 11))
                .foregroundColor(Color(Theme.textTertiary))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .onTapGesture { FileActions.copyPath([tab.listingURL]) }
                .instantHelp("点击复制路径")
        }
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(Color(Theme.chromeBg))
        .overlay(alignment: .top) { Rectangle().fill(Color(Theme.separator)).frame(height: 1) }
    }
}

// MARK: - 设置

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @State private var pathDraft: String = ""
    @State private var suppressRecents: Bool = Prefs.shared.bool(RecentsPrivacy.suppressKey, true)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "gearshape.fill").foregroundColor(Color(Theme.accent))
                Text("设置").font(.system(size: 16, weight: .semibold))
                Spacer()
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text("新建标签页的默认位置")
                        .font(.system(size: 12, weight: .semibold))
                    HStack {
                        Text(app.defaultDirectoryPath)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("选择…") { choose() }
                    }
                    HStack(spacing: 8) {
                        Button("用户主目录") { setDefault(FileManager.default.homeDirectoryForCurrentUser) }
                        Button("桌面") { setDefault(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")) }
                        Button("下载") { setDefault(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("收藏替身存放位置")
                        .font(.system(size: 12, weight: .semibold))
                    Text(FavoritesStore.shared.favoritesDir.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color(Theme.textSecondary))
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Text("每个收藏都是一个替身文件；重命名收藏只会改替身的名字，原始文件夹名不受影响。")
                        .font(.system(size: 11))
                        .foregroundColor(Color(Theme.textTertiary))
                    Button("在访达中查看") {
                        RecentsPrivacy.open(FavoritesStore.shared.favoritesDir)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("隐私 · 最近使用记录")
                        .font(.system(size: 12, weight: .semibold))
                    Toggle("打开文件时不写入系统「最近使用」", isOn: $suppressRecents)
                        .onChange(of: suppressRecents) { _, v in
                            Prefs.shared.set(v, forKey: RecentsPrivacy.suppressKey)
                        }
                    Text("开启后，从 FinderX 用外部应用打开文件时会自动抹掉该文件的“最后打开时间”，访达「最近使用」里不会出现（空格快速预览与内置预览本来就不留痕）。")
                        .font(.system(size: 11))
                        .foregroundColor(Color(Theme.textTertiary))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("清除全部最近使用记录…") {
                        app.showSettings = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            AppDelegate.shared?.presentClearRecents()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(6)
            }

            Spacer()
            HStack {
                Spacer()
                Button("完成") { app.showSettings = false }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 520, height: 500)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = app.defaultDirectory()
        if panel.runModal() == .OK, let u = panel.url { setDefault(u) }
    }

    private func setDefault(_ url: URL) {
        app.setDefaultDirectory(url)
    }
}


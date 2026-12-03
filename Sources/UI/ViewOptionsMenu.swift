import AppKit
import SwiftUI

// MARK: - 视图选项 / 排序菜单
//
// 为什么要单独拆成视图：
// `viewMode`、`sortKey`、`ascending` 都是 `FolderTab` 上的 `@Published`。
// 如果这两个菜单直接写在 `AddressBarView` 里，而它只观察 `TabState`，
// 那么切换视图模式时 SwiftUI **不会重建菜单内容** ——
// 界面已经变成列表了，菜单里那个勾还停在「图标」（用户实际反馈过）。
//
// 拆出来以后 `tab` 用 `@ObservedObject` 观察，菜单内容跟着状态实时重建。
// 同样的坑：`sortKey` 变了菜单里排序的勾也不会动，所以两个菜单一起处理。
struct ViewOptionsMenu: View {
    @ObservedObject var state: TabState
    @ObservedObject var tab: FolderTab

    var body: some View {
        Menu {
            Picker("视图", selection: Self.viewModeBinding(for: tab)) {
                Label("图标", systemImage: "square.grid.2x2").tag(ViewMode.icons)
                Label("列表", systemImage: "list.bullet").tag(ViewMode.list)
            }
            .pickerStyle(.inline)
            Divider()
            // 顺序按用户要求：隐藏文件 → 左侧导航栏 → 右侧预览栏
            Toggle("显示隐藏文件", isOn: Binding(
                get: { tab.showHidden },
                set: { newValue in
                    // 所有标签页保持一致，避免切标签时行为不一致
                    for t in state.tabs { t.showHidden = newValue; t.reload(force: true) }
                    Prefs.shared.set(newValue, forKey: "showHiddenFiles")
                }))
            Toggle("显示左侧导航栏", isOn: Binding(
                get: { state.showSidebar },
                // 用明确的 set 而不是"取反"：取反会在快速连点 / 状态过期时点反
                set: { state.setSidebarVisible($0) }))
            Toggle("显示右侧预览栏", isOn: Binding(
                get: { state.showPreview },
                set: { state.setPreviewVisible($0) }))
            Divider()
            Button("关于 FinderX…") { AboutWindowController.shared.show() }
        } label: {
            Image(systemName: Self.symbolName(for: tab.viewMode))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color(Theme.textSecondary))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .instantHelp("视图选项")
    }

    // MARK: 可测的纯逻辑

    static func symbolName(for mode: ViewMode) -> String {
        mode == .icons ? "square.grid.2x2" : "list.bullet"
    }

    static func label(for mode: ViewMode) -> String {
        mode == .icons ? "图标" : "列表"
    }

    /// 视图模式的读写绑定（写的时候记住选择，下次启动沿用）
    static func viewModeBinding(for tab: FolderTab) -> Binding<ViewMode> {
        Binding(get: { tab.viewMode },
                set: { mode in
                    tab.viewMode = mode
                    Prefs.shared.set(mode.rawValue, forKey: "viewMode")
                })
    }
}

// MARK: - 排序菜单

struct SortOptionsMenu: View {
    @ObservedObject var tab: FolderTab

    var body: some View {
        Menu {
            Picker("排序", selection: Self.sortKeyBinding(for: tab)) {
                ForEach(SortKey.allCases, id: \.self) { k in
                    Text(k.label).tag(k)
                }
            }
            .pickerStyle(.inline)
            Toggle("升序", isOn: Binding(
                get: { tab.ascending },
                set: { tab.ascending = $0 }))
            Toggle("文件夹排在前面", isOn: .constant(true))
                .disabled(true)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(Theme.textSecondary))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .instantHelp("排序方式")
    }

    static func sortKeyBinding(for tab: FolderTab) -> Binding<SortKey> {
        Binding(get: { tab.sortKey }, set: { tab.sortKey = $0 })
    }
}

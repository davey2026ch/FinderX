import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 标签栏拖放（落点判定与处理）
enum TabBarDropHelper {
    /// 把拖来的项移进 tab 正在显示的目录。
    /// - 本应用内部拖拽（带批次签名）→ 移动整组
    /// - 外部来源 → 复制（与访达一致，不擅自搬用户文件）
    @discardableResult
    static func moveInto(tab: FolderTab, providers: [NSItemProvider], state: TabState) -> Bool {
        // 与内容区拖放走同一套逻辑（内部拖拽=整组移动，外部拖入=复制）
        // 先读拖拽剪贴板（provider 那层读不到本应用写的路径）
        let drag = DragPasteboard.currentDrag()
        if !drag.urls.isEmpty {
            let result = drag.isInternal
                ? FileActions.moveItems(drag.urls, into: tab.listingURL)
                : FileActions.copyItems(drag.urls, into: tab.listingURL)
            state.refreshTabs(around: result.affectedDirs)
            return true
        }
        return ContentDropExecutor.perform(providers, into: tab.listingURL, state: state)
    }
}

// MARK: - 标签栏拖放
//
// 两种意图，按「拖到哪儿」区分：
// - 拖到**某个标签页头**上 → 把文件移动进那个标签页正在显示的文件夹（剪切移动效果）
// - 拖到标签栏**空白处**   → 沿用旧行为：用这个文件夹开一个新标签页
//
// ⚠️ 之前所有位置都按"开新标签页"处理，用户把文件拖到标签1上想移进去，
// 结果冒出个新标签页，完全不是他要的（用户反馈过）。

struct TabBarDropDelegate: DropDelegate {
    let state: TabState

    func performDrop(info: DropInfo) -> Bool {
        // 优先从拖拽剪贴板读（provider 那层读不到本应用写的路径，见 NativeDragDrop 注释）
        let urls = DragPasteboard.urlsFromDragPasteboard()
        if !urls.isEmpty {
            for url in urls {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                if isDir.boolValue {
                    if let tab = state.selectedTab, tab.selectedURLs.isEmpty, tab.searchText.isEmpty {
                        tab.navigate(to: url)
                    } else {
                        state.addTab(at: url)
                    }
                } else {
                    state.addTab(at: url.deletingLastPathComponent())
                }
            }
            return true
        }
        let providers = info.itemProviders(for: [.item])
        guard !providers.isEmpty else { return false }
        // 落在空白处 → 用拖来的文件夹开新标签页（落在具体标签上的已由那个标签自己处理）
        return openAsNewTab(providers: providers)
    }

    /// 拖到空白处：用拖来的文件夹开新标签页
    private func openAsNewTab(providers: [NSItemProvider]) -> Bool {
        var handled = false
        for p in providers {
            guard p.canLoadObject(ofClass: URL.self) else { continue }
            handled = true
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url = url else { return }
                DispatchQueue.main.async {
                    var isDir: ObjCBool = false
                    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                    if isDir.boolValue {
                        if let tab = state.selectedTab, tab.selectedURLs.isEmpty, tab.searchText.isEmpty {
                            tab.navigate(to: url)
                        } else {
                            state.addTab(at: url)
                        }
                    } else {
                        state.addTab(at: url.deletingLastPathComponent())
                    }
                }
            }
        }
        return handled
    }
}

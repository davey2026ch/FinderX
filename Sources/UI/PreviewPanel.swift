import AppKit
import SwiftUI

// MARK: - 右侧预览面板

struct PreviewPanel: View {
    @ObservedObject var tab: FolderTab
    /// 点击折叠按钮时回调（由外层收起预览栏）
    var onCollapse: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            // 标题
            HStack(spacing: 6) {
                Text("预览")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(Color(Theme.textSecondary))
                Spacer()
                if tab.selectedURLs.count > 1 {
                    Pill(text: "\(tab.selectedURLs.count) 项", systemImage: "square.on.square")
                }
                // 用 Button 而不是 onTapGesture：在窄栏/多层叠放下 onTapGesture 容易收不到点击
                Button(action: onCollapse) {
                    Image(systemName: "sidebar.trailing")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(Color(Theme.textSecondary))
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .instantHelp("收起预览栏 (⌘P)")
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Color(Theme.chromeBg))
            .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separator)).frame(height: 1) }

            if let item = tab.primarySelection, tab.selectedURLs.count == 1 {
                // 每个文件重建整个预览（含 loader 状态）：否则换文件的第一帧
                // 仍拿着上一个文件的 payload，音频预览会按旧地址建播放器。
                SinglePreview(item: item, tab: tab)
                    .id(item.url)
            } else if tab.selectedURLs.count > 1 {
                MultiPreview(tab: tab)
            } else {
                FolderOverview(tab: tab)
            }
        }
        .background(Color(Theme.card))
    }
}

// MARK: - 未选中：目录概览

struct FolderOverview: View {
    @ObservedObject var tab: FolderTab
    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                if NetworkView.applies(to: tab.listingURL) {
                    Image(systemName: "network")
                        .font(.system(size: 52, weight: .ultraLight))
                        .foregroundColor(Color(Theme.accent).opacity(0.85))
                        .frame(height: 76)
                } else {
                    ZStack {
                        FolderShape()
                            .fill(LinearGradient(colors: [
                                Color(red: 0.45, green: 0.75, blue: 1.0),
                                Color(red: 0.25, green: 0.57, blue: 0.92)
                            ], startPoint: .top, endPoint: .bottom))
                            .frame(width: 86, height: 64)
                    }
                    .frame(height: 76)
                }
                Text(tab.openedPackage?.lastPathComponent ?? tab.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(Theme.textPrimary))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(NetworkView.applies(to: tab.listingURL) ? "网络位置" : "文件夹")
                    .font(.system(size: 11))
                    .foregroundColor(Color(Theme.textTertiary))
            }
            .padding(.top, 26)
            .padding(.horizontal, 14)

            // 只显示文件夹名和类型。
            // 之前的"位置/包含/内容包"三行在窄预览栏里占地方又用不上，已去掉。
            Spacer()
            Text("选中文件后这里会显示内容")
                .font(.system(size: 11))
                .foregroundColor(Color(Theme.textTertiary))
                .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(Color(Theme.textTertiary))
                .frame(width: 46, alignment: .leading)
            Text(value)
                .font(.system(size: 11))
                .foregroundColor(Color(Theme.textSecondary))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 多选概览

struct MultiPreview: View {
    @ObservedObject var tab: FolderTab
    var body: some View {
        let sel = tab.selectedItems
        let totalSize = sel.reduce(Int64(0)) { $0 + $1.size }
        let folders = sel.filter { $0.isFolderLike }.count
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Image(systemName: "square.on.square")
                    .font(.system(size: 40, weight: .ultraLight))
                    .foregroundColor(Color(Theme.accent).opacity(0.85))
                Text("已选择 \(sel.count) 项")
                    .font(.system(size: 14, weight: .semibold))
                HStack(spacing: 8) {
                    Pill(text: "\(folders) 个文件夹")
                    Pill(text: "\(sel.count - folders) 个文件")
                }
                Text(Fmt.fileSize(totalSize))
                    .font(.system(size: 12))
                    .foregroundColor(Color(Theme.textSecondary))
            }
            .padding(.top, 30)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sel) { it in
                        HStack(spacing: 7) {
                            Image(systemName: it.isFolderLike ? "folder.fill" : IconResolver.symbol(for: it.url, isDirectory: false))
                                .font(.system(size: 11))
                                .foregroundColor(it.isFolderLike ? Color(red: 0.32, green: 0.66, blue: 0.96)
                                                                 : Color(IconResolver.accentColor(for: it.url)))
                                .frame(width: 14)
                            Text(it.name)
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                            Spacer()
                            if !it.isFolderLike {
                                Text(Fmt.fileSize(it.size))
                                    .font(.system(size: 10.5))
                                    .foregroundColor(Color(Theme.textTertiary))
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

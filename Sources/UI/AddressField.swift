import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 可编辑的路径输入框（面包屑点开后切换）
struct AddressField: View {
    @ObservedObject var state: TabState
    @ObservedObject var tab: FolderTab
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                // 可编辑态：整条路径
                PathField(displayText: PathUtil.prettyPath(tab.listingURL),
                          editText: $tab.pathDraft,
                          isEditing: tab.isEditingPath,
                          revision: tab.pathRevision,
                          onActivate: { tab.beginEditingPath() },
                          onCommit: { newValue in
                              tab.pathDraft = newValue
                              if !tab.commitPath() { NSSound.beep() }
                          },
                          onCancel: { tab.isEditingPath = false })
                    .padding(.leading, 8)
                    // NSTextField 的文字基线在框里视觉偏上约 4pt，单独把它下移 4pt 才是视觉居中。
                    // ⚠️ 这个偏移只能加在文本框上，不能加在包含面包屑的整个 ZStack 上 ——
                    // 否则面包屑会跟着往下沉 4pt（用户反馈"地址信息有点靠下"）。
                    .offset(y: 4)
                    .opacity(tab.isEditingPath ? 1 : 0)
                    .allowsHitTesting(tab.isEditingPath)

                // 非编辑态：面包屑
                if !tab.isEditingPath {
                    BreadcrumbPath(url: tab.listingURL,
                                   packageURL: tab.openedPackage,
                                   onNavigate: { url in tab.navigate(to: url) },
                                   onEdit: { tab.beginEditingPath() })
                        .padding(.leading, 8)
                        .padding(.trailing, 2)
                }
            }
            .frame(height: 25)

            IconButton(systemName: "doc.on.doc", size: 10.5, weight: .medium, help: "复制路径 (⌘C)") {
                FileActions.copyPath([tab.listingURL])
            }
            .padding(.trailing, 4)
        }
        .frame(height: 27)
        // 点地址栏的空白处 = 进入编辑态（换成一整条可输入路径）。
        // 放在 background 上而不是外层 onTapGesture：面包屑每一段 / 复制按钮
        // 在自己的区域里会先吃掉点击，不会被这里抢走。
        .background(
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { if !tab.isEditingPath { tab.beginEditingPath() } }
        )
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(Theme.inputBg))
                // 背景/边框只负责画，不能挡住右边的“复制路径”按钮点击
                .allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(tab.isEditingPath ? Color(Theme.accent) : Color(Theme.stroke),
                        lineWidth: tab.isEditingPath ? 1.5 : 1)
                .allowsHitTesting(false)
        )
        .contextMenu {
            Button("编辑路径") { tab.beginEditingPath() }
            Button("复制路径") { FileActions.copyPath([tab.listingURL]) }
            Button("拷贝为 file:// 链接") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.listingURL.absoluteString, forType: .string)
            }
            Divider()
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([tab.listingURL])
            }
        }
        .help(tab.isEditingPath ? "输入路径后回车直达（Esc 取消）" : "点某一段跳到那层文件夹；点空白处可编辑路径")
    }
}

// MARK: - 面包屑

/// 一段路径导航条：`📁  Macintosh HD › 用户 › davey › 下载 › 新建文件夹`
///
/// 宽度不够时**从左边丢**（丢掉的部分用一个「…」占位，点它进入编辑态），
/// 保证当前所在文件夹永远可见 —— 不横向滚动，避免地址栏里再套一层滚动视图。

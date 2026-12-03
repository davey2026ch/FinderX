import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 单个标签（含双击改名、按住拖动拆窗）
struct TabItemView: View {
    @ObservedObject var state: TabState
    @ObservedObject var tab: FolderTab
    let isSelected: Bool

    @State private var hovering = false
    @State private var renameDraft: String = ""
    @FocusState private var renameFocused: Bool

    var isRenaming: Bool { state.renamingTabID == tab.id }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isSelected ? "folder.fill" : "folder")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(isSelected ? Color(Theme.accent) : Color(Theme.textTertiary))
                .help(tab.currentDirectory.path)

            if isRenaming {
                TextField("", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .focused($renameFocused)
                    .frame(width: 120)
                    .onSubmit { commitRename() }
                    .onExitCommand { state.renamingTabID = nil }
                    .onAppear {
                        renameDraft = tab.title
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { renameFocused = true }
                    }
            } else {
                Text(tab.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? Color(Theme.textPrimary) : Color(Theme.textSecondary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 24, maxWidth: 170, alignment: .leading)
            }

            Spacer(minLength: 2)

            // 关闭按钮
            ZStack {
                if hovering || isSelected {
                    Circle()
                        .fill(Color(Theme.textSecondary).opacity(hovering ? 0.16 : 0))
                        .frame(width: 16, height: 16)
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(Color(Theme.textSecondary))
                }
            }
            .frame(width: 16, height: 16)
            .contentShape(Circle())
            .onTapGesture { state.closeTab(tab.id) }
            .instantHelp("关闭标签页 (⌘W)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        // 标签高度必须小于行高（48pt），否则会被挤出这一行
        .frame(height: TitleBarMetrics.tabItemHeight)
        .frame(minWidth: 130, maxWidth: 200)
        .background(
            ZStack {
                if isSelected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(Theme.tabActive))
                        .shadow(color: .black.opacity(0.07), radius: 2, x: 0, y: 1)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(Theme.hover).opacity(0.8))
                }
            }
        )
        .overlay(
            // 鼠标由 AppKit 直接接管（见 TabMouseCatcher 的说明）。
            // 关闭按钮区域与重命名输入框不拦截（见 CatcherView.hitTest），照常可点。
            TabMouseCatcher(
                interactive: !isRenaming,
                onTap: {
                    if isRenaming { return }
                    state.selectTab(tab.id)
                },
                onDragBegan: { cursor, grabOffset in
                    AppDelegate.shared?.beginTabDrag(tab: tab, cursor: cursor, grabOffset: grabOffset, source: state)
                },
                onDragMoved: { cursor in AppDelegate.shared?.updateTabDrag(cursor: cursor) },
                onDragEnded: { cursor in AppDelegate.shared?.endTabDrag(cursor: cursor) }
            )
        )
        .onHover { hovering = $0 }
        .contextMenu {
            Button("重命名标签页…") {
                state.renamingTabID = tab.id
            }
            Button("复制路径") {
                FileActions.copyPath([tab.currentDirectory])
            }
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([tab.currentDirectory])
            }
            Divider()
            Menu("标记颜色") {
                ForEach(0..<7, id: \.self) { i in
                    Button(FileLoader.tagName(i)) {
                        FileActions.setTag([tab.currentDirectory], colorIndex: i)
                        tab.reload(force: true)
                    }
                }
                Button("无颜色") {
                    FileActions.setTag([tab.currentDirectory], colorIndex: nil)
                    tab.reload(force: true)
                }
            }
            Divider()
            Button("在其他窗口打开") {
                AppDelegate.shared?.openWindow(paths: [tab.currentDirectory], selectedIndex: 0)
            }
            Button("关闭其他标签页") {
                for t in state.tabs where t.id != tab.id { state.closeTab(t.id) }
            }
            Button("关闭标签页") { state.closeTab(tab.id) }
        }
    }

    private func commitRename() {
        // 标签页重命名只影响显示，不修改磁盘上的文件夹名
        state.renamingTabID = nil
    }

}

/// 标签上的鼠标处理：点一下选中；按住拖动超过阈值就开始"拖出成窗"。
///
/// ⚠️ 必须用 AppKit 直接接管鼠标，不能用 SwiftUI 的 `DragGesture` / `onTapGesture`：
/// 标签栏位于窗口的标题栏区域，SwiftUI 手势不会"吃掉"鼠标按下事件，
/// AppKit 会把同一次按下当成"拖动窗口"，于是**原窗口跟着鼠标一起跑**
/// （实测：按住标签往下拖 200pt，原窗口也跟着跑了 200pt）。
/// 这里在 `mouseDown` 里不调用 super，窗口拖动就不会被触发。
private struct TabMouseCatcher: NSViewRepresentable {
    /// false 时不接管鼠标（重命名时要把输入框露出来）
    var interactive: Bool
    var onTap: () -> Void
    var onDragBegan: (_ cursor: NSPoint, _ grabOffset: CGPoint) -> Void
    var onDragMoved: (_ cursor: NSPoint) -> Void
    var onDragEnded: (_ cursor: NSPoint) -> Void

    /// 拖动多远算"拖出"：横向与纵向用同一个阈值，
    /// 按住标签往上 / 往下 / 往左 / 往右拖都能把它变成独立窗口
    static let threshold: CGFloat = 14

    func makeNSView(context: Context) -> CatcherView { CatcherView() }

    func updateNSView(_ v: CatcherView, context: Context) {
        v.interactive = interactive
        v.onTap = onTap
        v.onDragBegan = onDragBegan
        v.onDragMoved = onDragMoved
        v.onDragEnded = onDragEnded
    }

    final class CatcherView: NSView {
        var onTap: (() -> Void)?
        var onDragBegan: ((NSPoint, CGPoint) -> Void)?
        var onDragMoved: ((NSPoint) -> Void)?
        var onDragEnded: ((NSPoint) -> Void)?

        /// false 时完全不参与点击（重命名输入框要能点到）
        var interactive = true
        /// 关闭按钮占右侧这么宽的一块，这块不拦截，让点击落到关闭按钮上
        private let closeButtonZone: CGFloat = 24

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard interactive, bounds.contains(point), point.x < bounds.width - closeButtonZone else { return nil }
            return self
        }

        /// 不透明的普通 NSView 默认允许"鼠标按下移动窗口"。
        /// 标签栏又在标题栏区域内，不关掉这个的话 AppKit 会把按住标签拖动当成拖动整个窗口
        override var mouseDownCanMoveWindow: Bool { false }

        /// 按下点（窗口坐标）
        private var startInWindow: NSPoint?
        /// 鼠标按下点在标签内的位置（x 向右、y 向下）
        private var grabOffset: CGPoint = .zero
        private var dragging = false
        /// 按下那一刻窗口的位置（用来抵消系统的窗口拖动）
        private var frameAtMouseDown: NSRect?

        override func mouseDown(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            startInWindow = p
            grabOffset = CGPoint(x: p.x, y: bounds.height - p.y)
            dragging = false
            frameAtMouseDown = window?.frame
        }

        override func mouseDragged(with event: NSEvent) {
            guard let s = startInWindow else { return }
            let p = convert(event.locationInWindow, from: nil)
            let dx = abs(p.x - s.x), dy = abs(p.y - s.y)
            if !dragging && (dx > TabMouseCatcher.threshold || dy > TabMouseCatcher.threshold) {
                dragging = true
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                onDragBegan?(NSEvent.mouseLocation, grabOffset)
            } else if dragging {
                onDragMoved?(NSEvent.mouseLocation)
            }
            // 把系统偷偷挪动的窗口钉回原位。
            //
            // 本视图在透明标题栏区域，SwiftUI 的容器链让系统的"拖动窗口"逻辑照常启动
            // （`mouseDownCanMoveWindow = false` / `isMovable = false` /
            // `preventWindowOrdering()` 全部实测无效）。既然拦不住，就在每一帧把窗口
            // 位置复原，用户看到的效果就是"原窗口纹丝不动"。
            if let f0 = frameAtMouseDown, let w = window, w.frame.origin != f0.origin {
                w.setFrameOrigin(f0.origin)
            }
        }

        override func mouseUp(with event: NSEvent) {
            let wasDragging = dragging
            dragging = false
            startInWindow = nil
            // 松手这一帧系统可能又挪了一下，最后再钉一次
            if let f0 = frameAtMouseDown, let w = window, w.frame.origin != f0.origin {
                w.setFrameOrigin(f0.origin)
            }
            frameAtMouseDown = nil
            if wasDragging {
                onDragEnded?(NSEvent.mouseLocation)
            } else {
                onTap?()
            }
        }
    }
}

/// 拖动标签时跟在鼠标后面的小浮块（显示标签名）

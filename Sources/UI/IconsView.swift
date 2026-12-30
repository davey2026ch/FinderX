import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 图标视图（自适应列宽的网格）

struct IconsView: View {
    @ObservedObject var state: TabState
    @ObservedObject var tab: FolderTab
    @Binding var renamingURL: URL?
    @Binding var renameDraft: String
    @State private var hoverURL: URL?
    /// 剪贴板状态版本号。
    /// 图标是否"半透明"取决于 FileActions 里的静态状态（不是 @Published），
    /// 所以剪切 / 粘贴完成后必须主动重绘一次，否则会一直停在半透明（或一直不变淡）。
    @State private var cutRevision = 0

    private var items: [FileItem] { tab.displayed }
    private var cellWidth: CGFloat { max(104, state.iconSize + 24) }
    /// 格子高度 = 上内边距 6 + 图标区 + 间距 4 + 两行文件名 + 下内边距 6。
    ///
    /// 🔴 以前写的是 `iconSize + 42`，比内容高出 20 多点：文件名下面留着一整条空带，
    /// 看着像"行与行之间空了一大块"，而且这条空带属于格子（用户截图指出"下半部分空白太多，
    /// 想从这里开始框选"）。现在按内容算，格子下沿正好贴着第二行文字。
    private var cellHeight: CGFloat {
        ceil(state.iconSize * 0.78) + 4 + IconCell.nameBlockHeight + 12
    }

    /// 实际用于排版的宽度。
    /// 首帧 viewWidth 还是 0，此时退回窗口宽度，避免"先按 1 列排一遍再重排"的闪烁。
    private var effectiveWidth: CGFloat {
        if viewWidth > 40 { return viewWidth }
        if let w = NSApp.keyWindow?.contentView?.bounds.width, w > 40 { return max(200, w - 210 - 331) }
        return 600
    }

    /// 列数
    private var cols: Int {
        max(1, Int(max(1, effectiveWidth - 26) / cellWidth))
    }

    /// 按列切成行
    private var rows: [[FileItem]] {
        guard cols > 0, !items.isEmpty else { return [] }
        return stride(from: 0, to: items.count, by: cols).map {
            Array(items[$0..<min($0 + cols, items.count)])
        }
    }

    @State private var viewWidth: CGFloat = 0
    /// 框选控制器：在 AppKit 层监听鼠标，不与 ScrollView 手势竞争
    @StateObject private var marquee = MarqueeController()
    /// 每个单元格在屏幕坐标系里的位置，由单元格自己上报
    @State private var itemFrames: [URL: CGRect] = [:]
    /// 每项"图标 + 文件名"的实际区域（= 可拖动区），框选判定用它
    @State private var hitRects: [CGRect] = []
    /// 本视图在屏幕坐标系里的位置（把框选矩形从屏幕坐标换成视图内坐标）
    @State private var viewFrame: CGRect = .zero
    /// 同一块区域在窗口坐标（左下原点）里的矩形，用于精确换算鼠标位置
    @State private var viewWindowRect: CGRect = .null
    private let topAnchorID = "top"

    /// 滚回顶部：连滚两次，确保新内容布局完成后再定位
    private func scrollToTop(_ proxy: ScrollViewProxy) {
        proxy.scrollTo(topAnchorID, anchor: .top)
        DispatchQueue.main.async {
            proxy.scrollTo(topAnchorID, anchor: .top)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            proxy.scrollTo(topAnchorID, anchor: .top)
        }
    }

    /// 单个图标单元格。拆成独立方法，避免 SwiftUI 在 ForEach 里做类型检查超时。
    private func cellView(_ item: FileItem) -> some View {
        IconCell(
            item: item,
            tab: tab,
            isSelected: tab.selectedURLs.contains(item.url),
            isHovered: hoverURL == item.url,
            iconSize: state.iconSize,
            isRenaming: renamingURL == item.url,
            clipboardRevision: cutRevision,
            renameDraft: $renameDraft,
            onRenameCommit: {
                if let newURL = FileActions.rename(item.url, to: renameDraft) {
                    tab.reload(force: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        tab.selectedURLs = [newURL]
                    }
                }
                renamingURL = nil
            }
        )
        // 输入没变的格子直接跳过 body（选中一个文件时不会把整屏格子重算一遍）
        .equatable()
        .frame(width: cellWidth, height: cellHeight)
        // ⚠️ 这里以前套了 `.id("路径#cutRevision")`：每次复制 / 剪切，所有格子的身份全变，
        // LazyVStack 会把整页拆掉重建 —— 容易把这一页的文件"搞丢"（看着空白，切标签才回来）。
        // 剪贴板版本号现在作为普通参数传进 IconCell，身份稳定、内容照常刷新。
        .onHover { hoverURL = $0 ? item.url : (hoverURL == item.url ? nil : hoverURL) }
        // 上报本单元格在屏幕坐标系里的位置，供框选判定
        .background(GeometryReader { g in
            Color.clear.preference(key: ItemFrameKey.self,
                                   value: [item.url: g.frame(in: .global)])
        })
    }

    var body: some View {
        // 每次渲染都校准控制器指向的标签页（幂等，开销可忽略）。
        // 不能只依赖 onAppear / onChange：切标签时 SwiftUI 会复用视图实例。
        let _ = marquee.attach(tab)
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    // 顶栏锚点：切换目录时滚回这里
                    Color.clear.frame(height: 0).id(topAnchorID)

                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(row) { item in
                                cellView(item)
                            }
                            // 行内图标右侧的空白：点这里取消选中
                            // 注意：Spacer 本身高度是 0，必须给它显式高度才有可点击区域
                            Color.clear
                                .frame(maxWidth: .infinity, minHeight: cellHeight)
                                .contentShape(Rectangle())
                                .onTapGesture { tab.clearSelection() }
                        }
                    }
                    // 文件下方的空白：只保留很小的高度。
                    // 之前这里固定 600pt，导致一屏就能显示完的目录也出现竖向滚动条。
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: 1)
                        .contentShape(Rectangle())
                        .onTapGesture { tab.clearSelection() }
                }
                .padding(.leading, 10)
                .padding(.trailing, 16)
                .padding(.vertical, 10)
                .onPreferenceChange(ItemFrameKey.self) { itemFrames = $0; MarqueeProbe.recordItemFrames($0) }
                .onPreferenceChange(ItemHitRectsKey.self) { hitRects = $0; MarqueeProbe.recordHitRects($0) }
            }
            // 切换目录 / 搜索词变化时把滚动位置拉回顶部。
            // 不复位的话，从深层目录切到文件少的目录会停在空白处，看起来像"一片空白"。
            //
            // 必须延迟一帧：onChange 触发时新内容还没布局完，
            // 立刻 scrollTo 会因为"目标位置还不存在"而无效。
            .onChange(of: tab.listingURL) { _, _ in scrollToTop(proxy) }
            .onChange(of: tab.searchText) { _, _ in scrollToTop(proxy) }
            .onChange(of: items.count) { _, _ in scrollToTop(proxy) }
            // 切换目录时整块重建滚动视图：位置一定回到顶部，也不会残留上一份内容的懒加载状态
            //（LazyVStack 在内容整体替换后有概率"一片空白"，重建是最稳的兜底）
            .id(tab.listingURL)
            // 整个内容区任意空白处点击都能取消选中。
            //
            // ⚠️ 之前只在"行内右侧空白"和"文件下方 1pt"两个 Color.clear 上挂了
            // onTapGesture，于是只有那两小块能点掉选中；行与行之间的间距、
            // 上下左右的内边距、文件不足一屏时下方的大片空白全是死区 ——
            // 用户必须点到"很远的地方"才能取消选中（用户反馈过）。
            //
            // 这里挂在 ScrollView 的 background 上，覆盖整个视口；
            // 格子本身是可点击区域，会先消费点击，不会误触这里。
            .background(
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { tab.clearSelection() }
            )
        }
        // 量宽度 + 上报本视图屏幕坐标。绝不能让 GeometryReader 包住 ScrollView ——
        // 它的高度会按"建议值"取，内容会被裁掉，表现为内容区一片空白。
        .background(
            GeometryReader { g in
                Color.clear.preference(key: WidthKey.self, value: g.size.width)
            }
        )
        .onPreferenceChange(WidthKey.self) { w in
            if abs(w - viewWidth) > 1 { viewWidth = w }
        }
        // overlay 里的 GeometryReader 不影响 ScrollView 布局，用来拿视图在屏幕上的位置
        .overlay(alignment: .topLeading) {
            GeometryReader { g in
                Color.clear.preference(key: ViewFrameKey.self, value: g.frame(in: .global))
            }
            .allowsHitTesting(false)
        }
        // 同一块区域在窗口坐标里的位置（排障/自检用，生产逻辑不依赖它）
        .background(WindowRectReporter { r in
            viewWindowRect = r
            MarqueeProbe.recordViewWindowRect(r)
        })
        // Ctrl / ⌘ + 滚轮缩放图标（含图片、视频缩略图）
        .background(ScrollWheelZoomMonitor(state: state))
        .onPreferenceChange(ViewFrameKey.self) { f in
            viewFrame = f
            MarqueeProbe.recordViewFrame(f)
            marquee.update(itemFrames: itemFrames, hitRects: hitRects,
                           viewOrigin: CGPoint(x: f.minX, y: f.minY), area: f,
                           windowRect: viewWindowRect)
        }
        // 框选矩形（控制器已换算成本地坐标）
        .overlay(alignment: .topLeading) {
            if let r = marquee.rect {
                Rectangle()
                    .fill(Color(Theme.accent).opacity(0.16))
                    .overlay(Rectangle().stroke(Color(Theme.accent).opacity(0.85), lineWidth: 1))
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { marquee.attach(tab); marquee.install() }
        .onDisappear { marquee.uninstall() }
        .onChange(of: tab.id) { _, _ in marquee.attach(tab) }
        .onChange(of: itemFrames) { _, _ in
            marquee.update(itemFrames: itemFrames, hitRects: hitRects,
                           viewOrigin: CGPoint(x: viewFrame.minX, y: viewFrame.minY),
                           area: viewFrame, windowRect: viewWindowRect)
        }
        .onChange(of: viewWindowRect) { _, _ in
            marquee.update(itemFrames: itemFrames, hitRects: hitRects,
                           viewOrigin: CGPoint(x: viewFrame.minX, y: viewFrame.minY),
                           area: viewFrame, windowRect: viewWindowRect)
        }
        .onChange(of: hitRects) { _, _ in
            marquee.update(itemFrames: itemFrames, hitRects: hitRects,
                           viewOrigin: CGPoint(x: viewFrame.minX, y: viewFrame.minY),
                           area: viewFrame, windowRect: viewWindowRect)
        }
        // 内容区拖放：用 **AppKit 原生**实现。
        //
        // 🔴 不能用 SwiftUI 的 .onDrag / .onDrop：实测证明它会丢弃 provider 里的
        // 自定义类型（发起时 3 个类型，接收时只剩 public.file-url），
        // 导致"整组路径"和"移动意图"全部丢失 → 表现为「拖过去变成复制、只搬 1 个」。
        //
        // 这里两层：
        // ① DropZoneOverlay：接收拖放（拖到空白=进当前目录，拖到文件夹图标=进那个文件夹）
        // ② DragSourceOverlay 挂在每个格子上，负责发起拖拽
        // ⚠️ 用 .background 而不是 .overlay：拖放目标必须参与命中测试才能收到拖拽事件，
        // 放在上层会挡住点击（选中/双击）；放在下层则点击由上层内容处理，互不影响。
        .background(
            DropZoneOverlay(
                directory: tab.listingURL,
                resolveDestination: { windowPoint in
                    // 落点在窗口坐标系（左下原点）；itemFrames 用 .global（左上原点）
                    destinationFolder(at: windowPoint)
                },
                onFinish: { result in
                    state.refreshTabs(around: result.affectedDirs)
                    tab.reload(force: true)
                }
            )
        )
        .onReceive(NotificationCenter.default.publisher(for: .finderxClipboardChanged)) { _ in
            cutRevision &+= 1
        }
        .onTapGesture(count: 2, perform: {})
        // 键盘事件
        .modifier(KeyboardHandler(state: state, tab: tab))
        .focusable(false)
    }

    /// 拖放落点 → 应该投放到哪个目录。
    ///
    /// 输入是**窗口坐标**（左下原点，AppKit 约定），
    /// 而 `itemFrames` 是用 `.global` 量的（本项目里是窗口内容坐标、左上原点）。
    /// 两者 y 轴方向相反，必须先翻转再比对。
    private func destinationFolder(at windowPoint: CGPoint) -> URL {
        guard let win = tab.owner?.windowController?.window else { return tab.listingURL }
        let winTopLeft = CGPoint(x: windowPoint.x, y: win.frame.height - windowPoint.y)

        // 命中区收紧到「图标 + 文件名」，与框选规则一致：
        // 格子几乎无缝，用整格判定会把"拖到两格之间的空白"误判成"拖进文件夹"。
        let folders = Set(tab.displayed.filter { $0.isFolderLike }.map { $0.url })
        for (url, rect) in itemFrames where folders.contains(url) {
            let hit = rect.insetBy(dx: rect.width * 0.26, dy: 20)
            if hit.contains(winTopLeft) { return url }
        }
        return tab.listingURL
    }
}

struct WidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 单元格在屏幕坐标系里的位置；框选时用来判断哪些项落在矩形内。
struct ItemFrameKey: PreferenceKey {
    static var defaultValue: [URL: CGRect] = [:]
    static func reduce(value: inout [URL: CGRect], nextValue: () -> [URL: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 视图自己在屏幕坐标系里的位置，用于把框选矩形换算成本地坐标。
struct ViewFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - 图标单元格

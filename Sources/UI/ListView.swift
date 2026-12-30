import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 列表视图

struct ListView: View {
    @ObservedObject var state: TabState
    @ObservedObject var tab: FolderTab
    @Binding var renamingURL: URL?
    @Binding var renameDraft: String
    @State private var hoverURL: URL?
    /// 剪贴板状态版本号（让"待移动半透明"及时刷新，理由同 IconsView）
    @State private var cutRevision = 0
    /// 框选控制器：在 AppKit 层监听鼠标，不与 ScrollView 手势竞争
    @StateObject private var marquee = MarqueeController()
    @State private var itemFrames: [URL: CGRect] = [:]
    /// 每项"图标 + 文件名"的实际区域（= 可拖动区），框选判定用它
    @State private var hitRects: [CGRect] = []
    /// 列表视图在屏幕坐标系里的位置
    @State private var viewFrame: CGRect = .zero
    /// 同一块区域在窗口坐标（左下原点）里的矩形，用于精确换算鼠标位置
    @State private var viewWindowRect: CGRect = .null

    private var items: [FileItem] { tab.displayed }

    private func scrollToTop(_ proxy: ScrollViewProxy) {
        proxy.scrollTo("top", anchor: .top)
        DispatchQueue.main.async { proxy.scrollTo("top", anchor: .top) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { proxy.scrollTo("top", anchor: .top) }
    }

    var body: some View {
        // 每次渲染都校准控制器指向的标签页（同 IconsView，切标签时视图会被复用）
        let _ = marquee.attach(tab)
        return VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 0) {
                    // 顶栏锚点：切换目录时滚回这里
                    Color.clear.frame(height: 0).id("top")
                    ForEach(items) { item in
                        ListRow(item: item,
                                tab: tab,
                                isSelected: tab.selectedURLs.contains(item.url),
                                isHovered: hoverURL == item.url,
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
                                })
                            .equatable()
                            .onHover { hoverURL = $0 ? item.url : (hoverURL == item.url ? nil : hoverURL) }
                            .background(GeometryReader { g in
                                Color.clear.preference(key: ItemFrameKey.self,
                                                       value: [item.url: g.frame(in: .global)])
                            })
                    }
                }
                .padding(.bottom, 8)
                .onPreferenceChange(ItemFrameKey.self) { itemFrames = $0; MarqueeProbe.recordItemFrames($0) }
                .onPreferenceChange(ItemHitRectsKey.self) { hitRects = $0; MarqueeProbe.recordHitRects($0) }
            }
            // 切换目录后滚回顶部，避免停在空白处。
            // 延迟多滚几次：onChange 时新内容还没布局完，立即 scrollTo 会无效。
            .onChange(of: tab.listingURL) { _, _ in
                scrollToTop(proxy)
            }
            .onChange(of: tab.searchText) { _, _ in
                scrollToTop(proxy)
            }
            .onChange(of: items.count) { _, _ in
                scrollToTop(proxy)
            }
            // 切换目录时整块重建滚动视图（位置回顶 + 清掉懒加载残留状态）
            .id(tab.listingURL)
            }
            .background(
                Color(Theme.winBg)
                    .contentShape(Rectangle())
                    .onTapGesture { tab.clearSelection() }
            )
            // overlay 里的 GeometryReader 拿视图屏幕位置；同时画框选矩形
            .overlay(alignment: .topLeading) {
                GeometryReader { g in
                    Color.clear
                        .preference(key: ViewFrameKey.self, value: g.frame(in: .global))
                    if let r = marquee.rect {
                        Rectangle()
                            .fill(Color(Theme.accent).opacity(0.16))
                            .overlay(Rectangle().stroke(Color(Theme.accent).opacity(0.85), lineWidth: 1))
                            .frame(width: r.width, height: r.height)
                            .offset(x: r.minX, y: r.minY)
                            .allowsHitTesting(false)
                    }
                }
                .allowsHitTesting(false)
            }
            // ⚠️ 必须和上面那个 ViewFrameKey 量的是**同一个视图**（这里是 ScrollView）。
            // 挂到外层 VStack 上会多出 26pt 表头，两套坐标一配就整体错位一个行高。
            .background(WindowRectReporter { r in
                viewWindowRect = r
                MarqueeProbe.recordViewWindowRect(r)
            })
        }
        .onPreferenceChange(ViewFrameKey.self) { f in
            viewFrame = f
            MarqueeProbe.recordViewFrame(f)
            marquee.update(itemFrames: itemFrames, hitRects: hitRects,
                           viewOrigin: CGPoint(x: f.minX, y: f.minY), area: f,
                           windowRect: viewWindowRect)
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
        // 内容区拖放：用 AppKit 原生实现（SwiftUI 的 onDrop 会丢自定义类型，见 NativeDragDrop.swift）
        // ⚠️ 用 .background 而不是 .overlay：拖放目标必须参与命中测试才能收到拖拽事件，
        // 放在上层会挡住点击（选中/双击）；放在下层则点击由上层内容处理，互不影响。
        .background(
            DropZoneOverlay(
                directory: tab.listingURL,
                resolveDestination: { windowPoint in
                    destinationFolderRow(at: windowPoint)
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
        .modifier(KeyboardHandler(state: state, tab: tab))
    }

    /// 拖放落点 → 应该投放到哪个目录（列表视图）。
    ///
    /// 输入是**窗口坐标**（左下原点），`itemFrames` 是 `.global`（左上原点），
    /// 需要翻转 y 再比对。列表的一整行就是目标，命中区不用收紧。
    private func destinationFolderRow(at windowPoint: CGPoint) -> URL {
        guard let win = tab.owner?.windowController?.window else { return tab.listingURL }
        let winTopLeft = CGPoint(x: windowPoint.x, y: win.frame.height - windowPoint.y)
        let folders = Set(tab.displayed.filter { $0.isFolderLike }.map { $0.url })
        for (url, rect) in itemFrames where folders.contains(url) {
            if rect.contains(winTopLeft) { return url }
        }
        return tab.listingURL
    }

    private func columnHeader(_ title: String, key: SortKey, width: CGFloat? = nil, align: Alignment = .leading) -> some View {
        Button {
            if tab.sortKey == key { tab.ascending.toggle() } else { tab.sortKey = key; tab.ascending = true }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(tab.sortKey == key ? Color(Theme.textPrimary) : Color(Theme.textSecondary))
                if tab.sortKey == key {
                    Image(systemName: tab.ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundColor(Color(Theme.accent))
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: width, alignment: align)
        .padding(.horizontal, 8)
    }

    private var header: some View {
        HStack(spacing: 0) {
            columnHeader("名称", key: .name)
                .frame(maxWidth: .infinity)
            columnHeader("修改日期", key: .dateModified, width: 150)
            columnHeader("种类", key: .kind, width: 120)
            columnHeader("大小", key: .size, width: 90, align: .trailing)
        }
        .frame(height: 26)
        .background(Color(Theme.chromeBg))
        .overlay(alignment: .bottom) { Rectangle().fill(Color(Theme.separator)).frame(height: 1) }
    }
}

// MARK: - 列表行

struct ListRow: View {
    let item: FileItem
    let tab: FolderTab
    let isSelected: Bool
    let isHovered: Bool
    let isRenaming: Bool
    /// 剪贴板版本号：变化时让行重绘（见 IconCell.clipboardRevision）
    var clipboardRevision: Int = 0
    @Binding var renameDraft: String
    let onRenameCommit: () -> Void
    @FocusState private var focused: Bool
    /// 防止 onSubmit 与失焦提交重复触发
    @State private var didCommit = false

    var body: some View {
        HStack(spacing: 0) {
            // 名称
            HStack(spacing: 7) {
                iconView
                    .frame(width: 18, height: 18)
                if isRenaming {
                    TextField("", text: $renameDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($focused)
                        .onSubmit {
                            didCommit = true
                            onRenameCommit()
                        }
                        // 点空白处失焦 = 确认改名（常规交互习惯）
                        .onChange(of: focused) { _, isFocused in
                            guard !isFocused, !didCommit else { return }
                            didCommit = true
                            onRenameCommit()
                        }
                        .onAppear {
                            didCommit = false
                            renameDraft = item.name
                            // 同步挂上「默认只选中文件名」的预选（焦点何时落到输入框上都不影响它）
                            RenameSelection.arm(name: item.name, isFolder: item.isFolderLike)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { focused = true }
                        }
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color(Theme.inputBg)))
                } else {
                    Text(item.name)
                        .font(.system(size: 12))
                        .foregroundColor(isSelected ? .white : Color(Theme.textPrimary))
                        .lineLimit(1)
                    if item.isSymlink {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 8))
                            .foregroundColor(isSelected ? .white.opacity(0.8) : Color(Theme.textTertiary))
                    }
                    if !item.tagColors.isEmpty {
                        HStack(spacing: 2) {
                            ForEach(item.tagColors, id: \.self) { c in
                                Circle().fill(Color(FileLoader.tagColor(c))).frame(width: 6, height: 6)
                            }
                        }
                    }
                }
            }
            // 未选中的行：只有「图标 + 文件名」这一小块可拖动 / 算"按在文件上"；
            // 行里其余地方（日期、种类、大小、空白列）留给框选 —— 列表一行占满整个宽度，
            // 如果整行都不给框选，列表模式就几乎没有地方能起框了。
            //
            // 已选中的行：**整行都可拖**（见下面那条 overlay）。这一条是用户反馈的核心问题：
            // 一行宽 1000 多点，"图标 + 名字"只占 4% 宽度，用户框选一批之后想拖走，
            // 十有八九按在行的空白列上 —— 那会被当成"重新起一个框选"，选中集合当场被
            // 替换成光标下这一行，接着一拖就只剩一个文件（"批量拖变成单文件"）。
            // 按访达的习惯：选中的项，抓哪儿都能拖走这一组。
            .overlay {
                if !isRenaming, !isSelected {
                    DragSourceOverlay(urls: { tab.dragTargets(for: item) })
                }
            }
            .background(GeometryReader { g in
                Color.clear.preference(key: ItemHitRectsKey.self, value: [g.frame(in: .global)])
            })
            .padding(.horizontal, 8)
            Spacer(minLength: 0)

            Text(item.modified == .distantPast ? "--" : Fmt.date(item.modified))
                .font(.system(size: 11.5))
                .foregroundColor(isSelected ? .white.opacity(0.9) : Color(Theme.textSecondary))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(width: 150, alignment: .leading)

            Text(shortKind)
                .font(.system(size: 11.5))
                .foregroundColor(isSelected ? .white.opacity(0.9) : Color(Theme.textSecondary))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(width: 120, alignment: .leading)

            Text(sizeText)
                .font(.system(size: 11.5))
                .foregroundColor(isSelected ? .white.opacity(0.9) : Color(Theme.textSecondary))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(width: 90, alignment: .trailing)
        }
        .frame(height: 26)
        // 整行可点：单选 / ⌘ 复选 / ⇧ 连选 / 双击打开统一由 ItemClickController 处理
        .background(ItemClickRegion(url: item.url, tab: tab))
        // 选中的行：整行都是拖拽源，几何与框选判定共用同一份（ItemHitRectsKey）。
        //
        // ⚠️ 这两条 overlay 是互斥的：选中 → 整行可拖；未选中 → 只有图标+名字可拖、
        // 空白列留给框选。所以"框选一批 → 按住其中任意一行拖走"能成立，
        // 而"从任意未选中的行起框"也照旧可用。
        .overlay {
            if !isRenaming, isSelected {
                DragSourceOverlay(urls: { tab.dragTargets(for: item) })
                    .background(GeometryReader { g in
                        Color.clear.preference(key: ItemHitRectsKey.self, value: [g.frame(in: .global)])
                    })
            }
        }
        .background(
            isSelected ? Color(Theme.selection)
                       : (isHovered ? Color(Theme.hover).opacity(0.7) : Color.clear)
        )
        // 剪切待移动：半透明（Windows 式交互）
        .opacity({ _ = clipboardRevision; return FileActions.isPendingCut(item.url) ? 0.42 : 1 }())
        .contentShape(Rectangle())
        .contextMenu { menuContent }
        // 文件夹行可以当投放目标：把别的文件拖到它身上 = 移进去
        .modifier(FolderDropIfNeeded(item: item, tab: tab))
    }

    @ViewBuilder
    private var menuContent: some View {
        // 必须传真实绑定（之前传 .constant(nil) 导致重命名完全没反应）
        // ⚠️ 传整组待操作项：框选多个后右键其中一项，剪切/复制等要作用于整组
        RowActions.contextMenu(for: menuTargets, tab: tab,
                               state: tab.owner ?? TabState(tabs: [], selectedIndex: 0),
                               renamingURL: Binding(get: { tab.renamingURL },
                                                    set: { tab.renamingURL = $0 }),
                               renameDraft: Binding(get: { tab.renameDraft },
                                                    set: { tab.renameDraft = $0 }))
    }

    /// 这次右键真正作用的项（被点项在选中集合里 → 整组；否则 → 只它自己）
    private var menuTargets: [FileItem] {
        let urls = tab.actionTargets(for: item)
        if urls.count <= 1 { return [item] }
        let wanted = Set(urls)
        let picked = tab.displayed.filter { wanted.contains($0.url) }
        return picked.isEmpty ? [item] : picked
    }

    /// 拖拽来源：拖动项在选中集合里就带走整组，否则只带它自己
    ///
    /// ⚠️ 绝对不能在这里调 syncSelectionForAction —— 它会把选中改成只选一项，
    /// 框选多个一拖就变只拖 1 个（用户实际遇到过）。
    private func dragProvider() -> NSItemProvider {
        let targets = tab.actionTargets(for: item)
        let provider = NSItemProvider(object: item.url as NSURL)
        FileActions.attachPaths(targets, to: provider)
        return provider
    }

    @ViewBuilder
    private var iconView: some View {
        if let symbol = item.symbolOverride {
            Image(systemName: symbol)
                .font(.system(size: 12.5))
                .foregroundColor(Color(red: 0.26, green: 0.58, blue: 0.94))
        } else if item.isApplication {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else if item.isFolderLike {
            Image(systemName: "folder.fill")
                .font(.system(size: 13))
                .foregroundColor(Color(red: 0.32, green: 0.66, blue: 0.96))
        } else {
            Image(systemName: IconResolver.symbol(for: item.url, isDirectory: item.isDirectory))
                .font(.system(size: 12.5))
                .foregroundColor(Color(IconResolver.accentColor(for: item.url)))
        }
    }

    private var shortKind: String {
        if item.symbolOverride != nil, !item.kind.isEmpty { return item.kind }
        if item.isApplication { return "应用程序" }
        if item.isFolderLike { return "文件夹" }
        if !item.kind.isEmpty { return item.kind }
        return item.ext.isEmpty ? "文件" : item.ext.uppercased() + " 文件"
    }

    private var sizeText: String {
        // 文件夹与应用程序包不显示大小（包的大小不再同步枚举，列出来显示 "--" 更直观）
        if item.isFolderLike || item.isPackage || item.isApplication { return "--" }
        return Fmt.fileSize(item.size)
    }
}

// 输入没变的行跳过重绘（理由同 IconCell：选中一个文件不该让整屏行都重算）
extension ListRow: Equatable {
    static func == (lhs: ListRow, rhs: ListRow) -> Bool {
        lhs.item == rhs.item
            && lhs.isSelected == rhs.isSelected
            && lhs.isHovered == rhs.isHovered
            && lhs.isRenaming == rhs.isRenaming
            && lhs.clipboardRevision == rhs.clipboardRevision
            && lhs.tab === rhs.tab
    }
}

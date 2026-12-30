import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 图标单元格
struct IconCell: View {
    /// 文件名字号（唯一出处：文本本身和格子高度都用它，改一处就够）
    static let nameFontSize: CGFloat = 11.5

    /// 两行文件名实际占的高度（含文字自身上下各 1pt 内边距）。
    ///
    /// 按字体度量算，不写死数字：字号一改这里跟着变。
    /// `IconsView` 用它推格子高度，保证格子下沿正好贴着第二行文字，不留一条空带。
    static let nameBlockHeight: CGFloat = {
        let font = NSFont.systemFont(ofSize: nameFontSize)
        let line = ceil(("测" as NSString).size(withAttributes: [.font: font]).height)
        return line * 2 + 2
    }()

    let item: FileItem
    let tab: FolderTab
    let isSelected: Bool
    let isHovered: Bool
    let iconSize: CGFloat
    let isRenaming: Bool
    /// 剪贴板状态版本号：变化时让本格重绘（半透明"待移动"状态跟着变）。
    /// ⚠️ 以前是在 IconsView 里给格子套 `.id("路径#版本")` —— 每次复制/剪切所有格子的
    /// 身份 id 全变，LazyVStack 把它们全部拆掉重建，滚动位置和懒加载状态容易乱，
    /// 表现就是"用着用着这一页的文件突然看不见了，切下标签页才回来"。
    /// 改成把版本号当普通参数传进来，身份不变、内容照常刷新。
    var clipboardRevision: Int = 0
    @Binding var renameDraft: String
    let onRenameCommit: () -> Void
    @FocusState private var fieldFocused: Bool
    /// 防止 onSubmit 与失焦提交重复触发
    @State private var didCommit = false
    /// 图片 / 视频的内容缩略图（异步生成，拿到之前先显示类型图标）
    @State private var thumbnail: NSImage?
    /// 已经为哪个「路径 + 修改时间」请求过缩略图（避免重复请求 / 失败后反复重试）
    @State private var requestedKey: String?

    private var selectedNameColor: Color {
        isSelected ? Color.white : Color(Theme.textPrimary)
    }

    /// 处于"剪切待移动"状态：半透明提示（Windows 式交互）
    private var isPendingCut: Bool {
        FileActions.isPendingCut(item.url)
    }

    private var nameBackground: Color {
        isSelected ? Color(Theme.selection) : Color.clear
    }

    private var cellBackground: Color {
        if isHovered && !isSelected {
            return Color(Theme.hover).opacity(0.6)
        }
        return Color.clear
    }

    private var helpText: String {
        if item.isFolderLike { return item.name }
        return item.name + "\n" + Fmt.fileSize(item.size)
    }

    var body: some View {
        // ⚠️ `.onDrag` 必须只挂在**图标 + 文件名**那一块，不能挂在整格上。
        // 挂在整格时，格子里的空白也算"可拖动文件"：用户从图标旁边的缝隙起拖想框选，
        // 系统拖拽会立刻接管、把鼠标事件抢走 → 表现为"框选没反应/时好时坏"（实测踩过）。
        content
            .help(helpText)
    }

    private var content: some View {
        VStack(spacing: 4) {
            // 图标：只让**图标本体**可拖（不把两侧空白算进去）
            iconArea
                .frame(height: iconSize * 0.78)
                .opacity(item.isHidden ? 0.55 : 1)
                .contentShape(Rectangle())
                // 原生拖拽（SwiftUI 的 .onDrag 会在传递中丢掉自定义类型，见 NativeDragDrop.swift）
                //
                // ⚠️ 拖拽区必须收窄到**图标本体**。这一层原来铺满整格宽度（120pt），
                // 图标两边各有 20 多点的空白也被算成"可拖动"：用户从图标旁边的缝隙起拖
                // 想框选，拖拽会话会立刻接管，整块内容区还会亮起"投放高亮"边框 ——
                // 看起来就像"从别的窗口拖文件进来"（用户反馈）。
                .overlay(
                    DragSourceOverlay(urls: { dragURLs() },
                                      clickURL: { item.url },
                                      clickTab: { tab })
                        .frame(width: iconSize * 0.86, height: iconSize * 0.78)
                        // 上报"真的可拖"的区域：框选用同一份几何，避免和拖拽抢区域
                        .background(GeometryReader { g in
                            Color.clear.preference(key: ItemHitRectsKey.self,
                                                   value: [g.frame(in: .global)])
                        })
                )
            // 文件名：同样可拖、可点
            nameArea
                .contentShape(Rectangle())
                // 文件名同理：只让文字那一块可拖，别把整行宽度都算进去
                .overlay(
                    // 可拖 / 可命中范围 = 文字本身（含文字背后那点内边距）。
                    // ⚠️ 不要再额外加 padding：名字短的时候（比如 a.txt），
                    // 加了内边距会把命中框压得比文字还窄，名字两侧反而成了"能起框"的地方，
                    // 手感很随机；不加的话命中框正好贴住文字，两侧留白稳定归框选。
                    DragSourceOverlay(urls: { dragURLs() },
                                      clickURL: { item.url },
                                      clickTab: { tab })
                        .background(GeometryReader { g in
                            Color.clear.preference(key: ItemHitRectsKey.self,
                                                   value: [g.frame(in: .global)])
                        })
                )
        }
        .frame(maxWidth: .infinity)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(cellBackground))
        // 剪切待移动：半透明（Windows 式交互）
        .opacity(cutOpacity)
        // 文件夹可以当投放目标：把别的文件拖到它身上 = 移进去
        .modifier(FolderDropIfNeeded(item: item, tab: tab))
        .contextMenu { menuContent }
        // 缩略图：格子进入可视区域后再生成（LazyVStack 不会为滚出屏幕的格子调用 onAppear）
        .onAppear { loadThumbnailIfNeeded() }
        .onChange(of: item.url) { _, _ in
            thumbnail = nil
            requestedKey = nil
            loadThumbnailIfNeeded()
        }
    }

    @ViewBuilder
    private var menuContent: some View {
        // 必须传真实绑定：之前传的是 .constant(nil)，
        // 点"重命名…"写入无效，所以完全没有反应。
        //
        // ⚠️ 传的是「整组待操作项」而不是 [item]：
        // 框选一堆后右键其中一项，菜单里的剪切/复制/压缩等要作用于整组。
        // 直接把 [item] 传进去会导致"只剪了被右键的那一个"（用户反馈过）。
        // ⚠️ menuTargets 必须是纯读的（见 FolderTab.actionTargets 的注释），
        // 否则在菜单构造期间改 @Published 会让应用卡死。
        RowActions.contextMenu(for: menuTargets, tab: tab, state: statePlaceholder,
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
        // 按显示顺序取回，保证菜单行为与顺序稳定
        let picked = tab.displayed.filter { wanted.contains($0.url) }
        return picked.isEmpty ? [item] : picked
    }

    /// 拖拽来源。
    ///
    /// 规则：拖起的那一项若在选中集合里 → 带走整组选中项；
    /// 否则先把选中状态改成只选它，再拖它一个（访达式）。
    /// 整组路径登记进 FileActions 的批次表，接收端靠 item 上的签名取回。
    /// ⚠️ 单独再给第一个 URL 做 NSItemProvider：接收端可能只认单个 file-url，
    /// 有它会保证「拖到别的应用」等场景仍然正常。
    /// 拖动这一项时应该带走哪些路径（整组选中项，或只它自己）。
    ///
    /// ⚠️ 顺序有讲究：**先按拖动前的选中集合取整组，再把高亮对齐到被拖的东西**
    /// （`FolderTab.dragTargets` 里就是这么写的）。反过来先对齐选中，框选的 5 个会缩成 1 个
    /// （"只搬 1 个"的旧事故）。这一项本来就在选中集合里时，对齐是空操作，整组不受影响。
    private func dragURLs() -> [URL] {
        tab.dragTargets(for: item)
    }

    @ViewBuilder
    private var iconArea: some View {
        ZStack {
            if let symbol = item.symbolOverride {
                // 网络位置等自定义条目：用指定符号代替默认文件夹图标
                symbolGlyph(symbol)
            } else if item.isApplication {
                Image(nsImage: SystemIcons.shared.applicationIcon(for: item.url))
                    .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: iconSize * 0.78, height: iconSize * 0.78)
            } else if item.isFolderLike {
                // macOS 原生文件夹图标（与访达一致）
                Image(nsImage: SystemIcons.shared.folderIcon(for: item.url))
                    .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: iconSize * 0.80, height: iconSize * 0.80)
            } else if let thumbnail = thumbnail {
                // 图片 / 视频：直接画内容（一眼看出是什么）
                thumbnailImage(thumbnail)
            } else {
                fileGlyph
            }
            if item.isSymlink {
                symlinkBadge
            }
        }
    }

    private var folderGlyph: some View {
        ZStack(alignment: .topLeading) {
            FolderShape()
                .fill(LinearGradient(colors: [Color(red: 0.42, green: 0.73, blue: 0.99),
                                              Color(red: 0.24, green: 0.56, blue: 0.90)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: iconSize * 0.82, height: iconSize * 0.62)
                .shadow(color: .black.opacity(0.10), radius: 1.5, x: 0, y: 1)
            FolderTabShape()
                .fill(Color(red: 0.31, green: 0.64, blue: 0.95))
                .frame(width: iconSize * 0.34, height: iconSize * 0.16)
                .offset(y: -iconSize * 0.10)
        }
    }

    private func symbolGlyph(_ symbol: String) -> some View {
        let tint = Color(red: 0.26, green: 0.58, blue: 0.94)
        let side = iconSize * 0.72
        return ZStack {
            RoundedRectangle(cornerRadius: iconSize * 0.14, style: .continuous)
                .fill(tint.opacity(0.14))
                .frame(width: side, height: side)
                .overlay(RoundedRectangle(cornerRadius: iconSize * 0.14, style: .continuous)
                    .stroke(tint.opacity(0.24), lineWidth: 1))
            Image(systemName: symbol)
                .font(.system(size: iconSize * 0.36, weight: .medium))
                .foregroundColor(tint)
        }
    }

    private var fileGlyph: some View {
        let tint = Color(IconResolver.accentColor(for: item.url))
        let side = iconSize * 0.70
        return ZStack {
            RoundedRectangle(cornerRadius: iconSize * 0.12, style: .continuous)
                .fill(tint.opacity(0.14))
                .frame(width: side, height: side)
                .overlay(RoundedRectangle(cornerRadius: iconSize * 0.12, style: .continuous)
                    .stroke(tint.opacity(0.22), lineWidth: 1))
            Image(systemName: IconResolver.symbol(for: item.url, isDirectory: false))
                .font(.system(size: iconSize * 0.30, weight: .regular))
                .foregroundColor(tint)
        }
    }

    /// 缩略图：居中裁成方形（不留白边），圆角 + 极细描边，视觉重量和 App 图标一致
    private func thumbnailImage(_ image: NSImage) -> some View {
        let side = iconSize * 0.78
        let radius = max(3, side * 0.07)
        return Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
            )
    }

    /// 这个格子要不要出缩略图。
    /// App（含替身形式的 App）、文件夹、各种"包"（.pages / .key …）都走各自的图标，
    /// 只有普通图片 / 视频文件才换成内容预览。
    private var thumbnailKind: ThumbnailStore.Kind? {
        guard !item.isApplication, !item.isFolderLike, !item.isPackage else { return nil }
        return ThumbnailStore.kind(for: item.url)
    }

    /// 请求缩略图。
    /// 键里带修改时间：文件被替换 / 编辑后重进目录会重新生成，不会一直显示旧图。
    private func loadThumbnailIfNeeded() {
        guard let kind = thumbnailKind else { return }
        let key = "\(item.url.path)|\(item.modified.timeIntervalSince1970)"
        // 文件换了（同路径、不同修改时间）：旧图立刻丢掉，避免一直显示上一版
        if requestedKey != key {
            requestedKey = key
            thumbnail = nil
        }
        guard thumbnail == nil else { return }
        let url = item.url
        // 2x 屏给 2 倍像素，缩到 100pt 左右仍然锐利；再大只是浪费内存
        let pixel = max(128, iconSize * 0.78 * 2)
        ThumbnailStore.shared.thumbnail(for: url, modified: item.modified,
                                        kind: kind, pixelSize: pixel) { image in
            // 请求发出后文件又变了 → 这张已经过期，丢掉
            guard requestedKey == key, let image = image else { return }
            thumbnail = image
        }
    }

    private var symlinkBadge: some View {
        Image(systemName: "arrow.turn.down.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(Color(Theme.textSecondary))
            .padding(3)
            .background(Circle().fill(Color(Theme.inputBg)))
            .offset(x: iconSize * 0.30, y: -iconSize * 0.28)
    }

    private var cutOpacity: Double {
        // 读一下版本号：让 SwiftUI 知道剪贴板变化时这一格需要重绘
        _ = clipboardRevision
        return isPendingCut ? 0.42 : 1.0
    }

    @ViewBuilder
    private var nameArea: some View {
        if isRenaming {
            TextField("", text: $renameDraft)
                .textFieldStyle(.plain)
                .font(.system(size: IconCell.nameFontSize))
                .multilineTextAlignment(.center)
                .focused($fieldFocused)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color(Theme.inputBg)))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(Theme.accent), lineWidth: 1.5))
                .onSubmit {
                    didCommit = true
                    onRenameCommit()
                }
                // 点空白处失焦 = 确认改名（常规交互习惯）
                .onChange(of: fieldFocused) { _, isFocused in
                    guard !isFocused, !didCommit else { return }
                    didCommit = true
                    onRenameCommit()
                }
                .onAppear {
                    didCommit = false
                    renameDraft = item.name
                    // 同步挂上「默认只选中文件名」的预选（焦点何时落到输入框上都不影响它）
                    RenameSelection.arm(name: item.name, isFolder: item.isFolderLike)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { fieldFocused = true }
                }
                .frame(maxWidth: 130)
        } else {
            Text(item.name)
                .font(.system(size: IconCell.nameFontSize))
                .foregroundColor(selectedNameColor)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(nameBackground))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // 供 contextMenu 内部使用（真正的弹窗通过父级 Binding 注入）
    private var statePlaceholder: TabState { tab.owner ?? TabState(tabs: [], selectedIndex: 0) }
}

// 只有真正影响这一格外观的输入变化时才重绘。
// 选中 / 取消选中一个文件时，列表里其它几十个格子的输入完全没变，
// 如果不做这个判断，SwiftUI 会把整屏格子连同里面的原生叠加视图全部重算一遍，
// 实测一次点击要卡 150~280ms（用户反馈"点一个文件要等一会儿右侧才有预览"就是这么来的）。
extension IconCell: Equatable {
    static func == (lhs: IconCell, rhs: IconCell) -> Bool {
        lhs.item == rhs.item
            && lhs.isSelected == rhs.isSelected
            && lhs.isHovered == rhs.isHovered
            && lhs.iconSize == rhs.iconSize
            && lhs.isRenaming == rhs.isRenaming
            && lhs.clipboardRevision == rhs.clipboardRevision
            && lhs.tab === rhs.tab
    }
}

// MARK: - 文件夹图形

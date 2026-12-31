import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 拖放接收（把文件 / 文件夹拖到目录上 = 移动进去）

/// 统一的「目录投放目标」修饰器。
///
/// 为什么单独抽出来：文件夹格子、列表行、侧边栏每一项、标签页头都需要同一套行为，
/// 各写一遍容易走样（之前只有侧边栏空白处能接，落到具体行上却被当成"加入收藏"）。
///
/// 语义（访达式）：
/// - 拖拽来源是本应用（带批次签名）→ **移动**（等同剪切粘贴，一步完成）
/// - 拖拽来源是外部程序（访达等）→ **复制**，与访达一致，不擅自搬用户文件
/// - 拖到"已经在里面"的目录 / 拖到自己的子孙目录 → 显示为不可投放，松手什么也不做
struct DropTargetModifier: ViewModifier {
    /// 投放目标目录
    let directory: URL
    /// 所属窗口状态（完成后由它统一刷新相关标签页）
    var owner: TabState? = nil
    /// 投放过后的回调（完成后才调用）
    var onFinish: ((FileActions.DropResult) -> Void)?
    /// 是否高亮（拖拽悬停中）
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(Theme.accent).opacity(isTargeted ? 0.22 : 0))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(Theme.accent).opacity(isTargeted ? 0.9 : 0), lineWidth: 2)
                    )
            )
            .onDrop(of: [.item], isTargeted: $isTargeted) { providers in
                handleDrop(providers)
            }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        // ① 首选：直接从拖拽剪贴板读（本应用内部拖拽只能从这里读到路径，
        //    NSItemProvider 那一层读不出来 —— 拖到文件夹图标上"没反应"就是这个原因）
        let drag = DragPasteboard.currentDrag()
        if !drag.urls.isEmpty {
            // 交给传输中心：后台搬运 + 进度条 + 完成提示 + 自动刷新
            let job = TransferCenter.shared.startDrop(urls: drag.urls, into: directory,
                                                      copying: !drag.isInternal,
                                                      owner: owner) { result in
                onFinish?(result)
            }
            return job != nil
        }

        guard !providers.isEmpty else { return false }

        // 本应用内部拖拽：自包含的整组路径 → 移动
        // ⚠️ 必须异步读（同步等待会与主线程互相等，死锁）
        if let withPaths = providers.first(where: {
            $0.registeredTypeIdentifiers.contains(FileActions.dragPathsType)
        }) {
            FileActions.readPaths(withPaths) { urls in
                guard let urls = urls else { return }
                let real = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
                guard !real.isEmpty else { return }
                _ = TransferCenter.shared.startDrop(urls: real, into: directory,
                                                    copying: false, owner: owner) { result in
                    onFinish?(result)
                }
            }
            return true
        }

        // 外部来源：逐个读 URL，按复制处理
        var handled = false
        let group = DispatchGroup()
        var collected: [URL] = []
        let lock = NSLock()
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            handled = true
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url = url {
                    lock.lock(); collected.append(url); lock.unlock()
                }
                group.leave()
            }
        }
        guard handled else { return false }
        group.notify(queue: .main) {
            guard !collected.isEmpty else { return }
            let real = collected.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard !real.isEmpty else { return }
            _ = TransferCenter.shared.startDrop(urls: real, into: directory,
                                                copying: true, owner: owner) { result in
                onFinish?(result)
            }
        }
        return true
    }
}

extension View {
    /// 让这个视图成为 directory 的投放目标（拖入 = 移动进去）
    func dropTarget(into directory: URL, owner: TabState? = nil,
                    onFinish: ((FileActions.DropResult) -> Void)? = nil) -> some View {
        modifier(DropTargetModifier(directory: directory, owner: owner, onFinish: onFinish))
    }
}

/// 只有「文件夹」才当投放目标。
///
/// 单独抽出来是因为 `if` 在 modifier 链里没法直接用 ——
/// 用 AnyView 包会丢掉 `onDrag` 等已有行为，所以用 ViewModifier 分支。
/// 普通文件（图片、文档）不该"接住"拖进来的东西，不做任何包装原样返回。
struct FolderDropIfNeeded: ViewModifier {
    let item: FileItem
    let tab: FolderTab

    func body(content: Content) -> some View {
        if item.isFolderLike {
            // 完成后由传输中心统一刷新源目录与目标目录的所有标签页
            content.dropTarget(into: item.url, owner: tab.owner)
        } else {
            content
        }
    }
}

/// 内容区（整个文件列表）作为投放目标：拖到空白处 = 移进当前目录。
///
/// ⚠️ 必须处理与「拖到文件夹图标上 = 移进那个文件夹」的冲突。
///
/// SwiftUI 对同一位置多个 `onDrop` 的取舍没有稳定文档保证，
/// 因此这里**不依赖层级先后**，而是用 `DropDelegate` 拿到精确落点 `info.location`，
/// 自己判断这一下是不是压在某个文件夹格子上，再分派给正确目标。
///
/// 坐标系：`info.location` 是**本视图的本地坐标**（左上原点），
/// 而格子位置 `itemFrames` 是用 `.global` 量的（本项目里 .global 实际是窗口内容坐标）。
/// 两者相差一个固定偏移，由 `viewOrigin` 传入（同样是 .global 基准）。
struct ContentDropDelegate: DropDelegate {
    let tab: FolderTab
    let state: TabState
    /// 每个格子的矩形（.global 坐标系，左上原点）
    let itemFrames: [URL: CGRect]
    /// 哪些格子是可接收投放的文件夹
    let folderURLs: Set<URL>
    /// 本视图（内容区）左上角在 .global 坐标系里的位置
    let viewOrigin: CGPoint
    /// 命中区是否要收紧到「图标+文件名」。
    /// 图标视图的格子几乎无缝，必须收紧（否则拖到缝隙也会被当成"拖进文件夹"）；
    /// 列表视图一行就是完整的目标，不需要收。
    var tightenHitArea: Bool = true

    func performDrop(info: DropInfo) -> Bool {
        // 网络位置是虚拟目录，不接受任何文件拖入
        guard !NetworkView.applies(to: tab.listingURL) else { return false }
        // 落点换算到 .global 坐标系，与 itemFrames 同基准
        let globalPoint = CGPoint(x: viewOrigin.x + info.location.x,
                                  y: viewOrigin.y + info.location.y)
        let dest = folderUnder(globalPoint) ?? tab.listingURL

        // ① 首选：直接从「拖拽专用剪贴板」读路径。
        //
        // 本应用内部的拖拽是用 AppKit 发起的（NativeDragSession），
        // 只把路径写进了拖拽剪贴板；SwiftUI 这层 NSItemProvider 里读不到它们 ——
        // 以前全靠 provider，结果就是**跨窗口拖动完全没反应**（同窗口偶尔能成）。
        // 拖拽期间 `.drag` 剪贴板一直有效，从这里读最稳。
        let drag = DragPasteboard.currentDrag()
        if !drag.urls.isEmpty {
            // 后台移动/复制：完成后传输中心自动刷新目标与源目录
            let job = TransferCenter.shared.startDrop(urls: drag.urls, into: dest,
                                                      copying: !drag.isInternal,
                                                      owner: state)
            return job != nil
        }

        // ② 兜底：老路径（provider 里带自定义类型的拖拽）
        // ⚠️ 不能只请求 `.fileURL`：那样系统只返回带 fileURL 的那份 provider，
        // 本应用的整组路径类型就取不到了（会被当成外部来源 → 复制，且只搬 1 个）。
        // 用 `.item`（public.item，根类型）拿全部 provider，再自己判断类型。
        let providers = info.itemProviders(for: [.item])
        guard !providers.isEmpty else { return false }
        return ContentDropExecutor.perform(providers, into: dest, state: state)
    }

    /// 落点上的文件夹（没有则 nil）
    ///
    /// ⚠️ 命中区必须**收紧到「图标 + 文件名」那一块**，不能用整格。
    /// 格子几乎无缝衔接，用整格判定的话，用户明明拖到两个文件夹之间的空白处，
    /// 也会被当成"拖到某个文件夹上"，文件就被塞进去了 —— 与预期相反。
    /// （本项目在框选命中判定上踩过同样的坑，规则一致：左右各收 26%、下方收 20pt）
    private func folderUnder(_ p: CGPoint) -> URL? {
        for (url, rect) in itemFrames where folderURLs.contains(url) {
            let hit = tightenHitArea
                ? rect.insetBy(dx: rect.width * 0.26, dy: 20)
                : rect
            if hit.contains(p) { return url }
        }
        return nil
    }
}

/// 真正执行投放的动作（与 delegate 分开，便于两处复用）
enum ContentDropExecutor {
    @discardableResult
    static func perform(_ providers: [NSItemProvider], into dest: URL, state: TabState) -> Bool {
        // 网络位置是虚拟目录，不接受任何文件拖入
        guard !NetworkView.applies(to: dest), dest.isFileURL else { return false }
        // ① 首选：当前拖拽剪贴板（本应用内部拖拽带着整组路径 + 移动意图；
        //    provider 那层常读不到自定义类型，会误判成外部复制甚至读不到文件）
        let drag = DragPasteboard.currentDrag()
        if !drag.urls.isEmpty {
            let job = TransferCenter.shared.startDrop(urls: drag.urls, into: dest,
                                                      copying: !drag.isInternal, owner: state)
            return job != nil
        }
        // ② 本应用发起的拖拽（旧 provider 链路）：读自包含的整组路径 → **移动**
        if let withPaths = providers.first(where: {
            $0.registeredTypeIdentifiers.contains(FileActions.dragPathsType)
        }) {
            FileActions.readPaths(withPaths) { urls in
                guard let urls = urls, !urls.isEmpty else { return }
                _ = TransferCenter.shared.startDrop(urls: urls, into: dest,
                                                    copying: false, owner: state)
            }
            return true
        }

        // 其它来源（访达等，或 provider 里没带整组路径）：读所有 file URL。
        //
        // ⚠️ 这类要按"是否本应用发起"决定 移动/复制：
        // 拖拽时我们同时放了 intent 标记，有标记就是移动。
        let isOurDrag = providers.contains { p in
            p.registeredTypeIdentifiers.contains(FileActions.dragIntentType)
        }

        var handled = false
        let group = DispatchGroup()
        var collected: [URL] = []
        let lock = NSLock()
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            handled = true
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url = url { lock.lock(); collected.append(url); lock.unlock() }
                group.leave()
            }
        }
        guard handled else { return false }
        group.notify(queue: .main) {
            guard !collected.isEmpty else { return }
            _ = TransferCenter.shared.startDrop(urls: collected, into: dest,
                                                copying: !isOurDrag, owner: state)
        }
        return true
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 拖拽发起端（原生 NSDraggingSession，不丢自定义类型）
struct DragSourceOverlay: NSViewRepresentable {
    /// 拖动开始时才求值：拿到的永远是"当前选中集合"
    let urls: () -> [URL]
    /// 同一块区域也作为"点击选中区"登记（省掉每格再挂两个 NSView）
    var clickURL: (() -> URL?)? = nil
    var clickTab: (() -> FolderTab?)? = nil

    func makeNSView(context: Context) -> NSView {
        let v = DragSourceNSView()
        v.urlsProvider = urls
        v.clickURL = clickURL
        v.clickTab = clickTab
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let v = nsView as? DragSourceNSView else { return }
        v.urlsProvider = urls
        v.clickURL = clickURL
        v.clickTab = clickTab
    }
}

final class DragSourceNSView: NSView {
    var urlsProvider: (() -> [URL])?
    var clickURL: (() -> URL?)?
    var clickTab: (() -> FolderTab?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // 透明且不参与命中：不遮挡任何下层交互
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // 把自己登记到 DragTrigger。
    //
    // 位置不再缓存：`DragTrigger` 命中时直接问视图要现算的矩形，
    // 所以这里只在"身份/内容"变化时登记一次（SwiftUI 移动视图不需要通知）。
    override func layout() {
        super.layout()
        register()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            // ⚠️ 必须注销。SwiftUI 回收格子（滚动出屏、换目录、搜索过滤）之后，
            // 这个视图就离开窗口了；登记留着的话，原来那块位置会变成"幽灵拖拽区"，
            // 用户在那里按一下拖动就会拖出一个已经不存在的文件（幽灵图标）。
            DragTrigger.shared.remove(owner: self)
            ItemClickController.shared.remove(owner: self)
        } else {
            register()
        }
    }

    deinit {
        DragTrigger.shared.remove(owner: self)
        ItemClickController.shared.remove(owner: self)
    }

    private func register() {
        guard window != nil else {
            DragTrigger.shared.remove(owner: self)
            ItemClickController.shared.remove(owner: self)
            return
        }
        guard bounds.width > 1, bounds.height > 1 else { return }
        DragTrigger.shared.add(owner: self) { [weak self] in self?.urlsProvider?() ?? [] }
        if clickURL != nil {
            ItemClickController.shared.add(owner: self,
                                          url: { [weak self] in self?.clickURL?() },
                                          tab: { [weak self] in self?.clickTab?() })
        } else {
            ItemClickController.shared.remove(owner: self)
        }
        if ProcessInfo.processInfo.environment["FX_DEBUG_DRAG"] != nil {
            NSLog("[FXDRAG] region win=%@ rect=%@", window?.title ?? "-", NSStringFromRect(convert(bounds, to: nil)))
        }
    }
}

// MARK: - 拖放目标

/// 给 SwiftUI 视图加"可接收拖放"能力（AppKit 原生）。
///
/// 用 `overlay` 铺一层透明视图接收拖拽。
/// 拖放目标不需要"点击穿透"，但需要不挡住下层点击 ——
/// 因此仅在**有拖拽进入**时才让这层参与命中测试。

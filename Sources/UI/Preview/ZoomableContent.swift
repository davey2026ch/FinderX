import AppKit
import SwiftUI

// MARK: - 可缩放预览容器
//
// 用一个原生 NSScrollView 承载内容，放大时给内容一个**真实变大的 frame**，
// 内容超出视口后滚动条必然出现（横向 + 纵向）。
//
// ⚠️ 这里踩过两个坑，都不能回退：
// 1. 曾经写成 `ScrollView { content.frame(w*zoom, h*zoom).frame(w, h).clipped() }`，
//    第二个 frame + clipped 把放大后的内容又压回视口大小并裁掉，
//    于是"放大了但没有任何滚动条，只能看到中间一块"。
// 2. SwiftUI 的 ScrollView 里放 `Image.resizable().scaledToFit()` 时，
//    图片会一直缩到容器里，内容尺寸永远等于视口 —— 也没有滚动条。
//    改用 AppKit：documentView 直接设成"放大后的尺寸"，滚动条就一定会出现。

struct ZoomableContent<Content: View>: View {
    @Binding var zoom: CGFloat
    let content: Content
    /// 内容原始比例（宽/高）。用于放大时保持比例：先按"适应窗口"算出基准尺寸，
    /// 再乘 zoom。为 0 时退回"填满视口"。
    var aspect: CGFloat = 0

    init(zoom: Binding<CGFloat>, aspect: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self._zoom = zoom
        self.aspect = aspect
        self.content = content()
    }

    var body: some View {
        ZoomableContainer(zoom: $zoom, aspect: aspect) {
            content
        }
    }
}

/// 真正干活的容器：NSScrollView + 一个"按 zoom 撑大"的宿主视图。
struct ZoomableContainer<Content: View>: NSViewRepresentable {
    @Binding var zoom: CGFloat
    var aspect: CGFloat
    let content: Content

    init(zoom: Binding<CGFloat>, aspect: CGFloat, @ViewBuilder content: () -> Content) {
        self._zoom = zoom
        self.aspect = aspect
        self.content = content()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = false      // 一直显示，用户才能发现"可以拖"
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(Color(Theme.inputBg))
        // 窗口缩放 / 面板变宽变窄时也要重新算尺寸
        scroll.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.frameChanged(_:)),
            name: NSView.frameDidChangeNotification,
            object: scroll
        )

        let host = context.coordinator.host
        host.setContent(content)
        // 先给一个非零初始尺寸，否则 documentView 会被当成"空"而完全不显示
        host.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        scroll.documentView = host

        // 首帧视口尺寸还没定，下一帧再按真实视口布局
        DispatchQueue.main.async {
            context.coordinator.layout(scroll: scroll, zoom: zoom, aspect: aspect)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.host.setContent(content)
        context.coordinator.layout(scroll: scroll, zoom: zoom, aspect: aspect)
        DispatchQueue.main.async {
            context.coordinator.layout(scroll: scroll, zoom: zoom, aspect: aspect)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        let host = FlippedHost()
        private weak var scroll: NSScrollView?
        private var lastZoom: CGFloat = 1
        private var lastAspect: CGFloat = 0

        @objc func frameChanged(_ note: Notification) {
            guard let s = scroll else { return }
            layout(scroll: s, zoom: lastZoom, aspect: lastAspect)
        }

        func layout(scroll: NSScrollView, zoom: CGFloat, aspect: CGFloat) {
            self.scroll = scroll
            self.lastZoom = zoom
            self.lastAspect = aspect
            // ⚠️ 不能用 scroll.contentSize 当视口：
            // 切换图片时滚动条状态还没更新，contentSize 会因为"上一次有滚动条"
            // 而偏小，算出来的目标框跟着错，图片就被挤成空白。
            // 用 bounds 减掉可能出现的滚动条宽度，稳定得多。
            let sbw = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            var viewport = scroll.bounds.size
            viewport.width -= sbw
            viewport.height -= sbw
            guard viewport.width > 1, viewport.height > 1 else { return }

            // "适应窗口"的基准尺寸：等比缩放到**刚好装进**视口（较紧的一侧对齐）
            var base = viewport
            if aspect > 0 {
                if viewport.width / viewport.height > aspect {
                    // 视口更宽 → 受高度限制
                    base = CGSize(width: viewport.height * aspect, height: viewport.height)
                } else {
                    // 视口更高 → 受宽度限制
                    base = CGSize(width: viewport.width, height: viewport.width / aspect)
                }
            }
            let target = CGSize(width: max(1, (base.width * zoom).rounded()),
                                height: max(1, (base.height * zoom).rounded()))

            // 放大后要能看见滚动条，尤其是**横向**的（用户反馈：放大后只有纵向，
            // 不知道还能左右拖）。
            //
            // 系统默认偏好是「滚动时才出现」的 overlay 样式，这种样式下即使
            // `autohidesScrollers = false` 也压不住 —— 滚动条平时完全不显示。
            // 所以只要内容超出视口，就切成 legacy 样式让两条滚动条常显；
            // 刚好装得下时切回 overlay，避免底下多一条没用的灰槽。
            let needsH = target.width > viewport.width + 0.5
            let needsV = target.height > viewport.height + 0.5
            let wantsBars = needsH || needsV
            let style: NSScroller.Style = wantsBars ? .legacy : .overlay
            if scroll.scrollerStyle != style {
                scroll.scrollerStyle = style
                scroll.autohidesScrollers = !wantsBars
            }

            // 内容比视口大时，documentView 必须真的是那么大，滚动条才会出现。
            //
            // ⚠️ 不要再给主机加 contentInset 玩"小图居中"：
            // 当图片很扁（比如 4:1 的宽图，目标框只有 483x121）时，
            // inset 会把内部内容区压成 0 或负高度 —— 表现为**内容区全白**。
            // 居中改由宿主自己处理（见下面的 centerContent）。
            //
            // 内容小于视口时，用一个**和外层一样大**的容器把内容居中放进去，
            // 这样滚动条不出现、内容居中，且不会把内容压扁。
            let hostSize = CGSize(width: max(target.width, viewport.width),
                                  height: max(target.height, viewport.height))
            host.frame = CGRect(origin: .zero, size: hostSize)
            host.centerContent(of: target)
        }
    }

    /// 左上原点的宿主视图（SwiftUI 视图默认按左下原点摆放，翻一下省心）
    final class FlippedHost: NSView {
        private var hosting: NSHostingView<AnyView>?
        /// 内容实际占用的区域（相对本视图左上角）；比 bounds 小的时候居中
        private var contentRect: CGRect = .zero

        override var isFlipped: Bool { true }

        func setContent<C: View>(_ view: C) {
            if let h = hosting {
                h.rootView = AnyView(view)
                return
            }
            let h = NSHostingView(rootView: AnyView(view))
            h.translatesAutoresizingMaskIntoConstraints = true
            h.autoresizingMask = []
            addSubview(h)
            hosting = h
        }

        /// target 是"图片应该占多大"，本视图的 bounds 可能更大（用来居中）
        func centerContent(of target: CGSize) {
            let x = max(0, (bounds.width - target.width) / 2)
            let y = max(0, (bounds.height - target.height) / 2)
            contentRect = CGRect(x: x, y: y, width: target.width, height: target.height)
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard contentRect.width > 0, contentRect.height > 0 else { return }
            hosting?.frame = contentRect
        }
    }
}

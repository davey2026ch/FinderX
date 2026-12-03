import AppKit
import SwiftUI

// MARK: - 窗口坐标上报
//
// SwiftUI 的 `frame(in: .global)` 和 AppKit 的 `locationInWindow` 用的是**两套坐标系**：
// 前者原点在窗口内容区左上、y 向下；后者原点在窗口左下（含标题栏）、y 向上。
// 两者之间相差多少，取决于窗口是否 `.fullSizeContentView`、标题栏多高 ——
// 一旦用固定公式（比如"内容高 - y"）去换算，标题栏一变就会整体位移几十像素，
// 表现出来的现象非常隐蔽：框选"看着点在空白处却不起框"、"点在图标上反而起框"。
//
// 这个视图把自己在**窗口坐标**里的矩形报上去，配合同一元素的 `.global` 矩形，
// 就能算出这个窗口里两套坐标的精确对应关系，不必猜。
struct WindowRectReporter: NSViewRepresentable {
    let onChange: (CGRect) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = WindowRectReportingView()
        v.onChange = onChange
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowRectReportingView)?.onChange = onChange
    }
}

final class WindowRectReportingView: NSView {
    var onChange: ((CGRect) -> Void)?
    private var lastReported: CGRect = .null

    /// 只观测，不参与任何交互
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        report()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        report()
    }

    private func report() {
        guard let win = window else { return }
        let r = convert(bounds, to: nil)      // 窗口坐标（左下原点）
        guard r.width > 1, r.height > 1 else { return }
        guard !lastReported.equalTo(r) else { return }
        lastReported = r
        onChange?(r)
    }
}

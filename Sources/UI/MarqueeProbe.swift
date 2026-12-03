import AppKit
import Foundation

/// 自检 / 排障用的几何采样器。
///
/// 正常运行时 `enabled == false`，所有入口都是空操作，不影响行为。
/// 打开后可以把「文件视图真实布局算出来的几何」和它的框选控制器取出来做断言 ——
/// 框选这类手感问题只有拿真实坐标验证才靠谱，靠手写常量测不出偏移。
enum MarqueeProbe {
    static var enabled = false

    static var hitRects: [CGRect] = []
    static var itemFrames: [URL: CGRect] = [:]
    /// 文件区在 SwiftUI `.global` 里的矩形（左上原点）
    static var viewFrame: CGRect = .zero
    /// 同一个文件区在**窗口坐标**里的矩形（左下原点）
    static var viewWindowRect: CGRect = .null

    private static var controllers: [ObjectIdentifier: MarqueeController] = [:]

    static func reset() {
        hitRects = []
        itemFrames = [:]
        viewFrame = .zero
        viewWindowRect = .null
        controllers.removeAll()
    }

    static func recordHitRects(_ rects: [CGRect]) {
        guard enabled else { return }
        hitRects = rects
    }

    static func recordItemFrames(_ frames: [URL: CGRect]) {
        guard enabled else { return }
        itemFrames = frames
    }

    static func recordViewFrame(_ frame: CGRect) {
        guard enabled else { return }
        viewFrame = frame
    }

    static func recordViewWindowRect(_ rect: CGRect) {
        guard enabled else { return }
        viewWindowRect = rect
    }

    static func register(_ controller: MarqueeController, window: NSWindow?) {
        guard enabled, let window = window else { return }
        controllers[ObjectIdentifier(window)] = controller
    }

    static func controller(for window: NSWindow) -> MarqueeController? {
        controllers[ObjectIdentifier(window)]
    }
}

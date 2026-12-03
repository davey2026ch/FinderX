import CoreGraphics
import Foundation

/// 窗口界面偏好：左侧导航栏 / 右侧预览栏是否显示、预览栏宽度。
///
/// 保存在 `~/.FinderX/config.json`（见 `Prefs` / `AppPaths`），
/// 启动时由 `TabState.init` 读回，所以「上次隐藏 → 本次启动仍然隐藏」。
///
/// ⚠️ 判断"用户有没有设置过"必须看键是否存在（`Prefs.hasKey`），
/// 不能只看读出来的 false —— 会把"第一次启动"误判成"用户把两个面板都关掉了"。
final class WindowPrefs {
    static let shared = WindowPrefs(prefs: .shared)

    enum Key {
        static let showSidebar = "showSidebar"
        static let showPreview = "showPreview"
        static let previewWidth = "previewWidth"
    }

    private let prefs: Prefs

    init(prefs: Prefs) {
        self.prefs = prefs
    }

    var showSidebar: Bool {
        get { prefs.bool(Key.showSidebar, true) }
        set { prefs.set(newValue, forKey: Key.showSidebar) }
    }

    /// 首次启动（配置里没有这个键）时**默认收起**预览栏，
    /// 用户想要就自己打开；打开后会被记住。
    var showPreview: Bool {
        get { prefs.bool(Key.showPreview, false) }
        set { prefs.set(newValue, forKey: Key.showPreview) }
    }

    /// 预览栏宽度（拖动分隔手柄时写入）
    var previewWidth: CGFloat {
        get {
            guard let d = prefs.double(Key.previewWidth), d > 0 else { return 330 }
            return CGFloat(d)
        }
        set { prefs.set(Double(newValue), forKey: Key.previewWidth) }
    }
}

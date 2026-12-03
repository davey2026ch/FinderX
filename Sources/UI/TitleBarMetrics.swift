import AppKit

/// 标签栏（标题栏那一行）的高度。
///
/// 窗口用 `.fullSizeContentView`，SwiftUI 内容铺到标题栏区域。
/// 系统标准标题栏是 32pt，用户觉得偏矮，这里放大到 1.5 倍 = 48pt。
///
/// 放大后需要保证两件事：
/// 1. 窗口内容区顶部要给系统红绿灯留出足够空间（红绿灯位置由系统固定，不会跟着变高）；
/// 2. 标签项自身高度不超过这一行，否则会被挤出、掉到下一行。
enum TitleBarMetrics {
    /// 1.5 倍于系统标准标题栏（32 * 1.5）
    static let height: CGFloat = 48

    /// 标签项自身的高度（比行高略小，留出上下呼吸）
    static let tabItemHeight: CGFloat = 38

    /// 收藏夹栏高度，同样放大 1.5 倍（原 32）
    static let favoritesBarHeight: CGFloat = 48
}

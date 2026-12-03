import SwiftUI

/// 每个文件"真正可交互"的那一块（图标 + 文件名）。
///
/// 用途：框选控制器靠它区分「按在文件上（选中 / 拖动）」和「按在空白处（起框选）」。
///
/// ⚠️ 不能让这个区域和"真正能拖动"的区域错开：
/// 以前框选用的是「整格往中间收 26%」算出来的一个矩形，而拖拽区是图标本体
/// （宽 0.86 个图标），两者差十几像素。落在这条缝里时，框选和拖拽会**同时启动**，
/// 拖拽会话一旦接管，框选就断了 —— 用户看到的就是「鼠标稍稍靠近文件，框选就不好使」。
/// 现在两边用同一份几何：可拖动的地方就不可框选，其余地方一律可以起框。
struct ItemHitRectsKey: PreferenceKey {
    static var defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

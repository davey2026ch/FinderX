import Foundation

extension Notification.Name {
    /// 剪贴板里的文件列表发生变化（剪切 / 复制 / 粘贴完成）
    static let finderxClipboardChanged = Notification.Name("com.finderx.clipboardChanged")
    /// 路径已写入剪贴板，地址栏据此显示"路径已复制"提示
    static let finderxPathCopied = Notification.Name("com.finderx.pathCopied")
    /// 预览区缩放（object 为缩放增量 CGFloat）
    static let zoomPreview = Notification.Name("com.finderx.zoomPreview")
    /// 撤销历史变化（有新的可撤销操作 / 已撤销一步）
    static let finderxUndoStackChanged = Notification.Name("com.finderx.undoStackChanged")
}

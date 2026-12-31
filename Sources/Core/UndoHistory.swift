import Foundation

/// 一步可撤销的操作。
struct UndoAction {
    /// 给用户看的名字，例如「重命名「报告.txt」」「移动 3 项」
    let title: String
    /// 反向操作（在主线程执行）
    let revert: () -> Void
}

/// 文件操作的历史记录（撤销用）。
///
/// 只保留「能可靠反做」的操作：重命名、新建、删除到废纸篓、粘贴/移动、复制、压缩。
/// 每一步都记下**反向动作**，撤销时就是把反向动作执行一次：
/// - 重命名：移回原名
/// - 新建文件夹：删掉它
/// - 移到废纸篓：从废纸篓移回来
/// - 移动 / 粘贴：把文件搬回原目录
/// - 复制 / 压缩：删掉产生的那份
///
/// 刻意**不做**：内容编辑、永久删除（无法恢复）、以及跨重启的历史。
final class UndoHistory: ObservableObject {
    static let shared = UndoHistory()

    /// 最多保留多少步（够用且不占内存）
    private static let limit = 30

    /// 用 @Published：右键菜单里的「撤销 XXX」要跟着变化
    @Published private(set) var stack: [UndoAction] = []

    var canUndo: Bool { !stack.isEmpty }

    /// 最近一步的名字（给菜单显示用）
    var lastTitle: String { stack.last?.title ?? "" }

    /// 右键菜单里那一行文字：「撤销 重命名「a.txt」」/「撤销」
    var menuTitle: String { canUndo ? "撤销 \(lastTitle)" : "撤销" }

    /// 记一步操作（后台线程传输完成时也能调用：自动切回主线程改 @Published）
    func record(_ title: String, revert: @escaping () -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.sync { [weak self] in
                self?.record(title, revert: revert)
            }
            return
        }
        stack.append(UndoAction(title: title, revert: revert))
        if stack.count > Self.limit {
            stack.removeFirst(stack.count - Self.limit)
        }
        notifyChanged()
    }

    /// 撤销最近一步；没有可撤销的返回 false
    @discardableResult
    func undo() -> Bool {
        guard let action = stack.popLast() else { return false }
        action.revert()
        notifyChanged()
        refreshAllTabs()
        return true
    }

    func clear() {
        guard !stack.isEmpty else { return }
        stack.removeAll()
        notifyChanged()
    }

    /// 撤销后所有窗口的列表都刷一遍（操作可能发生在别的标签页 / 别的窗口）
    private func refreshAllTabs() {
        for state in TabState.allLiveStates {
            for tab in state.tabs {
                tab.reload(force: true)
            }
        }
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .finderxUndoStackChanged, object: nil)
    }
}

// MARK: - 给各个文件操作准备的"反做"小工具

enum UndoSupport {
    /// 把一个文件搬回原处（原处已被占用时放弃，绝不覆盖）
    static func moveBack(_ current: URL, to original: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: current.path) else { return }
        guard !fm.fileExists(atPath: original.path) else { return }
        try? fm.createDirectory(at: original.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
        try? fm.moveItem(at: current, to: original)
    }

    /// 删掉本次操作产生的东西
    static func remove(_ urls: [URL]) {
        for u in urls { try? FileManager.default.removeItem(at: u) }
    }

    /// 从废纸篓搬回原位置
    static func restore(fromTrash trashURL: URL, to original: URL) {
        moveBack(trashURL, to: original)
    }
}

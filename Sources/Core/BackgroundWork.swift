import Foundation

/// 用于取消进行中的递归搜索（跨线程只置一个标志位，最简单也最不容易出错）
final class WorkCanceller {
    var cancelled = false
}

/// 后台 IO 用的队列。
///
/// 刻意使用**全局并发队列**，而不是自建 concurrent 队列：
/// 自建并发队列在积压时会让新任务排在旧任务后面，表现为「切换文件夹后长时间空白」。
/// 同时使用独立线程，避免主队列自身的 dispatch 限制。
enum BackgroundIO {
    static let queue: DispatchQueue = DispatchQueue.global(qos: .userInitiated)
    static let probeQueue: DispatchQueue = DispatchQueue.global(qos: .userInitiated)
}

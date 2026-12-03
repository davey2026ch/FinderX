import Foundation
import CoreServices

/// 轻量目录监听（FSEvents），用于文件夹内容变化时自动刷新
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let url: URL
    private let queue = DispatchQueue(label: "app.fswatch", qos: .utility)
    private var pending: DispatchWorkItem?
    var onChange: (() -> Void)?

    init(url: URL) { self.url = url }

    func start() {
        stop()
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info = info else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            watcher.scheduleFire()
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, callback, &context, [url.path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                          0.25, flags) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        FSEventStreamStart(s)
        stream = s
    }

    private func scheduleFire() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in
            DispatchQueue.main.async { self?.onChange?() }
        }
        pending = w
        queue.asyncAfter(deadline: .now() + 0.2, execute: w)
    }

    func stop() {
        pending?.cancel()
        pending = nil
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
        stream = nil
    }

    deinit { stop() }
}

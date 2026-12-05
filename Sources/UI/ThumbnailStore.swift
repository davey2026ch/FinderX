import AppKit
import AVFoundation
import ImageIO

/// 图标视图里用的"文件内容缩略图"（图片 / 视频）。
///
/// 为什么不用 QuickLook：QuickLook 出的是**按比例缩放、外面留白**的图，
/// 贴进 100pt 的方格会留一圈白边，看起来和访达差别很大；而且视频它常给首帧（黑屏）。
/// 这里自己做：
/// - 图片：ImageIO 直接解到目标像素（带 EXIF 方向），再由 SwiftUI 居中裁成方形
/// - 视频：AVAssetImageGenerator 取 1 秒处的画面（比首帧可靠，很多片子首帧是黑的）
///
/// 缓存：按「路径 + 修改时间 + 目标像素」做键，文件被改动会自动失效。
/// 同一文件同时被多个格子请求时只生成一次（in-flight 去重）。
final class ThumbnailStore {
    static let shared = ThumbnailStore()

    enum Kind: Equatable {
        case image
        case video
    }

    /// 生成并发上限。解码是 CPU 密集的，多开能更快铺满一屏；
    /// 但也不要超过缓存和 IO 能承受的量（8 个已经足够吃满滚动时的解码需求）。
    private static let maxConcurrent = max(4, min(8, ProcessInfo.processInfo.activeProcessorCount))

    private let cache = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(label: "com.finderx.thumbnail", qos: .userInitiated,
                                     attributes: .concurrent)
    private let permits = DispatchSemaphore(value: ThumbnailStore.maxConcurrent)
    private let lock = NSLock()
    /// 正在生成中的请求（键 → 等待回调）
    private var pending: [String: [(NSImage?) -> Void]] = [:]

    private init() {
        cache.countLimit = 800
        // 每个缩略图约 300x300 的位图 ≈ 360KB，256MB 够缓存六七百个，超出后自动淘汰
        cache.totalCostLimit = 256 * 1024 * 1024
    }

    // MARK: - 类型判断

    /// 这个文件要不要出缩略图（不是图片/视频就返回 nil）
    static func kind(for url: URL) -> Kind? {
        let ext = url.pathExtension.lowercased()
        if PreviewKind.imageExtensions.contains(ext) { return .image }
        if PreviewKind.movieExtensions.contains(ext) { return .video }
        return nil
    }

    // MARK: - 取图

    /// 取缩略图（异步，回调保证在主线程）
    /// - Parameters:
    ///   - pixelSize: 目标边长（像素）。按 2x 屏给就行，超过也没意义。
    ///   - modified: 文件修改时间，参与缓存键；文件变了就重新生成。
    func thumbnail(for url: URL, modified: Date, kind: Kind,
                   pixelSize: CGFloat,
                   completion: @escaping (NSImage?) -> Void) {
        let side = Int(pixelSize.rounded())
        let key = "\(url.path)|\(Int(modified.timeIntervalSince1970))|\(side)"
        if let hit = cache.object(forKey: key as NSString) {
            completion(hit)
            return
        }

        lock.lock()
        if pending[key] != nil {
            pending[key]?.append(completion)
            lock.unlock()
            return
        }
        pending[key] = [completion]
        lock.unlock()

        queue.async { [weak self] in
            guard let self = self else { return }
            self.permits.wait()
            let image = kind == .image
                ? Self.makeImageThumbnail(url: url, maxPixel: CGFloat(side))
                : Self.makeVideoThumbnail(url: url, maxPixel: CGFloat(side))
            self.permits.signal()

            DispatchQueue.main.async {
                if let image = image {
                    let px = max(image.size.width, image.size.height)
                    self.cache.setObject(image, forKey: key as NSString,
                                        cost: Int(px * px * 4))
                }
                self.lock.lock()
                let waiters = self.pending.removeValue(forKey: key) ?? []
                self.lock.unlock()
                for w in waiters { w(image) }
            }
        }
    }

    /// 同步版本（自检 / 需要立刻拿到图的地方用）。只走缓存或当场生成，会阻塞调用线程。
    func thumbnailNow(for url: URL, modified: Date, kind: Kind, pixelSize: CGFloat) -> NSImage? {
        let side = Int(pixelSize.rounded())
        let key = "\(url.path)|\(Int(modified.timeIntervalSince1970))|\(side)"
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let image = kind == .image
            ? Self.makeImageThumbnail(url: url, maxPixel: CGFloat(side))
            : Self.makeVideoThumbnail(url: url, maxPixel: CGFloat(side))
        if let image = image {
            let px = max(image.size.width, image.size.height)
            cache.setObject(image, forKey: key as NSString, cost: Int(px * px * 4))
        }
        return image
    }

    func clearCache() { cache.removeAllObjects() }

    // MARK: - 具体生成

    /// 图片：解到 maxPixel 的缩略图（带 EXIF 方向）
    static func makeImageThumbnail(url: URL, maxPixel: CGFloat) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 0 else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, Int(maxPixel)),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            // 少数格式（例如部分 PSD / RAW）出不了缩略图，退回整图解码一次
            guard let full = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            return NSImage(cgImage: full, size: NSSize(width: full.width, height: full.height))
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// 视频：取 1 秒处的画面；拿不到（很短/异常文件）再退回第 0 帧
    static func makeVideoThumbnail(url: URL, maxPixel: CGFloat) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        // 允许偏离请求时间取最近的关键帧 —— 否则要逐帧解码，慢很多
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        for seconds in [1.0, 0.0] {
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            if let cg = try? generator.copyCGImage(at: time, actualTime: nil) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        return nil
    }
}

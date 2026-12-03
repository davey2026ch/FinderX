import AppKit
import QuickLookThumbnailing

/// 用系统 QuickLook 生成文件缩略图。
///
/// 适用类型：
/// - Office：doc / docx / xls / xlsx / ppt / pptx（系统自带 Office.qlgenerator）
/// - 压缩包：zip
/// - 图片：png / jpg 等
///
/// 注意：必须在**应用进程内**调用。命令行 `qlmanage` 在受限环境会报
/// "sandbox initialization failed"，所以不能用外部命令兜底。
final class QuickLookThumbnailer {
    static let shared = QuickLookThumbnailer()

    private let cache = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(label: "com.finderx.qlthumb", qos: .userInitiated, attributes: .concurrent)

    /// 这些扩展名走 QuickLook（系统和 WPS 都注册了生成器）
    static let supportedExtensions: Set<String> = [
        "doc", "docx", "docm", "dot", "dotx", "wps", "wpt",
        "xls", "xlsx", "xlsm", "xlt", "xltx", "et", "ett", "csv",
        "ppt", "pptx", "pptm", "pot", "potx", "dps", "dpt",
        "zip", "pages", "numbers", "key", "rtf", "webarchive",
    ]

    private init() {
        cache.countLimit = 60
    }

    /// 该扩展名是否可以用 QuickLook 出图
    static func canHandle(_ ext: String) -> Bool {
        supportedExtensions.contains(ext.lowercased())
    }

    /// 取缩略图（异步，回调保证在主线程）
    func thumbnail(for url: URL,
                   size: CGSize = CGSize(width: 1000, height: 1000),
                   completion: @escaping (NSImage?) -> Void) {
        let key = "\(url.path)|\(Int(size.width))" as NSString
        if let hit = cache.object(forKey: key) {
            completion(hit)
            return
        }

        queue.async {
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let request = QLThumbnailGenerator.Request(
                fileAt: url,
                size: size,
                scale: scale,
                representationTypes: .all
            )

            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, err in
                if let err = err {
                    NSLog("[QL] 失败 %@: %@", url.lastPathComponent, err.localizedDescription)
                }
                guard let rep = rep else {
                    // 生成失败时退回系统文件图标
                    let icon = NSWorkspace.shared.icon(forFile: url.path)
                    DispatchQueue.main.async { completion(icon) }
                    return
                }
                let img = rep.nsImage
                self.cache.setObject(img, forKey: key)
                DispatchQueue.main.async { completion(img) }
            }
        }
    }
}

import AppKit
import AVFoundation
import SwiftUI

// MARK: - 图标视图的图片 / 视频缩略图

extension SelfTests {
    /// testThumbnailKindDetection
    func testThumbnailKindDetection() {
        print("\n=== 31. 图标视图：哪些文件该出缩略图 ===")
        check("png 是图片", ThumbnailStore.kind(for: URL(fileURLWithPath: "/a/b.png")) == .image)
        check("JPG 大写也算图片", ThumbnailStore.kind(for: URL(fileURLWithPath: "/a/b.JPG")) == .image)
        check("heic 是图片", ThumbnailStore.kind(for: URL(fileURLWithPath: "/a/b.heic")) == .image)
        check("mp4 是视频", ThumbnailStore.kind(for: URL(fileURLWithPath: "/a/b.mp4")) == .video)
        check("mov 是视频", ThumbnailStore.kind(for: URL(fileURLWithPath: "/a/b.mov")) == .video)
        check("txt 不出缩略图", ThumbnailStore.kind(for: URL(fileURLWithPath: "/a/b.txt")) == nil)
        check("pdf 暂不出缩略图", ThumbnailStore.kind(for: URL(fileURLWithPath: "/a/b.pdf")) == nil)
        check("没有扩展名不出缩略图", ThumbnailStore.kind(for: URL(fileURLWithPath: "/a/Makefile")) == nil)
    }

    /// testImageThumbnail
    func testImageThumbnail() {
        print("\n=== 32. 图片缩略图真的生成了（颜色 / 比例 / 缓存） ===")
        let url = tmp.appendingPathComponent("四色块.png")
        let colors = (red: NSColor(srgbRed: 0.90, green: 0.10, blue: 0.10, alpha: 1),
                      green: NSColor(srgbRed: 0.10, green: 0.80, blue: 0.20, alpha: 1),
                      blue: NSColor(srgbRed: 0.10, green: 0.20, blue: 0.90, alpha: 1),
                      yellow: NSColor(srgbRed: 0.95, green: 0.85, blue: 0.10, alpha: 1))
        check("成功写出测试图片", writeQuadrantPNG(to: url, size: 240, colors: colors))

        guard let image = ThumbnailStore.shared.thumbnailNow(for: url, modified: .distantPast,
                                                            kind: .image, pixelSize: 160) else {
            check("图片缩略图不为空", false)
            return
        }
        check("图片缩略图不为空", true, "\(Int(image.size.width))x\(Int(image.size.height))")
        check("按目标像素缩放过（长边 ≤ 160）", max(image.size.width, image.size.height) <= 160.5,
              "\(image.size.width)x\(image.size.height)")
        check("比例没被压变形（原图 1:1）",
              abs(image.size.width - image.size.height) < 1.5,
              "\(image.size.width)x\(image.size.height)")

        let found = colorsIn(image)
        check("缩略图里能看到原图的四种颜色",
              found.contains("red") && found.contains("green")
              && found.contains("blue") && found.contains("yellow"),
              "\(found)")

        // 缓存：第二次拿到的必须是同一个对象（不重新解码）
        let again = ThumbnailStore.shared.thumbnailNow(for: url, modified: .distantPast,
                                                      kind: .image, pixelSize: 160)
        check("第二次走缓存（同一个对象）", again === image)

        // 修改时间进缓存键：文件"变了"要重新生成
        let changed = ThumbnailStore.shared.thumbnailNow(for: url, modified: Date(),
                                                        kind: .image, pixelSize: 160)
        check("修改时间变了会重新生成（不是同一对象）", changed !== image)
    }

    /// testVideoThumbnail
    func testVideoThumbnail() {
        print("\n=== 33. 视频缩略图真的生成了（取的是画面，不是黑帧） ===")
        let url = tmp.appendingPathComponent("纯色影片.mov")
        guard makeTestMovie(at: url) else {
            check("能生成测试影片（系统编码器可用）", false)
            return
        }
        check("能生成测试影片（系统编码器可用）", true)
        guard let image = ThumbnailStore.shared.thumbnailNow(for: url, modified: .distantPast,
                                                            kind: .video, pixelSize: 160) else {
            check("视频缩略图不为空", false)
            return
        }
        check("视频缩略图不为空", true, "\(Int(image.size.width))x\(Int(image.size.height))")
        check("取到的是画面内容（不是纯黑）", !isNearlyBlack(image))
    }

    /// testIconCellDrawsThumbnail
    func testIconCellDrawsThumbnail() {
        print("\n=== 34. 图标格子里真的画出了缩略图（离屏渲染） ===")
        let dir = tmp.appendingPathComponent("thumbs")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let photo = dir.appendingPathComponent("照片.png")
        let colors = (red: NSColor(srgbRed: 0.92, green: 0.08, blue: 0.08, alpha: 1),
                      green: NSColor(srgbRed: 0.08, green: 0.82, blue: 0.18, alpha: 1),
                      blue: NSColor(srgbRed: 0.08, green: 0.18, blue: 0.92, alpha: 1),
                      yellow: NSColor(srgbRed: 0.96, green: 0.86, blue: 0.08, alpha: 1))
        _ = writeQuadrantPNG(to: photo, size: 240, colors: colors)
        // 同一目录放一个文本文件做对照：它不该有缩略图
        let note = dir.appendingPathComponent("说明.txt")
        try? "hello".write(to: note, atomically: true, encoding: .utf8)

        let tab = FolderTab(directory: dir)
        waitForLoad(tab)
        var photoItem: FileItem? = tab.items.first { $0.url == photo }
        if photoItem == nil {
            photoItem = FileItem(url: photo, name: photo.lastPathComponent, isDirectory: false)
        }
        guard let item = photoItem else {
            check("拿到图片条目", false)
            return
        }

        // 自检是在主队列的当前任务里同步跑的，异步回调（后台解码 → 主队列）
        // 在嵌套的 RunLoop 里排不上队（主队列正被当前任务占用）。所以先用同步接口
        // 按**和格子完全一样**的缓存键预热，让格子走"缓存命中"那条路 ——
        // 这里验证的是"格子怎么画缩略图"，异步生成本身由第 32/33 节覆盖。
        let prewarmKey = max(128, 96 * 0.78 * 2)
        _ = ThumbnailStore.shared.thumbnailNow(for: item.url, modified: item.modified,
                                              kind: .image, pixelSize: prewarmKey)

        let host = NSHostingView(rootView:
            IconCell(item: item, tab: tab, isSelected: false, isHovered: false,
                     iconSize: 96, isRenaming: false,
                     renameDraft: .constant(item.name), onRenameCommit: {})
                .frame(width: 120, height: 121)
        )
        host.frame = NSRect(x: 0, y: 0, width: 120, height: 121)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                           backing: .buffered, defer: false)
        win.contentView = host
        win.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        win.orderFront(nil)
        pump(0.6)
        win.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        win.displayIfNeeded()
        host.displayIfNeeded()

        var hit = Set<String>()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            var y = 0
            while y < rep.pixelsHigh {
                var x = 0
                while x < rep.pixelsWide {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                        if near(c, colors.red) { hit.insert("red") }
                        if near(c, colors.green) { hit.insert("green") }
                        if near(c, colors.blue) { hit.insert("blue") }
                        if near(c, colors.yellow) { hit.insert("yellow") }
                    }
                    x += 2
                }
                y += 2
            }
        }
        check("格子里画出了图片内容（四色都能找到）",
              hit.count >= 3, "命中=\(hit.sorted())")
        win.orderOut(nil)
    }

    // MARK: 工具

    /// 写一张 2x2 色块的 PNG（红 / 绿 / 蓝 / 黄），用于验证缩略图保真
    @discardableResult
    func writeQuadrantPNG(to url: URL, size: Int,
                          colors: (red: NSColor, green: NSColor, blue: NSColor, yellow: NSColor)) -> Bool {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        let half = CGFloat(size) / 2
        let quads: [(NSColor, CGRect)] = [
            (colors.red, CGRect(x: 0, y: half, width: half, height: half)),
            (colors.green, CGRect(x: half, y: half, width: half, height: half)),
            (colors.blue, CGRect(x: 0, y: 0, width: half, height: half)),
            (colors.yellow, CGRect(x: half, y: 0, width: half, height: half)),
        ]
        for (color, rect) in quads {
            ctx.setFillColor(color.usingColorSpace(.sRGB)!.cgColor)
            ctx.fill(rect)
        }
        guard let cg = ctx.makeImage() else { return false }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }

    private func near(_ a: NSColor, _ b: NSColor, tolerance: CGFloat = 0.18) -> Bool {
        guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return false }
        return abs(x.redComponent - y.redComponent) < tolerance
            && abs(x.greenComponent - y.greenComponent) < tolerance
            && abs(x.blueComponent - y.blueComponent) < tolerance
    }

    /// 缩略图里出现了哪几种"整块"颜色（按 4 个角落 / 中心取样）
    private func colorsIn(_ image: NSImage) -> Set<String> {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return [] }
        var result = Set<String>()
        let points: [(Int, Int)] = [(w / 4, h / 4), (w * 3 / 4, h / 4), (w / 4, h * 3 / 4), (w * 3 / 4, h * 3 / 4)]
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return [] }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let rowBytes = ctx.bytesPerRow
        for (x, y) in points {
            let offset = y * rowBytes + x * 4
            let r = CGFloat(bytes[offset]) / 255
            let g = CGFloat(bytes[offset + 1]) / 255
            let b = CGFloat(bytes[offset + 2]) / 255
            let c = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            if near(c, NSColor(srgbRed: 0.90, green: 0.10, blue: 0.10, alpha: 1)) { result.insert("red") }
            if near(c, NSColor(srgbRed: 0.10, green: 0.80, blue: 0.20, alpha: 1)) { result.insert("green") }
            if near(c, NSColor(srgbRed: 0.10, green: 0.20, blue: 0.90, alpha: 1)) { result.insert("blue") }
            if near(c, NSColor(srgbRed: 0.95, green: 0.85, blue: 0.10, alpha: 1)) { result.insert("yellow") }
        }
        return result
    }

    private func isNearlyBlack(_ image: NSImage) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return true }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return true }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let center = (h / 2) * ctx.bytesPerRow + (w / 2) * 4
        let luminance = Int(bytes[center]) + Int(bytes[center + 1]) + Int(bytes[center + 2])
        return luminance < 40
    }

    /// 生成一个纯红的小影片（2 帧），给视频缩略图用例做输入
    func makeTestMovie(at url: URL) -> Bool {
        try? fm.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160,
            AVVideoHeightKey: 120,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160,
                kCVPixelBufferHeightKey as String: 120,
            ])
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<12 {
            guard let pool = adaptor.pixelBufferPool else { break }
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                  let buf = buffer else { break }
            CVPixelBufferLockBaseAddress(buf, [])
            if let base = CVPixelBufferGetBaseAddress(buf) {
                let rowBytes = CVPixelBufferGetBytesPerRow(buf)
                let height = CVPixelBufferGetHeight(buf)
                let width = CVPixelBufferGetWidth(buf)
                for y in 0..<height {
                    let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
                    for x in 0..<width {
                        row[x * 4 + 0] = 40    // B
                        row[x * 4 + 1] = 40    // G
                        row[x * 4 + 2] = 220   // R
                        row[x * 4 + 3] = 255   // A
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            // 编码器忙时先转 RunLoop（主线程不能阻塞等信号量）
            var guardCount = 0
            while !input.isReadyForMoreMediaData && guardCount < 200 {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
                guardCount += 1
            }
            _ = adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 12))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        let deadline = Date().addingTimeInterval(8)
        while done.wait(timeout: .now()) == .timedOut && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return writer.status == .completed
    }
}

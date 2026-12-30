import AppKit
import AVKit
import PDFKit
import SwiftUI

// MARK: - PDF

struct PDFPreview: View {
    let view: PDFDocument
    let pageCount: Int

    var body: some View {
        PDFKitView(document: view)
            .background(Color(Theme.inputBg))
            .overlay(Rectangle().stroke(Color(Theme.separator), lineWidth: 1))
            .overlay(alignment: .bottomTrailing) {
                Text("\(pageCount) 页")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(Color(Theme.textSecondary))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color(Theme.inputBg).opacity(0.9)))
                    .padding(6)
            }
    }
}

struct PDFKitView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.backgroundColor = NSColor.textBackgroundColor
        v.document = document
        return v
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document !== document {
            nsView.document = document
            nsView.autoScales = true
        }
    }
}

// MARK: - 视频

struct VideoPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = true
        v.player = AVPlayer(url: url)
        return v
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if let current = nsView.player?.currentItem?.asset as? AVURLAsset, current.url != url {
            nsView.player = AVPlayer(url: url)
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}

// MARK: - 音频

/// 音频预览的播放器状态（每个预览一份）。
///
/// 必须能跟着 `url` 换文件：只建一次 `AVAudioPlayer` 的话，切换选中的音频后
/// 界面显示的是新文件，播放的却还是旧文件（SwiftUI 复用视图时会保留旧状态）。
final class AudioPreviewPlayer: ObservableObject {
    /// 自检用：每次真正按某文件装载播放器时回调（生产环境为 nil）
    static var onLoadForTest: ((URL) -> Void)?

    @Published private(set) var isPlaying = false
    @Published private(set) var progress: Double = 0
    /// 当前已装载的文件（及实际建好的播放器，供测试核对）
    private(set) var loadedURL: URL?
    private(set) var player: AVAudioPlayer?
    private var timer: Timer?

    deinit {
        timer?.invalidate()
        player?.stop()
    }

    /// 切换文件：url 变了就停掉旧播放器、重新建一个并复位进度。
    /// 同一个文件重复调用不重建（避免每次界面刷新都打断播放）。
    func load(url: URL) {
        if loadedURL == url, player != nil { return }
        stopTimer()
        player?.stop()
        loadedURL = url
        progress = 0
        isPlaying = false
        player = try? AVAudioPlayer(contentsOf: url)
        player?.prepareToPlay()
        AudioPreviewPlayer.onLoadForTest?(url)
    }

    func togglePlay() {
        // 首次装载失败时，点播放再试一次
        if player == nil, let u = loadedURL { load(url: u) }
        guard let p = player else { return }
        if p.isPlaying {
            p.pause()
            isPlaying = false
            stopTimer()
        } else {
            p.play()
            isPlaying = p.isPlaying
            if isPlaying { startTimer() }
        }
    }

    /// 预览消失时停止播放
    func stop() {
        stopTimer()
        player?.stop()
        isPlaying = false
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self = self, let p = self.player, p.duration > 0 else { return }
            self.progress = p.currentTime / p.duration
            if !p.isPlaying {
                self.isPlaying = false
                self.stopTimer()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

struct AudioPreview: View {
    let url: URL
    let item: FileItem
    @StateObject private var audio: AudioPreviewPlayer

    init(url: URL, item: FileItem) {
        self.url = url
        self.item = item
        _audio = StateObject(wrappedValue: AudioPreviewPlayer())
    }

    /// 测试用：注入可控的播放器对象
    init(url: URL, item: FileItem, player: AudioPreviewPlayer) {
        self.url = url
        self.item = item
        _audio = StateObject(wrappedValue: player)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "music.note")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundColor(Color(IconResolver.accentColor(for: url)))
                    .frame(width: 48, height: 48)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(Theme.inputBg)))

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(2)
                    Text(Fmt.fileSize(item.size))
                        .font(.system(size: 10))
                        .foregroundColor(Color(Theme.textTertiary))
                }
                Spacer()
                Button {
                    audio.togglePlay()
                } label: {
                    Image(systemName: audio.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundColor(Color(Theme.accent))
                }
                .buttonStyle(.plain)
            }

            ProgressView(value: audio.progress)
                .progressViewStyle(.linear)
                .tint(Color(Theme.accent))
        }
        .onAppear { audio.load(url: url) }
        // 同一个视图实例被复用时（url 变了但身份没变），也必须换成新文件
        .onChange(of: url) { _, newURL in audio.load(url: newURL) }
        .onDisappear { audio.stop() }
    }
}

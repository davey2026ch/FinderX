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

struct AudioPreview: View {
    let url: URL
    let item: FileItem
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var progress: Double = 0
    @State private var timer: Timer?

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
                    togglePlay()
                } label: {
                    Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundColor(Color(Theme.accent))
                }
                .buttonStyle(.plain)
            }

            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(Color(Theme.accent))
        }
        .onAppear { prepare() }
        .onDisappear { stop() }
    }

    private func prepare() {
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        player = p
    }

    private func togglePlay() {
        guard let p = player else {
            prepare()
            player?.play()
            playing = true
            startTimer()
            return
        }
        if p.isPlaying {
            p.pause()
            playing = false
            timer?.invalidate()
        } else {
            p.play()
            playing = true
            startTimer()
        }
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            guard let p = player, p.duration > 0 else { return }
            progress = p.currentTime / p.duration
            if !p.isPlaying { playing = false }
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        playing = false
    }
}

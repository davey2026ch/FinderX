import AppKit
import SwiftUI

/// 关于窗口 + 检查更新
final class AboutWindowController: NSWindowController {
    static let shared = AboutWindowController()

    private init() {
        let model = AboutModel()
        let host = NSHostingView(rootView: AboutView(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "关于 FinderX"
        window.contentView = host
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        self.model = model
    }

    required init?(coder: NSCoder) { fatalError() }

    private(set) var model: AboutModel?

    func show() {
        model?.refreshVersion()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// 关于窗口的状态
final class AboutModel: ObservableObject {
    @Published var version: String = AppVersion.version
    @Published var releaseDate: String = AppVersion.releaseDate
    @Published var status: String = ""
    @Published var checking = false
    @Published var installing = false
    @Published var available: AppRelease?

    func refreshVersion() {
        version = AppVersion.version
        releaseDate = AppVersion.releaseDate
    }

    var currentSummary: String { "版本 \(version)（\(releaseDate)）" }

    /// 检查更新
    func check() {
        guard !checking else { return }
        checking = true
        status = "正在检查…"
        // 令牌只从 ~/.FinderX/config.json 读，界面上不出现
        UpdateChecker.fetchLatest(token: UpdateChecker.configuredToken) { [weak self] result in
            guard let self = self else { return }
            self.checking = false
            switch result {
            case .success(let release):
                if UpdateChecker.isNewer(release.version, than: AppVersion.version) {
                    self.available = release
                    self.status = "发现新版本 \(release.version)（\(release.date)）"
                } else {
                    self.available = nil
                    self.status = "已是最新版本"
                }
            case .failure(let error):
                self.available = nil
                self.status = error.localizedDescription
            }
        }
    }

    /// 下载并安装
    func install() {
        guard let release = available, !installing else { return }
        installing = true
        status = "正在下载 \(release.version)…"
        UpdateInstaller.download(release) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                self.installing = false
                self.status = error.localizedDescription
            case .success(let dmg):
                self.status = "正在安装，应用会自动重新打开…"
                UpdateInstaller.installAndRelaunch(dmg: dmg) { error in
                    if let error = error {
                        self.installing = false
                        self.status = error.localizedDescription
                    }
                    // 成功时进程会退出，脚本负责替换并重开
                }
            }
        }
    }
}

struct AboutView: View {
    @ObservedObject var model: AboutModel

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable()
                .frame(width: 72, height: 72)

            Text("FinderX")
                .font(.system(size: 20, weight: .semibold))

            Text(model.currentSummary)
                .font(.system(size: 12))
                .foregroundColor(.secondary)

            if !model.status.isEmpty {
                Text(model.status)
                    .font(.system(size: 11.5))
                    .foregroundColor(model.available != nil ? Color(Theme.accent) : .secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 30)
            }

            HStack(spacing: 10) {
                if model.available != nil {
                    Button("下载并安装") { model.install() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.installing)
                } else {
                    Button("检查更新") { model.check() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.checking || model.installing)
                }
            }

            if model.installing {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(Theme.winBg))
    }
}

// MARK: - 启动后自动检查

extension AppDelegate {
    /// 每次启动 5 秒后检查一次（运行期间不再检查）
    func scheduleUpdateCheckOnLaunch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            UpdateChecker.fetchLatest(token: UpdateChecker.configuredToken) { result in
                guard case .success(let release) = result,
                      UpdateChecker.isNewer(release.version, than: AppVersion.version),
                      let download = release.downloadURL else { return }
                let alert = NSAlert()
                alert.messageText = "发现新版本 \(release.version)"
                alert.informativeText = "当前版本 \(AppVersion.version)（\(AppVersion.releaseDate)）\n"
                    + "新版本发布于 \(release.date)\n\n更新会直接替换当前应用，设置和收藏都保留。"
                alert.addButton(withTitle: "下载并安装")
                alert.addButton(withTitle: "稍后")
                if alert.runModal() == .alertFirstButtonReturn {
                    UpdateInstaller.download(release) { result in
                        if case .success(let dmg) = result {
                            UpdateInstaller.installAndRelaunch(dmg: dmg) { _ in }
                        }
                    }
                }
                _ = download
            }
        }
    }
}

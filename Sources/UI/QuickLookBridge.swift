import AppKit
import Quartz
import SwiftUI

// MARK: - 空格键 Quick Look

/// 用系统 Quick Look 面板（QLPreviewPanel）在应用内快速预览选中的文件
final class QuickLookBridge {
    static let shared = QuickLookBridge()
    private var controller: QLPanelController?

    func toggle(urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let c = controller, c.isVisible {
            c.hide()
            controller = nil
            return
        }
        let c = QLPanelController(urls: urls)
        controller = c
        c.show()
    }
}

final class QLPanelController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private(set) var urls: [URL]
    private var panel: QLPreviewPanel?

    init(urls: [URL]) {
        self.urls = urls
        super.init()
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show() {
        guard let p = QLPreviewPanel.shared() else { return }
        panel = p
        p.dataSource = self
        p.delegate = self
        p.makeKeyAndOrderFront(nil)
        p.reloadData()
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let i = max(0, min(urls.count - 1, index))
        return urls[i] as NSURL
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown && (event.keyCode == 49 || event.keyCode == 53) {
            hide()
            return true
        }
        return false
    }
}

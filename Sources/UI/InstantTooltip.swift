import AppKit
import SwiftUI

// MARK: - 即时悬浮提示
//
// 系统 .help() 要等 1~2 秒才弹，用户觉得"图标没反应"。
// 这里用一个无边框、忽略鼠标事件的浮层窗口，鼠标一进入图标**立即**显示名称，
// 离开立即消失。全局单例，所有图标共用同一个窗口，避免为每个按钮建窗口。

final class InstantTooltip {
    static let shared = InstantTooltip()

    private let panel: NSPanel
    private let label: NSTextField

    private init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 24),
                        styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary]

        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 5
        container.layer?.backgroundColor = NSColor(calibratedWhite: 0.15, alpha: 0.94).cgColor
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor(calibratedWhite: 0.35, alpha: 0.5).cgColor

        label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -9),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
        ])
        panel.contentView = container
    }

    /// 在鼠标位置下方显示提示。带一个极小延迟避免鼠标快速划过时闪烁。
    func show(_ text: String) {
        guard !text.isEmpty else { return }
        label.stringValue = text

        let padding: CGFloat = 18
        let w = min(420, (text as NSString).size(withAttributes: [.font: label.font!]).width + padding)
        var f = panel.frame
        f.size = CGSize(width: w, height: 24)
        panel.setFrame(f, display: false)

        // 鼠标位置（CG 全局坐标，左上原点）→ Cocoa 坐标（左下原点）
        let mouse = NSEvent.mouseLocation
        var x = mouse.x - w / 2
        var y = mouse.y - 34          // 放在鼠标下方
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
            let sf = screen.visibleFrame
            x = max(sf.minX + 2, min(x, sf.maxX - w - 2))
            if y < sf.minY + 4 { y = mouse.y + 20 }   // 贴底则翻到上方
            y = max(sf.minY + 4, min(y, sf.maxY - 24 - 4))
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
    }
}

// MARK: - View 修饰符

struct InstantHelpModifier: ViewModifier {
    let text: String
    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering {
                    InstantTooltip.shared.show(text)
                } else {
                    InstantTooltip.shared.hide()
                }
            }
            .onDisappear { InstantTooltip.shared.hide() }
    }
}

extension View {
    /// 鼠标一进入就显示名称，离开立即消失（替代系统 .help 的延迟）。
    func instantHelp(_ text: String) -> some View {
        modifier(InstantHelpModifier(text: text))
    }
}

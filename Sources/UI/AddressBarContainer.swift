import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 地址栏点击容器
struct AddressBarContainer<Content: View>: NSViewRepresentable {
    let isEditing: Bool
    let onClick: () -> Void
    @ViewBuilder let content: () -> Content

    final class Hosting: NSView {
        var onClick: (() -> Void)?
        private var hosting: NSHostingView<AnyView>?

        override func mouseDown(with event: NSEvent) {
            onClick?()
            super.mouseDown(with: event)
        }

        private var widthC: NSLayoutConstraint?
        private var heightC: NSLayoutConstraint?

        func setContent<V: View>(_ view: V) {
            let h = NSHostingView(rootView: AnyView(view))
            h.translatesAutoresizingMaskIntoConstraints = false
            if let old = hosting { old.removeFromSuperview() }
            addSubview(h)
            hosting = h
            widthC = h.widthAnchor.constraint(equalTo: widthAnchor)
            heightC = h.heightAnchor.constraint(equalToConstant: 27)
            NSLayoutConstraint.activate([widthC!, heightC!, h.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
    }

    func makeNSView(context: Context) -> Hosting {
        let v = Hosting()
        v.onClick = onClick
        v.setContent(content())
        return v
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Hosting, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: 27)
    }

    func updateNSView(_ nsView: Hosting, context: Context) {
        nsView.onClick = onClick
        nsView.setContent(content())
    }
}

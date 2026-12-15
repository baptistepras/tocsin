import AppKit
import SwiftUI

/// A floating panel that leaves the keyboard to the terminal (SPEC 7.1): it becomes key only when a click lands in
/// selectable text, to copy it, never for its buttons, which answer the first click. It shows on every Space, over
/// full-screen apps too.
final class BannerPanel: NSPanel {
    init(rootView: some View, onHover: @escaping (Bool) -> Void) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 96), styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        becomesKeyOnlyIfNeeded = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        let host: BannerHostingView = BannerHostingView(rootView: AnyView(rootView))
        host.onHover = onHover
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Takes the first click, and reports the pointer entering and leaving even while another app is active.
private final class BannerHostingView: NSHostingView<AnyView> {
    var onHover: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking: NSTrackingArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        area = tracking
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
    }
}

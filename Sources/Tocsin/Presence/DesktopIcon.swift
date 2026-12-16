import AppKit
import SwiftUI
import TocsinCore

/// Tocsin on the desktop (SPEC 8): its icon and the unseen badge, among the desktop icons and under every window.
/// A click opens the main window; a drag moves it, and the place is remembered.
@MainActor
final class DesktopIcon {
    private let model: AppModel
    private let open: () -> Void
    private var window: NSWindow?

    static let size: NSSize = NSSize(width: 96, height: 100)

    init(model: AppModel, open: @escaping () -> Void) {
        self.model = model
        self.open = open
    }

    /// Shows or hides the icon as the settings say.
    func update() {
        guard model.settings.desktopIcon else {
            window?.orderOut(nil)
            return
        }
        let window: NSWindow = self.window ?? makeWindow()
        self.window = window
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let window: DesktopIconWindow = DesktopIconWindow(contentRect: NSRect(origin: origin(), size: DesktopIcon.size),
                                                          styleMask: .borderless, backing: .buffered, defer: false)
        // Just above the desktop icons, so it takes clicks, and below every other window
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        let view: DesktopIconView = DesktopIconView(rootView: AnyView(DesktopIconContent(model: model)))
        view.onClick = { [weak self] in self?.open() }
        view.onMoved = { [weak self] origin in
            self?.model.update { $0.desktopIconPosition = Settings.Point(x: origin.x, y: origin.y) }
        }
        window.contentView = view
        return window
    }

    /// The remembered place if it is still on a screen, else the top right corner of the main screen.
    private func origin() -> NSPoint {
        if let saved = model.settings.desktopIconPosition {
            let frame: NSRect = NSRect(origin: NSPoint(x: saved.x, y: saved.y), size: DesktopIcon.size)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { return frame.origin }
        }
        let area: NSRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: area.maxX - DesktopIcon.size.width - 24, y: area.maxY - DesktopIcon.size.height - 24)
    }
}

private final class DesktopIconWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Tells a click from a drag: past 3 points of movement, the window follows the pointer.
private final class DesktopIconView: NSHostingView<AnyView> {
    var onClick: (() -> Void)?
    var onMoved: ((NSPoint) -> Void)?
    private var start: NSPoint = .zero
    private var startOrigin: NSPoint = .zero
    private var dragged: Bool = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation
        startOrigin = window?.frame.origin ?? .zero
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        let now: NSPoint = NSEvent.mouseLocation
        let dx: CGFloat = now.x - start.x
        let dy: CGFloat = now.y - start.y
        guard dragged || hypot(dx, dy) > 3 else { return }
        dragged = true
        window?.setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if dragged {
            if let origin = window?.frame.origin { onMoved?(origin) }
        } else {
            onClick?()
        }
    }
}

struct DesktopIconContent: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 2) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .overlay(alignment: .topTrailing) {
                    UnseenBadge(events: model.events, colors: model.settings.banners.colors)
                        .offset(x: 8, y: -4)
                }
            Text(verbatim: "Tocsin")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
        }
        .frame(width: DesktopIcon.size.width, height: DesktopIcon.size.height)
        .help(model.localizer.tr("desktop.help"))
    }
}

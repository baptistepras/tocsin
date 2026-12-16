import AppKit
import Observation
import SwiftUI
import TocsinCore

/// Sample banners for the banner settings, and the Place ghost (SPEC 10.2): a real banner on screen that the user
/// drags where banners should appear, then confirms. Confirming saves a custom position on the screen it was left on.
@MainActor
@Observable
final class BannerPlacer {
    private(set) var isPlacing: Bool = false
    /// Draws the samples; it opens no panel of its own.
    @ObservationIgnored let samples: BannerCenter
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var ghost: GhostPanel?

    static let red: String = "sample-red"
    static let orange: String = "sample-orange"
    static let yellow: String = "sample-yellow"

    init(model: AppModel) {
        self.model = model
        samples = BannerCenter(model: model, isPreview: true)
        let project: Project = Project(root: "/Users/user/project")
        let samples: [(String, String, Level, String, String)] = [
            (BannerPlacer.red, "git push origin main", .red, "git.push", "git push"),
            (BannerPlacer.orange, "npm install left-pad", .orange, "pkg.install", "npm install"),
            (BannerPlacer.yellow, "python3 scripts/train.py", .yellow, "smart.native-file-operations", "train.py:42 shutil.rmtree"),
        ]
        for (id, command, level, rule, culprit) in samples {
            var entry: JournalEntry = JournalEntry(event: .pre, call: .bash(command: command, runInBackground: false), level: level,
                                                   project: project,
                                                   context: EventContext(sessionID: "sample", toolUseID: id, cwd: project.root))
            entry.id = id
            entry.rules = [LoggedRule(RuleMatch(ruleID: rule, level: level == .orange ? .red : level, culprit: culprit))]
            if level == .orange { entry.allowedBy = ["sample"] }
            _ = self.samples.preview(entry, deadline: level == .red ? Date().addingTimeInterval(120) : nil)
        }
    }

    /// The screen banners show on: the one chosen if connected, else the main screen.
    static func screen(named name: String?) -> NSScreen? {
        NSScreen.screens.first { $0.localizedName == name } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Shows the ghost where the first banner shows now.
    func begin() {
        guard ghost == nil, let screen = BannerPlacer.screen(named: model.settings.banners.screen) else { return }
        let settings: BannerSettings = model.settings.banners
        let area: NSRect = screen.visibleFrame
        let frame: BannerRect = BannerLayout.frames(heights: [Double(settings.height)], width: Double(settings.width), counterHeight: nil,
                                                    position: settings.position, customOrigin: settings.customOrigin,
                                                    in: BannerRect(x: area.minX, y: area.minY, width: area.width, height: area.height)).banners[0]
        let panel: GhostPanel = GhostPanel(rootView: GhostView(center: samples, localizer: model.localizer))
        panel.setFrame(NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height), display: true)
        panel.orderFrontRegardless()
        ghost = panel
        isPlacing = true
    }

    /// Follows a size change, keeping the ghost's top-left corner.
    func resize() {
        guard let ghost else { return }
        let settings: BannerSettings = model.settings.banners
        let top: CGFloat = ghost.frame.maxY
        let size: NSSize = NSSize(width: CGFloat(settings.width), height: CGFloat(settings.height))
        ghost.setFrame(NSRect(x: ghost.frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    /// Saves the ghost's place as a custom position on the screen holding its center.
    func confirm() {
        guard let ghost else { return }
        let frame: NSRect = ghost.frame
        let middle: NSPoint = NSPoint(x: frame.midX, y: frame.midY)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(middle) }) ?? BannerPlacer.screen(named: nil) {
            let area: NSRect = screen.visibleFrame
            let origin: TocsinCore.Settings.Point = BannerLayout.customOrigin(
                of: BannerRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height),
                in: BannerRect(x: area.minX, y: area.minY, width: area.width, height: area.height))
            let name: String? = NSScreen.screens.count > 1 ? screen.localizedName : nil
            model.update { settings in
                settings.banners.position = .custom
                settings.banners.customOrigin = origin
                settings.banners.screen = name
            }
        }
        cancel()
    }

    func cancel() {
        ghost?.orderOut(nil)
        ghost = nil
        isPlacing = false
    }
}

/// The red sample, outlined, with a hint to drag it.
private struct GhostView: View {
    let center: BannerCenter
    let localizer: Localizer

    var body: some View {
        BannerView(id: BannerPlacer.red, center: center)
            .allowsHitTesting(false)
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
            .overlay(alignment: .bottomTrailing) {
                Label(localizer.tr("banners.place.drag"), systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.accentColor))
                    .foregroundStyle(.white)
                    .padding(8)
            }
    }
}

/// A floating panel moved by dragging anywhere in it, which never takes the keyboard.
private final class GhostPanel: NSPanel {
    init(rootView: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 96), styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        let host: DragHostingView = DragHostingView(rootView: AnyView(rootView))
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Moves its window with the pointer; its SwiftUI content gets no clicks.
private final class DragHostingView: NSHostingView<AnyView> {
    private var start: NSPoint?
    private var origin: NSPoint?

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation
        origin = window?.frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let origin else { return }
        let now: NSPoint = NSEvent.mouseLocation
        window?.setFrameOrigin(NSPoint(x: origin.x + now.x - start.x, y: origin.y + now.y - start.y))
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        origin = nil
    }
}

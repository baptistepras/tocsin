import AppKit
import Observation
import TocsinCore

/// The banners on screen (SPEC 7): one panel per visible banner, stacked in the chosen corner, and a "+N pending"
/// line. Red calls wait here for Allow or Deny, which go back to the hook on the call's connection. One timer, set
/// for the next deadline, drives expiry; with no banner, nothing runs.
@MainActor
@Observable
final class BannerCenter {
    /// What a banner shows, and for a red call, how to answer it.
    struct Content {
        let entry: JournalEntry
        var connection: IPCConnection?
    }

    private(set) var queue: BannerQueue
    private(set) var contents: [String: Content] = [:]
    private(set) var expanded: Set<String> = []
    /// Banners under the pointer: they show their close button.
    private(set) var hovered: Set<String> = []
    @ObservationIgnored let model: AppModel
    @ObservationIgnored private var panels: [String: BannerPanel] = [:]
    @ObservationIgnored private var counter: BannerPanel?
    @ObservationIgnored private var timer: Timer?

    static let counterHeight: Double = 26
    static let detailsHeight: Double = 200

    init(model: AppModel) {
        self.model = model
        queue = BannerQueue(maxVisible: model.settings.banners.maxVisible, greyDuration: BannerCenter.greyDuration(model.settings))
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// A yellow or orange call: shown for its level's duration.
    func show(_ entry: JournalEntry) {
        let banners: BannerSettings = model.settings.banners
        let seconds: Int = entry.level == .orange ? banners.orangeSeconds : banners.yellowSeconds
        add(entry, connection: nil, duration: seconds == 0 ? nil : TimeInterval(seconds), deadline: nil)
    }

    /// A red call: blocked until the user answers or the hook's time runs out.
    func ask(_ request: DecisionRequest, connection: IPCConnection) {
        add(request.entry, connection: connection, duration: nil,
            deadline: Date().addingTimeInterval(TimeInterval(request.timeoutMs) / 1000))
        if model.settings.redSound { NSSound(named: "Sosumi")?.play() }
    }

    func answer(_ id: String, allow: Bool) {
        guard queue.banner(id)?.isWaiting == true, let connection = contents[id]?.connection else { return }
        connection.send(.decision(DecisionReply(id: id, verdict: allow ? .allow : .deny)))
        dismiss(id)
    }

    /// The × button: seen. A red call still waiting goes back to the terminal at once.
    func close(_ id: String) {
        if queue.banner(id)?.isWaiting == true, let connection = contents[id]?.connection {
            connection.send(.error(id: id, reason: "its banner was closed"))
            connection.close()
        }
        dismiss(id)
    }

    func toggleDetails(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        refresh()
    }

    /// A hook's connection closed: a red call still waiting is no longer.
    func connectionClosed(_ connectionID: Int) {
        guard let id = contents.first(where: { $0.value.connection?.id == connectionID })?.key else { return }
        contents[id]?.connection = nil
        queue.hookGone(id, now: Date())
        refresh()
    }

    func settingsChanged() {
        queue.greyDuration = BannerCenter.greyDuration(model.settings)
        queue.setMaxVisible(model.settings.banners.maxVisible, now: Date())
        refresh()
    }

    private func add(_ entry: JournalEntry, connection: IPCConnection?, duration: TimeInterval?, deadline: Date?) {
        contents[entry.id] = Content(entry: entry, connection: connection)
        queue.add(id: entry.id, level: entry.level, duration: duration, deadline: deadline, now: Date())
        refresh()
    }

    private func dismiss(_ id: String) {
        queue.remove(id, now: Date())
        forget(id)
        refresh()
    }

    private func forget(_ id: String) {
        contents[id] = nil
        expanded.remove(id)
        hovered.remove(id)
    }

    private func setHovered(_ id: String, _ isHovered: Bool) {
        if isHovered { hovered.insert(id) } else { hovered.remove(id) }
        queue.setHovered(id, isHovered, now: Date())
        schedule()
    }

    private func tick() {
        for event in queue.advance(now: Date()) {
            if case .expired(let id) = event {
                model.events.markUnseen(contents[id]?.entry.ref ?? id)
                forget(id)
            }
        }
        refresh()
    }

    /// Places the panels of the visible banners, removes the others, and sets the timer.
    private func refresh() {
        let visible: [BannerQueue.Banner] = Array(queue.visible)
        let ids: Set<String> = Set(visible.map(\.id))
        for (id, panel) in panels where !ids.contains(id) {
            panel.orderOut(nil)
            panels[id] = nil
        }
        let settings: BannerSettings = model.settings.banners
        let screen: NSScreen? = NSScreen.screens.first { $0.localizedName == settings.screen } ?? NSScreen.main ?? NSScreen.screens.first
        if let screen, !visible.isEmpty {
            let area: NSRect = screen.visibleFrame
            let heights: [Double] = visible.map { Double(settings.height) + (expanded.contains($0.id) ? BannerCenter.detailsHeight : 0) }
            let frames = BannerLayout.frames(heights: heights, width: Double(settings.width),
                                             counterHeight: queue.hiddenCount > 0 ? BannerCenter.counterHeight : nil,
                                             position: settings.position, customOrigin: settings.customOrigin,
                                             in: BannerRect(x: area.minX, y: area.minY, width: area.width, height: area.height))
            for (banner, frame) in zip(visible, frames.banners) {
                let panel: BannerPanel = panels[banner.id] ?? makePanel(banner.id)
                panel.setFrame(NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height), display: true)
                panel.invalidateShadow()
                panel.orderFrontRegardless()
            }
            if let frame = frames.counter {
                let panel: BannerPanel = counter ?? BannerPanel(rootView: PendingView(center: self), onHover: { _ in })
                counter = panel
                panel.setFrame(NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height), display: true)
                panel.orderFrontRegardless()
            } else {
                counter?.orderOut(nil)
            }
        } else {
            counter?.orderOut(nil)
        }
        schedule()
    }

    private func makePanel(_ id: String) -> BannerPanel {
        let panel: BannerPanel = BannerPanel(rootView: BannerView(id: id, center: self)) { [weak self] isHovered in
            self?.setHovered(id, isHovered)
        }
        panels[id] = panel
        return panel
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard let next = queue.nextDeadline() else { return }
        let fire: Timer = Timer(fire: max(next, Date()), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        fire.tolerance = 0.05
        RunLoop.main.add(fire, forMode: .common)
        timer = fire
    }

    /// A grey banner stays like a yellow one, at least 5 s, or until closed when yellow ones do.
    private static func greyDuration(_ settings: Settings) -> TimeInterval? {
        settings.banners.yellowSeconds == 0 ? nil : TimeInterval(max(settings.banners.yellowSeconds, 5))
    }

    #if DEBUG
    /// Shows calls as banners without a hook, for `--snapshot-banners`.
    func preview(_ entry: JournalEntry, deadline: Date?, grey: Bool = false, expanded isExpanded: Bool = false, hovered isHovered: Bool = false) {
        contents[entry.id] = Content(entry: entry, connection: nil)
        queue.add(id: entry.id, level: entry.level, duration: nil, deadline: deadline, now: Date())
        if grey { queue.hookGone(entry.id, now: deadline ?? Date()) }
        if isExpanded { expanded.insert(entry.id) }
        if isHovered { hovered.insert(entry.id) }
    }
    #endif
}

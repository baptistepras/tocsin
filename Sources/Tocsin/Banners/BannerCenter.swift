import AppKit
import Observation
import TocsinCore

/// The banners on screen (SPEC 7): one panel per visible banner, stacked in the chosen corner, and a "+N pending"
/// line. Red calls wait here for Allow, Deny or Always allow (SPEC 6), which go back to the hook on the call's
/// connection; orange calls can be revoked. One timer, set for the next deadline, drives expiry; with no banner,
/// nothing runs.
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
    /// Red banners with a locked rule whose Allow was clicked once: they show its warnings, to confirm.
    private(set) var confirming: Set<String> = []
    /// Red banners showing the "Always allow" scopes, with the scope selected.
    private(set) var choosing: [String: AllowScope] = [:]
    /// Orange banners whose entries were revoked.
    private(set) var revoked: Set<String> = []
    /// A problem to show on a banner, such as an allowlist that could not be saved.
    private(set) var notes: [String: String] = [:]
    @ObservationIgnored let model: AppModel
    @ObservationIgnored private var panels: [String: BannerPanel] = [:]
    @ObservationIgnored private var counter: BannerPanel?
    @ObservationIgnored private var timer: Timer?
    /// A center that only draws sample banners inside other views: it opens no panel and answers nothing.
    @ObservationIgnored private let isPreview: Bool

    static let counterHeight: Double = 26
    static let detailsHeight: Double = 300
    static let chooserHeight: Double = 92
    static let noteHeight: Double = 18

    /// The room one warning takes: its box and the space above it. The lasting-changes text is the longest.
    static func warningHeight(_ warning: ProtectionWarning) -> Double {
        warning == .permanent ? 98 : 82
    }
    static let stopHeight: Double = 26
    static let stopChoiceHeight: Double = 20

    init(model: AppModel, isPreview: Bool = false) {
        self.model = model
        self.isPreview = isPreview
        queue = BannerQueue(maxVisible: model.settings.banners.maxVisible, greyDuration: BannerCenter.greyDuration(model.settings))
        guard !isPreview else { return }
        model.processes.onChange = { [weak self] id in self?.stopChanged(id) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// A yellow or orange call: shown for its level's duration. An orange call counts a use of its entries.
    func show(_ entry: JournalEntry) {
        if entry.level == .orange { model.allowlist.recordUse(entry.allowedBy ?? []) }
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

    /// Allow or Deny. Allowing a call with a locked rule first shows its warnings: `confirmAllow` sends it.
    func answer(_ id: String, allow: Bool) {
        guard queue.banner(id)?.isWaiting == true, let connection = contents[id]?.connection else { return }
        if allow, contents[id]?.entry.protectionWarnings.isEmpty == false, !confirming.contains(id) {
            confirming.insert(id)
            refresh()
            return
        }
        connection.send(.decision(DecisionReply(id: id, verdict: allow ? .allow : .deny)))
        dismiss(id)
    }

    func confirmAllow(_ id: String) {
        guard confirming.contains(id) else { return }
        answer(id, allow: true)
    }

    func cancelAllow(_ id: String) {
        confirming.remove(id)
        refresh()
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
        if expanded.contains(id) {
            expanded.remove(id)
        } else {
            expanded.insert(id)
            if let entry = contents[id]?.entry { model.messages.load(entry) }
        }
        refresh()
    }

    /// "Always allow…": shows the scopes, the most prudent one selected.
    func beginAlwaysAllow(_ id: String) {
        guard queue.banner(id)?.isWaiting == true, contents[id]?.entry.canAlwaysAllow == true else { return }
        choosing[id] = .exactCommand
        notes[id] = nil
        refresh()
    }

    func chooseScope(_ id: String, _ scope: AllowScope) {
        guard choosing[id] != nil else { return }
        choosing[id] = scope
    }

    func cancelAlwaysAllow(_ id: String) {
        choosing[id] = nil
        refresh()
    }

    /// Saves the entries, then allows the call, naming them so the journal records what allowed it.
    func confirmAlwaysAllow(_ id: String) {
        guard let scope = choosing[id], queue.banner(id)?.isWaiting == true, let content = contents[id],
              let connection = content.connection else { return }
        switch model.allowlist.allow(content.entry, scope: scope) {
        case .success(let ids):
            connection.send(.decision(DecisionReply(id: id, verdict: .allow, allowedBy: ids)))
            dismiss(id)
        case .failure(let failure):
            choosing[id] = nil
            notes[id] = describe(failure)
            refresh()
        }
    }

    /// Stop process: looks for the call's process and stops it. The result shows under the banner.
    func stopProcess(_ id: String) {
        guard let command = contents[id]?.entry.command else { return }
        model.processes.stop(id, command: command, known: model.tracker.process(of: id))
    }

    /// While a stop is under way or waits for the user, the banner holds still, as under the pointer.
    private func stopChanged(_ id: String) {
        guard queue.banner(id) != nil else { return }
        queue.setHovered(id, hovered.contains(id) || model.processes.states[id]?.isBusy == true, now: Date())
        refresh()
    }

    /// Revoke on an orange banner: the entries that allowed it go, from now on.
    func revoke(_ id: String) {
        guard let entry = contents[id]?.entry, !revoked.contains(id) else { return }
        switch model.allowlist.revoke(entry.allowedBy ?? []) {
        case .success:
            revoked.insert(id)
            notes[id] = nil
        case .failure(let failure):
            notes[id] = describe(failure)
        }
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
        choosing[id] = nil
        confirming.remove(id)
        revoked.remove(id)
        notes[id] = nil
    }

    private func describe(_ failure: AllowlistStore.Failure) -> String {
        switch failure {
        case .damaged(let reason): model.localizer.tr("allow.damaged", reason)
        case .refused: model.localizer.tr("allow.refused")
        case .notSaved(let reason): model.localizer.tr("allow.not-saved", reason)
        }
    }

    /// A banner's height: the setting, plus the details, the scopes and a note when they show.
    private func height(of banner: BannerQueue.Banner) -> Double {
        var height: Double = Double(model.settings.banners.height)
        if expanded.contains(banner.id) { height += BannerCenter.detailsHeight }
        if choosing[banner.id] != nil && banner.isWaiting { height += BannerCenter.chooserHeight }
        if notes[banner.id] != nil { height += BannerCenter.noteHeight }
        if confirming.contains(banner.id) && banner.isWaiting {
            height += (contents[banner.id]?.entry.protectionWarnings ?? []).map(BannerCenter.warningHeight).reduce(0, +)
        }
        switch model.processes.states[banner.id] {
        case .choosing(let options): height += BannerCenter.stopHeight + Double(options.count) * BannerCenter.stopChoiceHeight
        case .some: height += BannerCenter.stopHeight
        case nil: break
        }
        return height
    }

    private func setHovered(_ id: String, _ isHovered: Bool) {
        if isHovered { hovered.insert(id) } else { hovered.remove(id) }
        queue.setHovered(id, isHovered || model.processes.states[id]?.isBusy == true, now: Date())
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
        guard !isPreview else { return }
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
            let heights: [Double] = visible.map(height(of:))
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

    /// Shows calls as banners without a hook, in a preview center (the banner settings, `--snapshot-banners`).
    func preview(_ entry: JournalEntry, deadline: Date?, grey: Bool = false, expanded isExpanded: Bool = false,
                 hovered isHovered: Bool = false, choosing scope: AllowScope? = nil, message: String? = nil,
                 confirming isConfirming: Bool = false) -> Double {
        contents[entry.id] = Content(entry: entry, connection: nil)
        queue.add(id: entry.id, level: entry.level, duration: nil, deadline: deadline, now: Date())
        if grey { queue.hookGone(entry.id, now: deadline ?? Date()) }
        if isExpanded { expanded.insert(entry.id) }
        if isHovered { hovered.insert(entry.id) }
        choosing[entry.id] = scope
        if isConfirming { confirming.insert(entry.id) }
        #if DEBUG
        model.messages.preview(entry.id, message.map(ClaudeMessage.found))
        #endif
        return queue.banner(entry.id).map(height(of:)) ?? 0
    }
}

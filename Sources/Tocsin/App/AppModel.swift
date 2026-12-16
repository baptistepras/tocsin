import Foundation
import Observation
import TocsinCore

/// The main window's pages, in sidebar order.
enum MainPage: Hashable {
    case general, history, running, filesAndWeb, allowed, rules, banners, logs
}

/// The app's state shared by its windows: the settings, saved to `settings.json` on each change, the strings, and
/// the calls heard from the hook.
@MainActor
@Observable
final class AppModel {
    let layout: StorageLayout
    private(set) var settings: Settings
    /// Why `settings.json` could not be read or written, shown to the user; nil when all is well.
    private(set) var settingsProblem: String?
    let localizer: Localizer
    let events: EventStore
    let history: HistoryStore
    let allowlist: AllowlistStore
    let rules: RulesStore
    let processes: ProcessStopper
    let tracker: ProcessTracker
    let claudeProcesses: ClaudeProcesses
    /// The main window's page.
    var mainPage: MainPage = .general
    /// Whether the main window shows on screen: the Running page scans only then.
    var isMainWindowVisible: Bool = false
    let messages: ClaudeMessages = ClaudeMessages()
    /// Why the socket could not be opened, so no command reaches the app; nil when it listens.
    var serverProblem: String?
    /// Called after each change, with the old and new settings, for what lies outside SwiftUI (menus, Dock).
    @ObservationIgnored var onSettingsChange: ((Settings, Settings) -> Void)?
    @ObservationIgnored private let files: TocsinFiles
    /// The banner samples and the Place ghost of the banner settings, made on first use.
    @ObservationIgnored private(set) lazy var placer: BannerPlacer = BannerPlacer(model: self)

    init(layout: StorageLayout) {
        self.layout = layout
        files = TocsinFiles(layout: layout)
        let loaded: Loaded<Settings> = files.loadSettings()
        settings = loaded.value
        settingsProblem = loaded.issue
        localizer = Localizer(language: .resolved(chosen: loaded.value.language))
        events = EventStore(layout: layout)
        history = HistoryStore(events: events)
        allowlist = AllowlistStore(layout: layout)
        rules = RulesStore(layout: layout)
        let scanner: DarwinProcessScanner = DarwinProcessScanner()
        processes = ProcessStopper(scanner: scanner)
        tracker = ProcessTracker(scanner: scanner, store: events)
        claudeProcesses = ClaudeProcesses(scanner: scanner, tracker: tracker)
    }

    /// The language shown: the one chosen, else the system's.
    var language: Settings.Language {
        Settings.Language.resolved(chosen: settings.language)
    }

    /// Deletes the journal months past the retention, off the main thread.
    func pruneLogs() async {
        let store: JournalStore = JournalStore(layout: layout)
        let months: Int = settings.logs.retentionMonths
        _ = await Task.detached(priority: .utility) { try? store.prune(retentionMonths: months) }.value
    }

    /// Applies a change and saves it. When saving fails, the change still applies until the app quits.
    func update(_ change: (inout Settings) -> Void) {
        var updated: Settings = settings
        change(&updated)
        guard updated != settings else { return }
        let old: Settings = settings
        settings = updated
        do {
            try files.save(updated)
            settingsProblem = nil
        } catch {
            settingsProblem = "\(error)"
        }
        localizer.language = language
        onSettingsChange?(old, updated)
    }
}

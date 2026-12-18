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
    /// Whether Tocsin's hooks are in Claude Code's settings, and installing them.
    let hooks: HookSetup
    /// Why opening at login could not be changed; nil when all is well.
    var loginItemProblem: String?
    /// Why the last journal maintenance failed, for the Logs page; nil when it went well.
    var logsProblem: String?
    private(set) var isMaintainingLogs: Bool = false
    @ObservationIgnored private var maintainLogsAgain: Bool = false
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
        hooks = HookSetup(layout: layout)
    }

    /// The language shown: the one chosen, else the system's.
    var language: Settings.Language {
        Settings.Language.resolved(chosen: settings.language)
    }

    /// Splits, compresses and deletes journals as the log settings say, off the main thread. A request made while
    /// a pass runs starts one more pass after it, with the settings of that time.
    func maintainLogs() async {
        guard !isMaintainingLogs else { return maintainLogsAgain = true }
        isMaintainingLogs = true
        repeat {
            maintainLogsAgain = false
            let store: JournalStore = JournalStore(layout: layout)
            let logs: LogSettings = settings.logs
            let report: JournalMaintenanceReport = await Task.detached(priority: .utility) { store.maintain(logs) }.value
            logsProblem = report.failures.isEmpty ? nil : report.failures.joined(separator: "; ")
        } while maintainLogsAgain
        isMaintainingLogs = false
    }

    /// Registers or unregisters the login item, and keeps the setting as macOS reports it.
    func setLaunchAtLogin(_ on: Bool) {
        loginItemProblem = LoginItem.set(on)
        update { $0.launchAtLogin = LoginItem.isAvailable ? LoginItem.isOn : on }
    }

    /// The login item can be removed in System Settings: the setting follows what macOS reports.
    func syncLoginItem() {
        guard LoginItem.isAvailable, settings.onboardingCompleted else { return }
        update { $0.launchAtLogin = LoginItem.isOn }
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

import AppKit
import SwiftUI
import TocsinCore

/// The main window, created on first use and kept when closed: the general settings, the history, what still runs,
/// the file and web calls, the always allowed list, the rules, and the banner and log settings. It opens on General.
/// While it is the key window, alerts count as seen.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let events: EventStore
    private let model: AppModel

    init(model: AppModel) {
        events = model.events
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init()
        window.title = "Tocsin"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: MainView(model: model))
        if !window.setFrameUsingName("Main") { window.center() }
        window.setFrameAutosaveName("Main")
    }

    var isVisible: Bool { window.isVisible }

    func show() {
        model.isMainWindowVisible = true
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        events.isWatched = true
    }

    func windowDidResignKey(_ notification: Notification) {
        events.isWatched = false
    }

    func windowWillClose(_ notification: Notification) {
        events.isWatched = false
        model.isMainWindowVisible = false
    }

    /// Hidden, minimized, on another Space or covered: the Running page stops scanning.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        model.isMainWindowVisible = window.occlusionState.contains(.visible)
    }
}

private struct MainView: View {
    let model: AppModel
    /// A command the Rules page tests on appearance, for the debug snapshot.
    private let sampleCommand: String?

    init(model: AppModel, sampleCommand: String? = nil) {
        self.model = model
        self.sampleCommand = sampleCommand
    }

    var body: some View {
        let localizer: Localizer = model.localizer
        let page: Binding<MainPage> = Binding(get: { model.mainPage }, set: { model.mainPage = $0 })
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                SidebarRow(title: localizer.tr("main.general"), symbol: "gearshape", page: .general, selection: page)
                SidebarRow(title: localizer.tr("main.history"), symbol: "clock", page: .history, selection: page)
                SidebarRow(title: localizer.tr("main.running", model.tracker.running.count + model.claudeProcesses.others.count),
                           symbol: "play.circle", page: .running, selection: page)
                SidebarRow(title: localizer.tr("main.files-web"), symbol: "doc.text.magnifyingglass", page: .filesAndWeb, selection: page)
                SidebarRow(title: localizer.tr("main.allowed"), symbol: "checkmark.shield", page: .allowed, selection: page)
                SidebarRow(title: localizer.tr("main.rules"), symbol: "list.bullet.rectangle", page: .rules, selection: page)
                Divider().padding(.vertical, 6)
                SidebarRow(title: localizer.tr("main.banners"), symbol: "rectangle.stack", page: .banners, selection: page)
                SidebarRow(title: localizer.tr("main.logs"), symbol: "tray.full", page: .logs, selection: page)
                Spacer()
            }
            .padding(10)
            .frame(width: 190)
            .background(.regularMaterial)
            Divider()
            VStack(spacing: 0) {
                problems(localizer: localizer)
                switch model.mainPage {
                case .general: GeneralView(model: model)
                case .history: HistoryView(model: model, history: model.history, onlyFilesAndWeb: false)
                case .running: RunningView(model: model)
                case .filesAndWeb: HistoryView(model: model, history: model.history, onlyFilesAndWeb: true)
                case .allowed: AllowedView(model: model)
                case .rules: RulesView(model: model, sampleCommand: sampleCommand)
                case .banners: BannerSettingsView(model: model)
                case .logs: LogsView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 820, minHeight: 480)
        .environment(\.locale, Locale(identifier: model.language.rawValue))
    }

    @ViewBuilder
    private func problems(localizer: Localizer) -> some View {
        if let problem = model.serverProblem {
            Label(localizer.tr("main.server-problem", problem), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
        if let problem = model.settingsProblem {
            Label(localizer.tr("settings.problem", problem), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
        }
    }
}

/// One page in the sidebar.
private struct SidebarRow: View {
    let title: String
    let symbol: String
    let page: MainPage
    @Binding var selection: MainPage

    var body: some View {
        Button { selection = page } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(selection == page ? Color.primary.opacity(0.1) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The general settings (SPEC 10.1): language, where Tocsin shows, and protections off.
private struct GeneralView: View {
    let model: AppModel

    var body: some View {
        let localizer: Localizer = model.localizer
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Tocsin").font(.title2.bold())
                        Text(localizer.tr("main.version", Tocsin.version)).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Picker(localizer.tr("settings.language"), selection: Binding(
                    get: { model.language },
                    set: { language in model.update { $0.language = language } }
                )) {
                    ForEach(Settings.Language.allCases, id: \.self) { language in
                        Text(verbatim: language.nativeName).tag(language)
                    }
                }
                Toggle(isOn: Binding(
                    get: { model.settings.dockIcon },
                    set: { shown in model.update { $0.dockIcon = shown } }
                )) {
                    Text(localizer.tr("settings.dock-icon"))
                    if !model.settings.dockIcon {
                        Text(localizer.tr("settings.dock-icon.hint"))
                    }
                }
                Toggle(localizer.tr("settings.desktop-icon"), isOn: Binding(
                    get: { model.settings.desktopIcon },
                    set: { shown in model.update { $0.desktopIcon = shown } }
                ))
                Toggle(localizer.tr("settings.menu-bar-icon"), isOn: Binding(
                    get: { model.settings.menuBarIcon },
                    set: { shown in model.update { $0.menuBarIcon = shown } }
                ))
            }
            Section {
                Toggle(isOn: Binding(
                    get: { model.settings.protectionsOff },
                    set: { off in model.update { $0.protectionsOff = off } }
                )) {
                    Text(localizer.tr("settings.protections-off"))
                    Text(localizer.tr("settings.protections-off.hint"))
                }
                if model.settings.protectionsOff {
                    Label(localizer.tr("settings.protections-off.warning"), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color(nsColor: .systemRed))
                }
            }
        }
        .formStyle(.grouped)
    }
}

#if DEBUG
extension MainWindow {
    /// `Tocsin --snapshot-main <file.png> [--dark] [--fr] [--allowed|--files|--rules|--banners|--logs|--general] [--height N]`,
    /// in a debug build:
    /// draws the main window with sample calls (the history, else the page asked for) into an image, without opening
    /// anything on screen. The rules page moves git push to yellow and tests it.
    static func snapshot(arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: "--snapshot-main"), index + 1 < arguments.count else { return false }
        NSApplication.shared.appearance = NSAppearance(named: arguments.contains("--dark") ? .darkAqua : .aqua)
        let root: String = NSTemporaryDirectory() + "tocsin-snapshot-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: root) }
        let model: AppModel = AppModel(layout: StorageLayout(root: root))
        if arguments.contains("--fr") { model.update { $0.language = .french } }
        let samples: [(String, Level, String, TimeInterval)] = [
            ("git push origin main", .red, "/Users/user/Tocsin", -60),
            ("npm install left-pad", .orange, "/Users/user/site", -600),
            ("python3 scripts/train.py --epochs 40", .yellow, "/Users/user/ml", -3600),
            ("ls -la Sources", .normal, "/Users/user/Tocsin", -7200),
            ("swift test --filter HistoryTests", .yellow, "/Users/user/Tocsin", -90000),
        ]
        for (index, sample) in samples.enumerated() {
            let context: EventContext = EventContext(sessionID: "session-\(index % 2)", toolUseID: "t\(index)", cwd: sample.2)
            var entry: JournalEntry = JournalEntry(event: .pre, call: .bash(command: sample.0, runInBackground: false), level: sample.1,
                                                   project: Project(root: sample.2), context: context,
                                                   at: Date().addingTimeInterval(sample.3))
            entry.id = "t\(index)"
            if sample.1 == .red { entry.rules = [LoggedRule(RuleMatch(ruleID: "git.push", level: .red, culprit: "git push"))] }
            model.events.receive(entry)
            var decision: JournalEntry = entry.followUp(.decision, at: entry.timestamp.addingTimeInterval(2))
            decision.decision = .allow
            if sample.1 == .red { model.events.receive(decision) }
            var post: JournalEntry = entry.followUp(.post, at: entry.timestamp.addingTimeInterval(3))
            post.exitCode = index == 2 ? 1 : 0
            model.events.receive(post)
        }
        if let push = model.events.recent(10).first(where: { $0.level == .red }) {
            _ = model.allowlist.allow(push.entry, scope: .exactCommand)
            var remove: JournalEntry = push.entry
            remove.command = "rm -rf build"
            remove.rules = [LoggedRule(RuleMatch(ruleID: "fs.rm", level: .red, culprit: "rm"))]
            if case .success(let ids) = model.allowlist.allow(remove, scope: .ruleInProject) { model.allowlist.recordUse(ids) }
        }
        let edit: JournalEntry = JournalEntry(event: .pre, call: .fileEdit(tool: "Edit", path: "/Users/user/Tocsin/README.md"), level: .normal,
                                              project: Project(root: "/Users/user/Tocsin"),
                                              context: EventContext(sessionID: "session-0", toolUseID: "edit", cwd: "/Users/user/Tocsin"))
        model.events.receive(edit)
        let pages: [(String, MainPage)] = [("--allowed", .allowed), ("--files", .filesAndWeb), ("--rules", .rules),
                                           ("--banners", .banners), ("--logs", .logs), ("--general", .general)]
        let page: MainPage = pages.first { arguments.contains($0.0) }?.1 ?? .history
        model.mainPage = page
        if page == .rules { model.rules.draft.move("git.push", to: .yellow) }
        let height: CGFloat = arguments.firstIndex(of: "--height").flatMap { arguments.indices.contains($0 + 1) ? Double(arguments[$0 + 1]) : nil }
            .map { CGFloat($0) } ?? 520
        let host: NSHostingView = NSHostingView(rootView: MainView(model: model, sampleCommand: page == .rules ? "git push --force" : nil)
            .frame(width: 980, height: height))
        host.frame = NSRect(x: 0, y: 0, width: 980, height: height)
        let window: NSWindow = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return true }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arguments[index + 1]))
        return true
    }
}
#endif

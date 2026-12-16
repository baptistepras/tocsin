import AppKit
import SwiftUI
import TocsinCore

/// The main window, created on first use and kept when closed. Its content is a placeholder until phase 7 brings
/// the history and the full settings: the language and Dock icon settings, and the recent calls. While it is the
/// key window, alerts count as seen.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let events: EventStore

    init(model: AppModel) {
        events = model.events
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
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
    }
}

private struct MainView: View {
    let model: AppModel
    @State private var showsRunning: Bool = false

    var body: some View {
        let localizer: Localizer = model.localizer
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Tocsin").font(.title.bold())
                    Text(localizer.tr("main.version", Tocsin.version)).foregroundStyle(.secondary)
                }
            }
            Text(localizer.tr("main.in-development"))
                .fixedSize(horizontal: false, vertical: true)
            if let problem = model.serverProblem {
                Label(localizer.tr("main.server-problem", problem), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
            if let problem = model.settingsProblem {
                Label(localizer.tr("settings.problem", problem), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Form {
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
                Section {
                    let calls: [CallRecord] = showsRunning ? model.tracker.running : model.events.recent(100)
                    if calls.isEmpty {
                        Text(showsRunning ? localizer.tr("main.running.empty") : localizer.tr("main.recent.empty")).foregroundStyle(.secondary)
                    }
                    ForEach(calls) { call in
                        CallRow(call: call, colors: model.settings.banners.colors, localizer: localizer, model: model)
                    }
                } header: {
                    Picker(selection: $showsRunning) {
                        Text(localizer.tr("main.recent")).tag(false)
                        Text(localizer.tr("main.running", model.tracker.running.count)).tag(true)
                    } label: {
                        EmptyView()
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            .formStyle(.grouped)
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 440, alignment: .topLeading)
        .environment(\.locale, Locale(identifier: model.language.rawValue))
    }
}

/// One call: its level, time, project and what it ran or touched, then how it ended.
private struct CallRow: View {
    let call: CallRecord
    let colors: LevelColors
    let localizer: Localizer
    let model: AppModel
    @State private var isExpanded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            line
                .contentShape(Rectangle())
                .onTapGesture {
                    isExpanded.toggle()
                    if isExpanded { model.messages.load(call.entry) }
                }
            if isExpanded {
                CallDetails(entry: call.entry, message: model.messages[call.id], colors: colors, localizer: localizer, scrolls: false)
                    .padding(.leading, 16)
            }
            if let state = model.processes.states[call.id] {
                StopResult(state: state, color: color, localizer: localizer,
                           choose: { model.processes.choose(call.id, $0) }, force: { model.processes.force(call.id) })
                    .padding(.leading, 16)
            }
        }
    }

    private var line: some View {
        let entry: JournalEntry = call.entry
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 10)
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(call.timestamp, format: .dateTime.hour().minute().second())
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if let project = entry.projectName {
                Text(verbatim: project).foregroundStyle(.secondary)
            }
            Text(verbatim: entry.command ?? entry.filePath ?? entry.url ?? entry.query ?? entry.toolName)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if let status {
                Text(status).foregroundStyle(.secondary)
            }
            if model.processes.states[call.id] == nil, model.tracker.canStop(call, entry: entry), let command = entry.command {
                Button(localizer.tr("process.stop")) {
                    model.processes.stop(call.id, command: command, known: model.tracker.process(of: call.id))
                }
                    .controlSize(.small)
            }
        }
    }

    private var color: Color { Color(level: call.level, colors: colors) }

    private var status: String? {
        if let code = call.post?.exitCode, code != 0 { return localizer.tr("call.failed", code) }
        switch call.decision?.decision {
        case .allow where call.decision?.decisionSource == .protectionsOff: return localizer.tr("decision.not-blocked")
        case .allow: return localizer.tr("decision.allow")
        case .deny: return localizer.tr("decision.deny")
        case .ask: return localizer.tr("decision.ask")
        case .notExecuted: return localizer.tr("decision.not-executed")
        case nil: return nil
        }
    }
}

extension Color {
    /// `#RRGGBB`, as the settings store colors; grey for anything else.
    init(hex: String) {
        guard hex.count == 7, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else {
            self = .gray
            return
        }
        self.init(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

extension Color {
    /// A level's color from the settings; normal is a faint grey.
    init(level: Level, colors: LevelColors) {
        switch level {
        case .red: self.init(hex: colors.red)
        case .orange: self.init(hex: colors.orange)
        case .yellow: self.init(hex: colors.yellow)
        case .normal: self = Color.secondary.opacity(0.4)
        }
    }
}

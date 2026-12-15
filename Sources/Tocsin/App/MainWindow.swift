import AppKit
import SwiftUI
import TocsinCore

/// The main window, created on first use and kept when closed. Its content is a placeholder until phase 7 brings
/// the history and the full settings; it already holds the language and Dock icon settings.
@MainActor
final class MainWindow {
    private let window: NSWindow

    init(model: AppModel) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.title = "Tocsin"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainView(model: model))
        if !window.setFrameUsingName("Main") { window.center() }
        window.setFrameAutosaveName("Main")
    }

    var isVisible: Bool { window.isVisible }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }
}

private struct MainView: View {
    let model: AppModel

    var body: some View {
        let localizer: Localizer = model.localizer
        VStack(alignment: .leading, spacing: 16) {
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
            Form {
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
            }
            .formStyle(.grouped)
            if let problem = model.settingsProblem {
                Label(localizer.tr("settings.problem", problem), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        .padding(20)
        .frame(minWidth: 460, minHeight: 360, alignment: .topLeading)
    }
}

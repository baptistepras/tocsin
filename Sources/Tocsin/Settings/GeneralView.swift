import AppKit
import SwiftUI
import TocsinCore

/// The general settings (SPEC 10.1): language, opening at login, where Tocsin shows, the hooks, protections off,
/// and uninstalling.
struct GeneralView: View {
    let model: AppModel
    @State private var confirmUninstall: Bool = false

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
                loginItem(localizer)
            }
            Section {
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
            Section(localizer.tr("settings.hooks")) {
                HookStatusView(model: model)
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
                HStack {
                    Text(localizer.tr("settings.uninstall.hint")).foregroundStyle(.secondary)
                    Spacer()
                    Button(localizer.tr("settings.uninstall"), role: .destructive) { confirmUninstall = true }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.hooks.refresh() }
        .sheet(isPresented: $confirmUninstall) {
            UninstallSheet(model: model) { confirmUninstall = false }
        }
    }

    @ViewBuilder
    private func loginItem(_ localizer: Localizer) -> some View {
        Toggle(isOn: Binding(
            get: { model.settings.launchAtLogin },
            set: { on in model.setLaunchAtLogin(on) }
        )) {
            Text(localizer.tr("settings.login"))
            if !LoginItem.isAvailable {
                Text(localizer.tr("settings.login.unavailable"))
            }
        }
        .disabled(!LoginItem.isAvailable)
        if LoginItem.needsApproval {
            HStack {
                Label(localizer.tr("settings.login.approval"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color(nsColor: .systemOrange))
                Spacer()
                Button(localizer.tr("settings.login.open")) { LoginItem.openSystemSettings() }
            }
        }
        if let problem = model.loginItemProblem {
            Label(localizer.tr("settings.login.problem", problem), systemImage: "exclamationmark.triangle")
                .foregroundStyle(Color(nsColor: .systemRed))
        }
    }
}

/// What Uninstall removes, the choice to keep the journals, and why it stopped when it did.
private struct UninstallSheet: View {
    let model: AppModel
    let dismiss: () -> Void
    @State private var keepLogs: Bool = false
    @State private var problem: String?

    var body: some View {
        let localizer: Localizer = model.localizer
        VStack(alignment: .leading, spacing: 12) {
            Text(localizer.tr("uninstall.title")).font(.title2.bold())
            Text(localizer.tr("uninstall.intro"))
            VStack(alignment: .leading, spacing: 6) {
                bullet(localizer.tr("uninstall.hooks", (model.hooks.settingsPath as NSString).abbreviatingWithTildeInPath))
                bullet(localizer.tr("uninstall.login"))
                bullet(localizer.tr("uninstall.files"))
                bullet(localizer.tr("uninstall.app"))
                bullet(keepLogs ? localizer.tr("uninstall.logs.kept") : localizer.tr("uninstall.logs"))
            }
            Toggle(localizer.tr("uninstall.keep-logs"), isOn: $keepLogs)
            if let problem {
                Label(localizer.tr("uninstall.failed", problem), systemImage: "xmark.octagon.fill")
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(localizer.tr("uninstall.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(localizer.tr("uninstall.confirm"), role: .destructive) {
                    problem = Uninstaller.run(model: model, keepLogs: keepLogs)
                    model.hooks.refresh()
                }
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "•")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

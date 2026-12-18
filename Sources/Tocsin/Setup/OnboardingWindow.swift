import AppKit
import SwiftUI
import TocsinCore

/// The first launch (SPEC 12): the language, what Tocsin does, the hooks, and opening at login. Closing the window
/// before the end shows it again at the next launch.
@MainActor
final class OnboardingWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onClose: () -> Void

    /// `onClose` runs once the window is gone, finished or not.
    init(model: AppModel, onClose: @escaping () -> Void) {
        self.onClose = onClose
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 500),
                          styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init()
        window.title = "Tocsin"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: OnboardingView(model: model) { [weak self] in self?.window.close() })
        window.center()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}

struct OnboardingView: View {
    let model: AppModel
    let finish: () -> Void
    @State private var step: Int
    @State private var launchAtLogin: Bool

    private static let stepCount: Int = 4

    init(model: AppModel, step: Int = 0, finish: @escaping () -> Void) {
        self.model = model
        self.finish = finish
        _step = State(initialValue: step)
        _launchAtLogin = State(initialValue: model.settings.launchAtLogin)
    }

    var body: some View {
        let localizer: Localizer = model.localizer
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: language(localizer)
                case 1: about(localizer)
                case 2: hooks(localizer)
                default: login(localizer)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(28)
            Divider()
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<OnboardingView.stepCount, id: \.self) { index in
                        Circle().fill(index == step ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
                    }
                }
                Spacer()
                if step > 0 {
                    Button(localizer.tr("onboarding.back")) { step -= 1 }
                }
                if step < OnboardingView.stepCount - 1 {
                    Button(localizer.tr("onboarding.continue")) { next() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(localizer.tr("onboarding.finish")) { complete() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 620, height: 500)
        .environment(\.locale, Locale(identifier: model.language.rawValue))
        .onAppear { model.hooks.refresh() }
    }

    private func language(_ localizer: Localizer) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            header(localizer.tr("onboarding.welcome"))
            Text(localizer.tr("onboarding.language"))
            HStack(spacing: 12) {
                ForEach(Settings.Language.allCases, id: \.self) { language in
                    Button { model.update { $0.language = language } } label: {
                        Text(verbatim: language.nativeName)
                            .font(.title3)
                            .frame(width: 150, height: 44)
                            .background(RoundedRectangle(cornerRadius: 8)
                                .fill(model.language == language ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05)))
                            .overlay(RoundedRectangle(cornerRadius: 8)
                                .stroke(model.language == language ? Color.accentColor : Color.clear, lineWidth: 2))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func about(_ localizer: Localizer) -> some View {
        let colors: LevelColors = model.settings.banners.colors
        return VStack(alignment: .leading, spacing: 14) {
            header(localizer.tr("onboarding.about.title"))
            Text(localizer.tr("onboarding.about.intro"))
            VStack(alignment: .leading, spacing: 10) {
                levelRow(Color(hex: colors.red), localizer.levelName(.red), localizer.tr("onboarding.about.red"))
                levelRow(Color(hex: colors.orange), localizer.levelName(.orange), localizer.tr("onboarding.about.orange"))
                levelRow(Color(hex: colors.yellow), localizer.levelName(.yellow), localizer.tr("onboarding.about.yellow"))
                levelRow(Color.secondary.opacity(0.4), localizer.levelName(.normal), localizer.tr("onboarding.about.normal"))
            }
            Text(localizer.tr("onboarding.about.private")).foregroundStyle(.secondary)
        }
    }

    private func levelRow(_ color: Color, _ name: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(name).bold().frame(width: 70, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func hooks(_ localizer: Localizer) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header(localizer.tr("onboarding.hooks.title"))
            Text(localizer.tr("onboarding.hooks.text", (model.hooks.settingsPath as NSString).abbreviatingWithTildeInPath))
                .fixedSize(horizontal: false, vertical: true)
            HookStatusView(model: model)
            Spacer()
            Text(localizer.tr("onboarding.hooks.exit", (model.layout.unhookScript as NSString).abbreviatingWithTildeInPath))
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func login(_ localizer: Localizer) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header(localizer.tr("onboarding.login.title"))
            Text(localizer.tr("onboarding.login.text")).fixedSize(horizontal: false, vertical: true)
            Toggle(localizer.tr("onboarding.login.toggle"), isOn: $launchAtLogin)
                .toggleStyle(.switch)
                .disabled(!LoginItem.isAvailable)
            Spacer()
            Text(localizer.tr("onboarding.login.later")).foregroundStyle(.secondary)
        }
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 44, height: 44)
            Text(title).font(.title.bold())
        }
    }

    private func next() {
        // Continuing keeps the language shown, even when it was not clicked
        if step == 0, model.settings.language == nil { model.update { $0.language = model.language } }
        step += 1
    }

    private func complete() {
        model.update { $0.onboardingCompleted = true }
        model.setLaunchAtLogin(launchAtLogin)
        finish()
    }
}

#if DEBUG
extension OnboardingView {
    /// `Tocsin --snapshot-onboarding <file.png> [--dark] [--en|--fr] [--step N]`, in a debug build: draws one step of the welcome
    /// screen into an image, with a throwaway Tocsin folder, without opening anything on screen.
    static func snapshot(arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: "--snapshot-onboarding"), index + 1 < arguments.count else { return false }
        NSApplication.shared.appearance = NSAppearance(named: arguments.contains("--dark") ? .darkAqua : .aqua)
        let root: String = NSTemporaryDirectory() + "tocsin-snapshot-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: root) }
        let model: AppModel = AppModel(layout: StorageLayout(root: root))
        if arguments.contains("--fr") { model.update { $0.language = .french } }
        if arguments.contains("--en") { model.update { $0.language = .english } }
        let step: Int = arguments.firstIndex(of: "--step").flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil } ?? 0
        let host: NSHostingView = NSHostingView(rootView: OnboardingView(model: model, step: step) {})
        host.frame = NSRect(x: 0, y: 0, width: 620, height: 500)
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

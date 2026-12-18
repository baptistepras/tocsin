import AppKit
import TocsinCore

/// The app's life: menus and Dock icon before launch ends, then the socket the hooks talk to, the Dock badge, the
/// main window when asked, and a clean quit on SIGTERM (`make install` sends one to replace the app). Nothing runs
/// while nothing happens: no timer, no polling.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    private var mainWindow: MainWindow?
    private var onboarding: OnboardingWindow?
    private var server: EventServer?
    private var banners: BannerCenter?
    /// Deletes the journal months past the retention, once a day.
    private var pruneTimer: Timer?
    private var desktopIcon: DesktopIcon?
    private var menuBarIcon: MenuBarIcon?
    private var terminationSignal: DispatchSourceSignal?

    init(model: AppModel) {
        self.model = model
        super.init()
        model.onSettingsChange = { [weak self] old, new in self?.settingsChanged(from: old, to: new) }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        applyDockIcon()
        installMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let desktopIcon: DesktopIcon = DesktopIcon(model: model) { [weak self] in self?.showMainWindow() }
        let menuBarIcon: MenuBarIcon = MenuBarIcon(model: model) { [weak self] in self?.showMainWindow() }
        self.desktopIcon = desktopIcon
        self.menuBarIcon = menuBarIcon
        desktopIcon.update()
        menuBarIcon.update()
        model.events.onUnseenChange = { [weak menuBarIcon] count in
            NSApplication.shared.dockTile.badgeLabel = count > 0 ? String(count) : nil
            menuBarIcon?.update()
        }
        let banners: BannerCenter = BannerCenter(model: model)
        self.banners = banners
        let server: EventServer = EventServer(layout: model.layout, store: model.events, banners: banners)
        do {
            try server.start()
            self.server = server
        } catch {
            model.serverProblem = "\(error)"
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showRequested(_:)),
                                                            name: SingleInstance.showRequest, object: model.layout.root)
        signal(SIGTERM, SIG_IGN)
        let source: DispatchSourceSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { NSApplication.shared.terminate(nil) } }
        source.resume()
        terminationSignal = source
        Task { await model.pruneLogs() }
        let prune: Timer = Timer(timeInterval: 86_400, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let model = self?.model else { return }
                Task { await model.pruneLogs() }
            }
        }
        prune.tolerance = 3600
        RunLoop.main.add(prune, forMode: .common)
        pruneTimer = prune
        model.hooks.onHealthLost = { [weak self] in
            // The welcome screen already covers the hooks
            guard let self, self.model.settings.onboardingCompleted else { return }
            self.showMainWindow()
        }
        model.hooks.startWatching()
        if !model.settings.onboardingCompleted {
            showOnboarding()
        } else {
            model.syncLoginItem()
            // Opened at login, Tocsin waits quietly for the first call
            if !launchedAtLogin { showMainWindow() }
        }
    }

    /// Whether macOS opened the app as a login item, read from the launch event.
    private var launchedAtLogin: Bool {
        let event: NSAppleEventDescriptor? = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// The welcome screen; the main window follows it, finished or not.
    private func showOnboarding() {
        let window: OnboardingWindow = OnboardingWindow(model: model) { [weak self] in
            self?.onboarding = nil
            self?.showMainWindow()
        }
        onboarding = window
        window.show()
    }

    /// Opening the app again (Finder, Spotlight, the Dock) shows the main window, even with no Dock icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    @objc func showMainWindow() {
        if let onboarding { return onboarding.show() }
        let window: MainWindow = mainWindow ?? MainWindow(model: model)
        mainWindow = window
        window.show()
    }

    /// Settings… (⌘,): the main window on General.
    @objc func showSettings() {
        model.mainPage = .general
        showMainWindow()
    }

    @objc private func showRequested(_ notification: Notification) {
        showMainWindow()
    }

    private func installMenu() {
        MainMenu.install(model.localizer, showMainWindow: #selector(showMainWindow), showSettings: #selector(showSettings))
    }

    private func settingsChanged(from old: Settings, to new: Settings) {
        if old.language != new.language {
            installMenu()
            // AppKit's own texts (text field menus, standard panels) follow at the next launch
            if let language = new.language { UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages") }
        }
        if old.dockIcon != new.dockIcon { applyDockIcon() }
        if old.desktopIcon != new.desktopIcon { desktopIcon?.update() }
        if old.menuBarIcon != new.menuBarIcon || old.language != new.language || old.banners.colors != new.banners.colors {
            menuBarIcon?.update()
        }
        if old.banners != new.banners { banners?.settingsChanged() }
    }

    /// The bundle starts without a Dock icon (`LSUIElement`), so turning it off shows nothing at launch.
    private func applyDockIcon() {
        let policy: NSApplication.ActivationPolicy = model.settings.dockIcon ? .regular : .accessory
        guard NSApplication.shared.activationPolicy() != policy else { return }
        NSApplication.shared.setActivationPolicy(policy)
        // Changing the policy deactivates the app: bring the window back in front
        if mainWindow?.isVisible == true { mainWindow?.show() }
    }
}

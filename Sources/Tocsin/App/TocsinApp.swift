import AppKit
import TocsinCore

/// Entry point. AppKit runs the app rather than a SwiftUI `App`, so the Dock icon, the windows and the banners stay
/// under the app's control; SwiftUI draws inside the windows.
///
/// `--root <folder>` uses another folder than `~/Library/Application Support/Tocsin/`, as the hook does.
/// `--uninstall-cleanup` removes the launch-at-login item and exits, for `make uninstall`.
@main
enum TocsinApp {
    @MainActor
    static func main() {
        let arguments: [String] = CommandLine.arguments
        #if DEBUG
        if BannerSnapshot.run(arguments: arguments) || MainWindow.snapshot(arguments: arguments)
            || OnboardingView.snapshot(arguments: arguments) { exit(0) }
        #endif
        if arguments.contains("--uninstall-cleanup") { exit(LoginItem.uninstallCleanup()) }
        var layout: StorageLayout = .current
        if let index = arguments.firstIndex(of: "--root"), index + 1 < arguments.count {
            layout = StorageLayout(root: PathTools.normalize(arguments[index + 1]))
        }
        guard SingleInstance.acquire(root: layout.root) else {
            SingleInstance.showRunningCopy(root: layout.root)
            exit(0)
        }
        let delegate: AppDelegate = AppDelegate(model: AppModel(layout: layout))
        let application: NSApplication = NSApplication.shared
        application.delegate = delegate
        // The delegate property is weak
        withExtendedLifetime(delegate) { application.run() }
    }
}

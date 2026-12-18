import AppKit
import TocsinCore

/// The Uninstall button (plan step 8.1), in the order `make uninstall` follows: Tocsin's hook entries first, and
/// nothing else when they cannot be removed; then the login item, Application Support/Tocsin (or all but the
/// journals), the app itself and its preferences, and the app quits.
@MainActor
enum Uninstaller {
    /// Returns why it stopped; when all went well, the app quits.
    static func run(model: AppModel, keepLogs: Bool) -> String? {
        do {
            try Installation.removeHooks(ClaudeSettingsFile(path: model.hooks.settingsPath))
        } catch {
            return error.description
        }
        if let problem = LoginItem.set(false) { NSLog("Tocsin: cannot remove the login item: %@", problem) }
        do {
            try Installation.removeFiles(model.layout, keepLogs: keepLogs)
        } catch {
            return error.description
        }
        // A debug executable outside a bundle is left where it is
        let bundle: URL = Bundle.main.bundleURL
        if bundle.pathExtension == "app" { try? FileManager.default.removeItem(at: bundle) }
        if let identifier = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: identifier)
            UserDefaults.standard.synchronize()
        }
        NSApplication.shared.terminate(nil)
        return nil
    }
}

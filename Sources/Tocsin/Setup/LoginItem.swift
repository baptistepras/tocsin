import Foundation
import ServiceManagement

/// Opening Tocsin at login through `SMAppService` (SPEC 10.1). Only an app bundle can register itself, so a bare
/// debug executable reports the item as unavailable.
@MainActor
enum LoginItem {
    static var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    /// On also while macOS waits for the user's approval in System Settings.
    static var isOn: Bool {
        isAvailable && [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
    }

    static var needsApproval: Bool {
        isAvailable && SMAppService.mainApp.status == .requiresApproval
    }

    /// Registers or unregisters the app, and returns why it failed.
    static func set(_ on: Bool) -> String? {
        guard isAvailable else { return nil }
        let service: SMAppService = SMAppService.mainApp
        do {
            if on {
                if service.status != .enabled { try service.register() }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// `Tocsin --uninstall-cleanup`, run by `make uninstall` before it removes the app: unregisters the login item,
    /// which only the app itself can do, so no orphan stays in Login Items. Returns the exit status.
    static func uninstallCleanup() -> Int32 {
        guard let problem = set(false) else {
            print("Tocsin: no launch-at-login item is left.")
            return 0
        }
        FileHandle.standardError.write(Data("Tocsin: cannot remove the launch-at-login item: \(problem)\n".utf8))
        return 1
    }
}

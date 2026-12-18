import Foundation
import Observation
import TocsinCore

/// Whether Tocsin's hooks are in Claude Code's settings, and installing them from the app as `make install` does:
/// the hook binary the app carries is copied into Application Support, self-tested there, and only then registered.
@MainActor
@Observable
final class HookSetup {
    enum State: Equatable {
        case unknown
        case installed
        case outdated
        case missing
        /// The settings file cannot be read as JSON.
        case unreadable(String)
    }

    enum Outcome: Equatable {
        /// The file written and the backup of the previous one; no backup when nothing changed or no file existed.
        case done(path: String, backup: String?)
        case failed(String)
    }

    private(set) var state: State = .unknown
    private(set) var binaryPresent: Bool = false
    private(set) var outcome: Outcome?
    private(set) var isInstalling: Bool = false
    let settingsPath: String
    private let layout: StorageLayout

    init(layout: StorageLayout, settingsPath: String = ClaudeSettingsFile.defaultPath()) {
        self.layout = layout
        self.settingsPath = settingsPath
    }

    /// Installing works when the app carries the hook, or when `make install` already put it in place.
    var canInstall: Bool {
        binaryPresent || HookSetup.bundledHook != nil
    }

    func refresh() {
        binaryPresent = FileManager.default.isExecutableFile(atPath: layout.hookBinary)
        do {
            state = switch try HookRegistration.forLayout(layout).status(of: ClaudeSettingsFile(path: settingsPath).read()) {
            case .installed: .installed
            case .outdated: .outdated
            case .missing: .missing
            }
        } catch let failure as ClaudeSettingsFile.Failure {
            state = .unreadable(failure.description)
        } catch {
            state = .unreadable("\(error)")
        }
    }

    func install() async {
        guard !isInstalling else { return }
        isInstalling = true
        let layout: StorageLayout = layout
        let path: String = settingsPath
        outcome = await Task.detached(priority: .userInitiated) { HookSetup.install(layout: layout, settingsPath: path) }.value
        isInstalling = false
        refresh()
    }

    nonisolated private static var bundledHook: String? {
        let path: String = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tocsin-hook").path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    nonisolated private static func install(layout: StorageLayout, settingsPath: String) -> Outcome {
        do {
            if let hook = bundledHook {
                try Installation.placeHelpers(hook: hook, unhook: Bundle.main.path(forResource: "tocsin-unhook", ofType: nil), layout: layout)
            }
        } catch {
            return .failed(error.description)
        }
        let registration: HookRegistration = HookRegistration.forLayout(layout)
        guard FileManager.default.isExecutableFile(atPath: registration.hookPath) else {
            return .failed("\(registration.hookPath) is missing")
        }
        if let problem = selfTest(registration) { return .failed(problem) }
        do {
            let change: ClaudeSettingsFile.Change = try ClaudeSettingsFile(path: settingsPath).update { settings throws(HookSettingsError) in
                try registration.merged(into: settings)
            }
            return .done(path: change.writtenPath, backup: change.backupPath)
        } catch {
            return .failed(error.description)
        }
    }

    /// Runs `tocsin-hook self-test` from where it is installed; returns its output when it fails.
    nonisolated private static func selfTest(_ registration: HookRegistration) -> String? {
        let process: Process = Process()
        process.executableURL = URL(fileURLWithPath: registration.hookPath)
        process.arguments = Array(registration.arguments.dropLast()) + ["self-test"]
        let output: Pipe = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return "\(error)"
        }
        let data: Data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

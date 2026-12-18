import Foundation
import Observation
import TocsinCore

/// The hooks' health (plan step 8.2): whether Tocsin's entries are in Claude Code's settings, and, while they are,
/// whether the hook binary they name is there and passes its self-test. Kernel file events on the settings file,
/// its folder and the bin folder trigger the checks, with no polling. Installing and repairing work as
/// `make install` does: the hook binary the app carries is copied into Application Support, self-tested there, and
/// only then registered.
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

    enum Binary: Equatable {
        case unknown
        case ok
        case missing
        /// The self-test failed, with its output.
        case failing(String)
    }

    enum Outcome: Equatable {
        /// The file written and the backup of the previous one; no backup when nothing changed or no file existed.
        case done(path: String, backup: String?)
        /// The hooks were removed.
        case removed
        case failed(String)
    }

    private(set) var state: State = .unknown
    private(set) var binary: Binary = .unknown
    private(set) var outcome: Outcome?
    private(set) var isWorking: Bool = false
    let settingsPath: String
    /// Called when the hooks stop working while the app runs (or are not working at launch), after a short grace,
    /// so a `make uninstall` that quits the app right after does not open its window.
    @ObservationIgnored var onHealthLost: (() -> Void)?
    @ObservationIgnored private let layout: StorageLayout
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var wasHealthy: Bool?
    @ObservationIgnored private var testedBinary: FileFingerprint?
    @ObservationIgnored private var seenSettings: FileFingerprint?
    @ObservationIgnored private var testGeneration: Int = 0
    @ObservationIgnored private var lossCheck: Task<Void, Never>?

    private static let lossGrace: Duration = .seconds(2)
    nonisolated private static let selfTestTimeout: TimeInterval = 10

    init(layout: StorageLayout, settingsPath: String = ClaudeSettingsFile.defaultPath()) {
        self.layout = layout
        self.settingsPath = settingsPath
    }

    /// The entries are installed and the binary passes its self-test.
    var isHealthy: Bool {
        state == .installed && binary == .ok
    }

    /// Not healthy, once known: the self-test has answered, or the entries are not there.
    var needsAttention: Bool {
        guard state != .unknown, !isHealthy else { return false }
        return !((state == .installed || state == .outdated) && binary == .unknown)
    }

    /// Entries are there but the binary is missing or fails: Claude Code blocks every watched call.
    var binaryBlocks: Bool {
        guard state == .installed || state == .outdated else { return false }
        switch binary {
        case .missing, .failing: return true
        case .ok, .unknown: return false
        }
    }

    /// Installing works when the app carries the hook, or when `make install` already put it in place.
    var canInstall: Bool {
        binary != .missing || HookSetup.bundledHook != nil
    }

    /// Checks now and on every change of the settings file or the bin folder.
    func startWatching() {
        var paths: [String] = [settingsPath, PathTools.parent(of: settingsPath), layout.binFolder]
        // A settings file kept elsewhere through a symlink is watched where it really is too
        if let resolved = realpath(settingsPath, nil) {
            let target: String = String(cString: resolved)
            free(resolved)
            if target != settingsPath { paths += [target, PathTools.parent(of: target)] }
        }
        let watcher: FileWatcher = FileWatcher(paths: paths, queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.check(force: false) }
        }
        self.watcher = watcher
        watcher.start()
        check(force: true)
    }

    /// Reads the entries and looks for the binary; the self-test runs again when the binary or the settings changed.
    func refresh() {
        check(force: false)
    }

    func install() async {
        guard !isWorking else { return }
        isWorking = true
        let layout: StorageLayout = layout
        let path: String = settingsPath
        outcome = await Task.detached(priority: .userInitiated) { HookSetup.install(layout: layout, settingsPath: path) }.value
        isWorking = false
        check(force: true)
    }

    /// Takes Tocsin's entries out of Claude Code's settings, for a binary that cannot be repaired.
    func removeHooks() async {
        guard !isWorking else { return }
        isWorking = true
        let path: String = settingsPath
        outcome = await Task.detached(priority: .userInitiated) { () -> Outcome in
            do {
                try Installation.removeHooks(ClaudeSettingsFile(path: path))
                return .removed
            } catch let failure as Installation.Failure {
                return .failed(failure.description)
            } catch {
                return .failed("\(error)")
            }
        }.value
        isWorking = false
        check(force: false)
    }

    private func check(force: Bool) {
        let settingsNow: FileFingerprint? = FileFingerprint(path: settingsPath)
        let settingsChanged: Bool = settingsNow != seenSettings
        seenSettings = settingsNow
        if force || settingsChanged || state == .unknown { readEntries() }
        guard state == .installed || state == .outdated else {
            testedBinary = nil
            binary = .unknown
            return evaluate()
        }
        guard FileManager.default.isExecutableFile(atPath: layout.hookBinary), let fingerprint = FileFingerprint(path: layout.hookBinary) else {
            testedBinary = nil
            binary = .missing
            return evaluate()
        }
        guard force || settingsChanged || fingerprint != testedBinary || binary == .unknown || binary == .missing else {
            return evaluate()
        }
        testedBinary = fingerprint
        testGeneration += 1
        let generation: Int = testGeneration
        let registration: HookRegistration = HookRegistration.forLayout(layout)
        Task {
            let problem: String? = await Task.detached(priority: .utility) { HookSetup.selfTest(registration) }.value
            guard generation == testGeneration else { return }
            binary = problem.map(Binary.failing) ?? .ok
            evaluate()
        }
    }

    private func readEntries() {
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

    /// Reports a loss once per fall from healthy (or at the first check), when it lasts past the grace.
    private func evaluate() {
        // The self-test is still running
        if (state == .installed || state == .outdated) && binary == .unknown { return }
        let healthy: Bool = isHealthy
        defer { wasHealthy = healthy }
        guard !healthy, wasHealthy != false else {
            if healthy { lossCheck?.cancel() }
            return
        }
        lossCheck?.cancel()
        lossCheck = Task {
            try? await Task.sleep(for: HookSetup.lossGrace)
            guard !Task.isCancelled, !isHealthy else { return }
            onHealthLost?()
        }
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

    /// Runs `tocsin-hook self-test` from where it is installed; returns its output when it fails or hangs.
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
        let watchdog: DispatchWorkItem = DispatchWorkItem { [process] in if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + selfTestTimeout, execute: watchdog)
        let data: Data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationStatus != 0 || process.terminationReason != .exit else { return nil }
        let text: String = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "exit status \(process.terminationStatus)" : text
    }
}

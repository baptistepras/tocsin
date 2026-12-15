import Foundation
import Observation
import TocsinCore

/// Stop process (SPEC 7.5), for banners and history rows alike, keyed by the call's id. The table is read only on a
/// click: find the process, ask which one if several match, SIGTERM, look again after 3 s, and offer Force (SIGKILL).
@MainActor
@Observable
final class ProcessStopper {
    enum State: Equatable {
        case searching
        case choosing([ProcessSnapshot])
        case stopping
        case stopped
        case alreadyFinished
        /// SIGTERM was not enough: Force is offered.
        case stillRunning
        case forcing
        /// Still running after SIGKILL.
        case failed

        /// The user or a timer is still to act: the banner holds still meanwhile.
        var isBusy: Bool {
            switch self {
            case .searching, .choosing, .stopping, .stillRunning, .forcing: true
            case .stopped, .alreadyFinished, .failed: false
            }
        }
    }

    private(set) var states: [String: State] = [:]
    @ObservationIgnored var onChange: ((String) -> Void)?
    @ObservationIgnored private let scanner: any ProcessScanner
    /// What was signalled, to look for again.
    @ObservationIgnored private var signalled: [String: (processes: [ProcessSnapshot], group: Int32?)] = [:]

    static let termWait: Duration = .seconds(3)
    static let killWait: Duration = .seconds(1)

    init(scanner: any ProcessScanner = DarwinProcessScanner()) {
        self.scanner = scanner
    }

    /// Whether a call may still have a process: a Bash call not finished yet, or one that went to the background.
    static func canStop(_ call: CallRecord?, entry: JournalEntry) -> Bool {
        guard entry.toolName == "Bash", entry.command != nil else { return false }
        guard let post = call?.post else { return true }
        return entry.runInBackground == true || post.backgroundTaskID != nil
    }

    func stop(_ id: String, command: String) {
        guard states[id]?.isBusy != true else { return }
        set(id, .searching)
        Task {
            let table: [ProcessSnapshot] = await scan()
            let found: [ProcessSnapshot] = ProcessFinder.matches(for: command, in: table)
            switch found.count {
            case 0: set(id, .alreadyFinished)
            case 1: await terminate(id, found[0], table: table)
            default: set(id, .choosing(found.sorted { ($0.started ?? .distantPast) < ($1.started ?? .distantPast) }))
            }
        }
    }

    func choose(_ id: String, _ process: ProcessSnapshot) {
        guard case .choosing(let options) = states[id], options.contains(process) else { return }
        set(id, .stopping)
        Task {
            let table: [ProcessSnapshot] = await scan()
            guard !ProcessFinder.stillAlive([process], in: table).isEmpty else { return set(id, .alreadyFinished) }
            await terminate(id, process, table: table)
        }
    }

    func force(_ id: String) {
        guard states[id] == .stillRunning, let targets = signalled[id] else { return }
        set(id, .forcing)
        Task {
            let alive: [ProcessSnapshot] = ProcessFinder.stillAlive(targets.processes, in: await scan())
            scanner.send(SIGKILL, to: alive, group: targets.group)
            try? await Task.sleep(for: ProcessStopper.killWait)
            let left: [ProcessSnapshot] = ProcessFinder.stillAlive(targets.processes, in: await scan())
            set(id, left.isEmpty ? .stopped : .failed)
        }
    }

    private func terminate(_ id: String, _ root: ProcessSnapshot, table: [ProcessSnapshot]) async {
        let targets = ProcessFinder.targets(of: root, in: table)
        signalled[id] = targets
        set(id, .stopping)
        scanner.send(SIGTERM, to: targets.processes, group: targets.group)
        try? await Task.sleep(for: ProcessStopper.termWait)
        let alive: [ProcessSnapshot] = ProcessFinder.stillAlive(targets.processes, in: await scan())
        set(id, alive.isEmpty ? .stopped : .stillRunning)
    }

    private func scan() async -> [ProcessSnapshot] {
        let scanner: any ProcessScanner = scanner
        return await Task.detached(priority: .userInitiated) { scanner.scan() }.value
    }

    private func set(_ id: String, _ state: State) {
        states[id] = state
        onChange?(id)
    }
}

import Darwin
import Foundation
import Observation
import TocsinCore

/// Which calls still have a running process, so Stop shows only while there is something to stop and the Running
/// view lists what is left. A call's process is looked for once: when its call goes to the background, or 2 s after
/// it starts if it has not finished by then (short commands never cost a scan). From then on the kernel reports the
/// exit (a process source): nothing polls.
@MainActor
@Observable
final class ProcessTracker {
    enum State: Equatable {
        case running(ProcessSnapshot)
        case finished
    }

    private(set) var states: [String: State] = [:]
    @ObservationIgnored private let scanner: any ProcessScanner
    @ObservationIgnored private let store: EventStore
    @ObservationIgnored private var sources: [Int32: any DispatchSourceProcess] = [:]
    /// The call each watched process belongs to.
    @ObservationIgnored private var owners: [Int32: String] = [:]

    static let foregroundDelay: Duration = .seconds(2)

    init(scanner: any ProcessScanner, store: EventStore) {
        self.scanner = scanner
        self.store = store
    }

    /// The calls whose process is still running, newest first.
    var running: [CallRecord] {
        store.log.records.reversed().filter { if case .running = states[$0.id] { true } else { false } }
    }

    /// The processes followed for calls, so the Running page does not list them twice.
    var watchedPIDs: Set<Int32> { Set(owners.keys) }

    /// The process found for a call, while it runs.
    func process(of id: String) -> ProcessSnapshot? {
        if case .running(let process) = states[id] { return process }
        return nil
    }

    /// Whether Stop applies: a Bash call whose process runs, or heard since launch, not looked for yet and possibly
    /// running. A call read from the journals only, or denied, offers nothing.
    func canStop(_ call: CallRecord?, entry: JournalEntry) -> Bool {
        guard entry.toolName == "Bash", entry.command != nil else { return false }
        switch states[entry.id] {
        case .running: return true
        case .finished: return false
        case nil:
            if let decision = call?.decision?.decision, decision == .deny || decision == .notExecuted { return false }
            guard store.log.record(id: entry.id) != nil else { return false }
            guard let post = call?.post else { return true }
            return ProcessTracker.wentToBackground(entry, post: post)
        }
    }

    /// Follows a Bash call's events: when it may be running, look for its process; when it is over, say so.
    func observe(_ entry: JournalEntry) {
        guard entry.toolName == "Bash" else { return }
        let id: String = entry.event == .pre ? entry.id : entry.ref ?? entry.id
        switch entry.event {
        case .pre where entry.level != .red:
            look(for: id, after: ProcessTracker.foregroundDelay)
        case .decision where entry.decision == .allow:
            look(for: id, after: ProcessTracker.foregroundDelay)
        case .post:
            guard let pre = store.log.record(id: id)?.entry else { return }
            if ProcessTracker.wentToBackground(pre, post: entry) {
                look(for: id, after: .zero)
            } else if states[id] == nil {
                states[id] = .finished
            }
        default:
            break
        }
        prune()
    }

    private static func wentToBackground(_ pre: JournalEntry, post: JournalEntry) -> Bool {
        pre.runInBackground == true || post.backgroundTaskID != nil
    }

    private func look(for id: String, after delay: Duration) {
        Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard states[id] == nil, let record = store.log.record(id: id), let command = record.entry.command else { return }
            // A foreground call that ended meanwhile has nothing to look for
            if let post = record.post, !ProcessTracker.wentToBackground(record.entry, post: post) { return }
            let scanner: any ProcessScanner = scanner
            let table: [ProcessSnapshot] = await Task.detached(priority: .utility) { scanner.scan() }.value
            guard states[id] == nil else { return }
            // Identical commands: each call takes the oldest process no other call has taken
            let found: ProcessSnapshot? = ProcessFinder.matches(for: command, in: table)
                .filter { owners[$0.pid] == nil }
                .min { ($0.started ?? .distantPast) < ($1.started ?? .distantPast) }
            if let found {
                watch(found, for: id)
            } else if store.log.record(id: id)?.post != nil {
                states[id] = .finished
            }
        }
    }

    private func watch(_ process: ProcessSnapshot, for id: String) {
        let pid: Int32 = process.pid
        owners[pid] = id
        states[id] = .running(process)
        let source: any DispatchSourceProcess = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.exited(pid) }
        }
        sources[pid] = source
        source.resume()
        // It may have ended between the scan and the watch
        if kill(pid, 0) != 0, errno == ESRCH { exited(pid) }
    }

    private func exited(_ pid: Int32) {
        sources.removeValue(forKey: pid)?.cancel()
        guard let id = owners.removeValue(forKey: pid) else { return }
        states[id] = .finished
    }

    /// Keeps the finished calls the store still knows, so the table does not grow forever.
    private func prune() {
        guard states.count > EventStore.capacity * 2 else { return }
        states = states.filter { id, state in
            if case .running = state { return true }
            return store.log.record(id: id) != nil
        }
    }
}

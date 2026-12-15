import Foundation
import Observation
import TocsinCore

/// The calls the app has heard of since it started, at most `capacity`, and which alerts are still unseen. Older
/// calls are read from the journals on demand, a month at a time.
@MainActor
@Observable
final class EventStore {
    static let capacity: Int = 1000

    private(set) var log: CallLog = CallLog(capacity: EventStore.capacity)
    /// Red, orange and yellow calls nobody has looked at yet: the Dock badge.
    private(set) var unseen: Set<String> = []
    /// While true (the history is in front), new alerts count as seen at once.
    @ObservationIgnored var isWatched: Bool = false {
        didSet { if isWatched { markAllSeen() } }
    }
    @ObservationIgnored var onUnseenChange: ((Int) -> Void)?
    @ObservationIgnored private let journal: JournalStore

    init(layout: StorageLayout) {
        journal = JournalStore(layout: layout)
    }

    /// The most recent calls, newest first.
    func recent(_ count: Int) -> [CallRecord] {
        Array(log.records.suffix(count).reversed())
    }

    func receive(_ entry: JournalEntry) {
        let change: CallLog.Change = log.add(entry)
        // Only a pre event starts an alert: a follow-up alone belongs to a call from before the app started
        if case .added(let id) = change, entry.event == .pre, entry.level != .normal, !isWatched {
            unseen.insert(id)
        }
        if unseen.count > log.records.count || unseen.contains(where: { log.record(id: $0) == nil }) {
            unseen = unseen.filter { log.record(id: $0) != nil }
        }
        onUnseenChange?(unseen.count)
    }

    func markAllSeen() {
        guard !unseen.isEmpty else { return }
        unseen.removeAll()
        onUnseenChange?(0)
    }

    /// The month folders in the journals, oldest first.
    func months() -> [String] {
        journal.months()
    }

    /// A month's calls from the journals, read off the main thread.
    func history(month: String) async -> (calls: [CallRecord], invalidLines: Int) {
        let journal: JournalStore = journal
        return await Task.detached(priority: .userInitiated) { journal.calls(month: month) }.value
    }
}

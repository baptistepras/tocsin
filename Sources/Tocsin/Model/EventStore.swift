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
    /// Alerts whose banner went away by itself, unseen (SPEC 7.4): the Dock badge.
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

    /// The highest level among the unseen alerts: the badge's color.
    var highestUnseen: Level? {
        unseen.compactMap { log.record(id: $0)?.level }.max()
    }

    /// The most recent calls, newest first.
    func recent(_ count: Int) -> [CallRecord] {
        Array(log.records.suffix(count).reversed())
    }

    func receive(_ entry: JournalEntry) {
        log.add(entry)
        if unseen.contains(where: { log.record(id: $0) == nil }) {
            unseen = unseen.filter { log.record(id: $0) != nil }
            onUnseenChange?(unseen.count)
        }
    }

    /// A banner expired without being closed. Counts as seen while the history is in front.
    func markUnseen(_ id: String) {
        guard !isWatched, log.record(id: id) != nil, unseen.insert(id).inserted else { return }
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

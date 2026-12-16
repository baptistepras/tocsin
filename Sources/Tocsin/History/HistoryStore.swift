import Foundation
import Observation
import TocsinCore

/// The calls the history shows: the journals, read a month at a time from the newest, joined with the calls heard
/// live, which are more up to date.
@MainActor
@Observable
final class HistoryStore {
    /// Calls read from the journals, by id.
    private var journalCalls: [String: CallRecord] = [:]
    /// Months read so far, newest first.
    private(set) var loadedMonths: [String] = []
    private(set) var isLoading: Bool = false
    /// Journal lines that could not be read, in the loaded months.
    private(set) var invalidLines: Int = 0
    private let events: EventStore

    init(events: EventStore) {
        self.events = events
    }

    /// The next month to read: the newest one not read yet, or nil when every month is read.
    var nextMonth: String? {
        let months: [String] = events.months()
        guard let oldest = loadedMonths.last else { return months.last }
        return months.last { $0 < oldest }
    }

    /// Every known call, newest first.
    var calls: [CallRecord] {
        var byID: [String: CallRecord] = journalCalls
        for record in events.log.records { byID[record.id] = record }
        return byID.values.sorted { ($0.timestamp, $0.id) > ($1.timestamp, $1.id) }
    }

    /// Reads the newest month when nothing is read yet.
    func start() async {
        if loadedMonths.isEmpty { await loadNext() }
    }

    /// Reads one more month, off the main thread.
    func loadNext() async {
        guard !isLoading, let month = nextMonth else { return }
        isLoading = true
        let result: (calls: [CallRecord], invalidLines: Int) = await events.history(month: month)
        // A call can start at the end of one month and end in the next
        for record in result.calls { journalCalls[record.id] = journalCalls[record.id].map { $0.merging(record) } ?? record }
        loadedMonths.append(month)
        invalidLines += result.invalidLines
        isLoading = false
    }
}

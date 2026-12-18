import Foundation

/// One tool call as the journals tell it: its pre event, the latest decision on it, and its post event, joined by the
/// pre event's id (`ref` in the follow-ups).
public struct CallRecord: Sendable, Equatable, Identifiable {
    /// The pre event's id.
    public let id: String
    public private(set) var pre: JournalEntry?
    /// The latest decision: a fallback to the terminal is followed by the terminal's own answer.
    public private(set) var decision: JournalEntry?
    public private(set) var post: JournalEntry?
    /// The entry first seen, shown when the pre event is missing (it came before the app started, or was dropped).
    private let first: JournalEntry

    public init(_ entry: JournalEntry) {
        id = entry.ref ?? entry.id
        first = entry
        add(entry)
    }

    /// The entry to show: the pre event when there is one. Follow-ups copy what a banner needs from it.
    public var entry: JournalEntry { pre ?? first }
    public var level: Level { entry.level }
    public var timestamp: Date { entry.timestamp }

    /// The same call with the entries of another reading of it, such as a call split across two months' journals.
    public func merging(_ other: CallRecord) -> CallRecord {
        let entries: [JournalEntry] = [self, other].flatMap { [$0.pre, $0.decision, $0.post].compactMap { $0 } }
        return CallLog.calls(from: entries).first { $0.id == id } ?? self
    }

    mutating func add(_ entry: JournalEntry) {
        switch entry.event {
        case .pre: pre = entry
        case .decision: decision = entry
        case .post: post = entry
        }
    }
}

/// The most recent calls, oldest first, at most `capacity` of them. The app keeps one in memory; older calls are read
/// from the journals when asked for.
public struct CallLog: Sendable {
    public let capacity: Int
    public private(set) var records: [CallRecord] = []
    private var positions: [String: Int] = [:]

    public init(capacity: Int) {
        self.capacity = max(capacity, 1)
    }

    public enum Change: Sendable, Equatable {
        /// A call not seen before, or no longer in memory.
        case added(String)
        case updated(String)
    }

    /// Adds an entry to its call, or starts a new call. Past the capacity, the oldest calls are dropped, a quarter at
    /// a time, so the index is rebuilt rarely.
    @discardableResult
    public mutating func add(_ entry: JournalEntry) -> Change {
        let id: String = entry.ref ?? entry.id
        if let position = positions[id] {
            records[position].add(entry)
            return .updated(id)
        }
        records.append(CallRecord(entry))
        positions[id] = records.count - 1
        if records.count > capacity {
            records.removeFirst(records.count - capacity + capacity / 4)
            positions = Dictionary(uniqueKeysWithValues: records.enumerated().map { ($0.element.id, $0.offset) })
        }
        return .added(id)
    }

    public func record(id: String) -> CallRecord? {
        positions[id].map { records[$0] }
    }

    /// Joins entries read from the journals into calls, ordered by their first entry.
    public static func calls(from entries: [JournalEntry]) -> [CallRecord] {
        var log: CallLog = CallLog(capacity: .max)
        // Ties keep the journal order
        let ordered: [JournalEntry] = entries.enumerated()
            .sorted { ($0.element.timestamp, $0.offset) < ($1.element.timestamp, $1.offset) }
            .map(\.element)
        for entry in ordered { log.add(entry) }
        return log.records
    }
}

extension JournalStore {
    /// Every call of a month, from `all.jsonl` and `files-web.jsonl` of each day (and of a month-long journal not
    /// split yet), which between them hold each entry once.
    public func calls(month: String) -> (calls: [CallRecord], invalidLines: Int) {
        var paths: [String] = days(in: month).flatMap { [path(of: .all, day: $0), path(of: .filesWeb, day: $0)] }
        paths += [legacyPath(of: .all, month: month), legacyPath(of: .filesWeb, month: month)]
        let journals: [JournalContents] = paths.map(readFile)
        return (CallLog.calls(from: journals.flatMap(\.entries)), journals.reduce(0) { $0 + $1.invalidLines })
    }
}

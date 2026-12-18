import Foundation

/// What a maintenance pass did.
public struct JournalMaintenanceReport: Sendable, Equatable {
    /// Months whose month-long journals were split into days.
    public var split: [String] = []
    public var compressed: [String] = []
    public var deleted: [String] = []
    public var failures: [String] = []
}

/// Keeping the journals within the log settings (plan step 8.3), at launch and on wake: month-long journals from
/// before daily ones are split into days, past days are compressed when asked, and days past the retention are
/// deleted. A day goes as a whole, once it ended longer ago than the retention, so at least that much stays.
extension JournalStore {
    @discardableResult
    public func maintain(_ settings: LogSettings, now: Date = Date()) -> JournalMaintenanceReport {
        var report: JournalMaintenanceReport = JournalMaintenanceReport()
        for month in (try? FileManager.default.contentsOfDirectory(atPath: layout.logsFolder))?.sorted() ?? []
        where JournalStore.monthIndex(month) != nil && hasLegacyJournals(month: month) {
            do {
                try splitMonth(month)
                report.split.append(month)
            } catch {
                report.failures.append("\(month): \(error)")
            }
        }
        if let after = settings.effectiveCompressAfter {
            for day in compressibleDays(after: after, now: now) {
                do {
                    try compress(day: day)
                    report.compressed.append(day)
                } catch {
                    report.failures.append("\(day): \(error)")
                }
            }
        }
        do {
            report.deleted = try prune(retention: settings.retention, now: now)
        } catch {
            report.failures.append("\(error)")
        }
        return report
    }

    /// The day folders that ended at least `retention` before `now`, oldest first.
    public func expiredDays(retention: LogDuration, now: Date = Date()) -> [String] {
        let cutoff: Date = retention.before(now, calendar: calendar)
        return days().filter { (dayEnd($0) ?? .distantFuture) <= cutoff }
    }

    /// Removes the expired day folders, then month folders left empty. Returns the removed days.
    @discardableResult
    public func prune(retention: LogDuration, now: Date = Date()) throws -> [String] {
        var removed: [String] = []
        for day in expiredDays(retention: retention, now: now) {
            try FileManager.default.removeItem(atPath: dayFolder(day))
            removed.append(day)
        }
        for month in Set(removed.map { String($0.prefix(7)) }) {
            let folder: String = layout.logsFolder + "/" + month
            if (try? FileManager.default.contentsOfDirectory(atPath: folder))?.isEmpty == true {
                try? FileManager.default.removeItem(atPath: folder)
            }
        }
        return removed
    }

    /// The past days with plain journals that ended at least `after` before `now`. Today is never compressed.
    public func compressibleDays(after: LogDuration, now: Date = Date()) -> [String] {
        let cutoff: Date = min(after.before(now, calendar: calendar), now)
        return days().filter { day in
            guard let end = dayEnd(day), end <= cutoff else { return false }
            return JournalName.allCases.contains { FileManager.default.fileExists(atPath: path(of: $0, day: day)) }
        }
    }

    /// Compresses each plain journal of a day into `.gz`, joined to a compressed copy already there. The plain file
    /// is held locked meanwhile, and removed only once its compressed copy is in place.
    func compress(day: String) throws {
        for journal in JournalName.allCases {
            let plain: String = path(of: journal, day: day)
            let descriptor: Int32 = open(plain, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            guard flock(descriptor, LOCK_EX) == 0 else { throw StorageError(operation: "lock", path: plain, code: errno) }
            defer { flock(descriptor, LOCK_UN) }
            guard let text = FileManager.default.contents(atPath: plain) else { continue }
            var data: Data = Data()
            if let packed = FileManager.default.contents(atPath: plain + ".gz") {
                data = try Gzip.decompress(packed)
                if let last = data.last, last != UInt8(ascii: "\n") { data.append(UInt8(ascii: "\n")) }
            }
            data.append(text)
            try AtomicFile.write(try Gzip.compress(data), to: plain + ".gz", permissions: 0o600)
            try FileManager.default.removeItem(atPath: plain)
        }
    }

    /// Moves the lines of a month's month-long journals into their days' journals, then removes them. A line that
    /// does not decode goes with the line before it (or to the month's first day).
    func splitMonth(_ month: String) throws {
        let decoder: JSONDecoder = JSONLines.decoder(timeZone: timeZone)
        for journal in JournalName.allCases {
            let legacy: String = legacyPath(of: journal, month: month)
            guard let data = FileManager.default.contents(atPath: legacy) else { continue }
            var byDay: [String: Data] = [:]
            var order: [String] = []
            var current: String = month + "-01"
            for line in data.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
                if let stamp = try? decoder.decode(Stamp.self, from: line) { current = day(of: stamp.timestamp) }
                if byDay[current] == nil { order.append(current) }
                byDay[current, default: Data()].append(contentsOf: line)
                byDay[current]?.append(UInt8(ascii: "\n"))
            }
            for day in order {
                try JournalFile.append(byDay[day] ?? Data(), to: path(of: journal, day: day), lockTimeout: lockTimeout)
            }
            try FileManager.default.removeItem(atPath: legacy)
        }
    }

    /// Only the timestamp of a journal line.
    private struct Stamp: Decodable {
        let timestamp: Date
    }
}

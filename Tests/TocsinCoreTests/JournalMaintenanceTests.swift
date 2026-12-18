@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let utc: TimeZone = TimeZone(identifier: "UTC")!

private func date(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
}

/// A store in a fresh folder, removed by `remove()`.
private struct Logs {
    let store: JournalStore

    init() {
        let root: String = PathTools.normalize(NSTemporaryDirectory()) + "/tocsin-maintenance-" + UUID().uuidString.prefix(8)
        store = JournalStore(layout: StorageLayout(root: root), timeZone: utc)
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: store.layout.root)
    }

    /// A red Bash pre event, its decision a second later and its post two seconds later.
    func call(_ command: String, id: String, at time: Date) throws -> JournalEntry {
        let context: EventContext = EventContext(sessionID: "s1", toolUseID: id, cwd: "/Users/user/proj")
        let pre: JournalEntry = JournalEntry(event: .pre, call: .bash(command: command, runInBackground: false), level: .red,
                                             project: Project(root: "/Users/user/proj"), context: context, at: time)
        var decision: JournalEntry = pre.followUp(.decision, at: time.addingTimeInterval(1))
        decision.decision = .allow
        decision.decisionSource = .user
        var post: JournalEntry = pre.followUp(.post, at: time.addingTimeInterval(2))
        post.exitCode = 0
        for entry in [pre, decision, post] { try store.append(entry) }
        return pre
    }

    /// Makes empty day folders, as journals of those days.
    func touch(_ days: [String]) throws {
        for day in days { try AtomicFile.write(Data(), to: store.path(of: .all, day: day), permissions: 0o600) }
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }
}

private func settings(keep: LogDuration, compressAfter: LogDuration? = nil) -> LogSettings {
    LogSettings(retention: keep, compress: compressAfter != nil, compressAfter: compressAfter ?? LogDuration(value: 7, unit: .days))
}

@Suite("Journals: gzip")
struct GzipTests {
    @Test("Data comes back as it was; a damaged file, or one past the limit, is refused")
    func roundTrip() throws {
        let text: Data = Data(String(repeating: "{\"command\":\"git push\",\"level\":\"red\"}\n", count: 5000).utf8)
        for sample in [Data(), Data("x".utf8), text] {
            let packed: Data = try Gzip.compress(sample)
            #expect(packed.prefix(2) == Data([0x1f, 0x8b]), "a gzip header")
            #expect(try Gzip.decompress(packed) == sample)
        }
        #expect(try Gzip.compress(text).count * 10 < text.count)
        let packed: Data = try Gzip.compress(text)
        #expect(throws: Gzip.Failure.self) { try Gzip.decompress(packed.prefix(packed.count / 2)) }
        #expect(throws: Gzip.Failure.self) { try Gzip.decompress(Data("not gzip".utf8)) }
        #expect(throws: Gzip.Failure.self) { try Gzip.decompress(packed, limit: 1000) }
    }
}

@Suite("Journals: log settings")
struct LogSettingsTests {
    @Test("Compression must surely come before deletion, a month counted as 28 to 31 days")
    func order() {
        func valid(_ keep: (Int, LogDuration.Unit), _ after: (Int, LogDuration.Unit)) -> Bool {
            settings(keep: LogDuration(value: keep.0, unit: keep.1), compressAfter: LogDuration(value: after.0, unit: after.1))
                .compressesBeforeDeletion
        }
        #expect(valid((3, .days), (48, .hours)))
        #expect(!valid((1, .months), (4, .weeks)), "February has exactly four weeks")
        #expect(valid((1, .months), (27, .days)))
        #expect(!valid((1, .months), (28, .days)))
        #expect(!valid((2, .days), (48, .hours)), "equal is not before")
        #expect(valid((2, .months), (1, .months)))
        #expect(!valid((1, .weeks), (7, .days)))
        #expect(valid((1, .weeks), (6, .days)))
        #expect(valid((120, .months), (120, .weeks)))
    }

    @Test("A hand-edited pair that breaks the order turns compression off; off, nothing is compressed")
    func effective() {
        let refused: LogSettings = settings(keep: LogDuration(value: 1, unit: .months), compressAfter: LogDuration(value: 4, unit: .weeks))
        #expect(refused.compress && refused.effectiveCompressAfter == nil)
        let accepted: LogSettings = settings(keep: LogDuration(value: 3, unit: .days), compressAfter: LogDuration(value: 48, unit: .hours))
        #expect(accepted.effectiveCompressAfter == LogDuration(value: 48, unit: .hours))
        #expect(settings(keep: LogDuration(value: 6, unit: .months)).effectiveCompressAfter == nil)
    }

    @Test("Older files' retention_months is read; values are clamped; a bad unit keeps the default; it is written anew")
    func reading() throws {
        let legacy: Settings = try Settings(json: Data(#"{"logs": {"retention_months": 3}}"#.utf8))
        #expect(legacy.logs.retention == LogDuration(value: 3, unit: .months) && !legacy.logs.compress)
        let both: Settings = try Settings(json: Data(#"{"logs": {"retention_months": 3, "retention": {"value": 2, "unit": "weeks"}}}"#.utf8))
        #expect(both.logs.retention == LogDuration(value: 2, unit: .weeks))
        let clamped: Settings = try Settings(json: Data(#"{"logs": {"retention": {"value": 500, "unit": "days"}, "compress": true, "compress_after": {"value": 0, "unit": "hours"}}}"#.utf8))
        #expect(clamped.logs.retention == LogDuration(value: 120, unit: .days))
        #expect(clamped.logs.compress && clamped.logs.compressAfter == LogDuration(value: 1, unit: .hours))
        let badUnit: Settings = try Settings(json: Data(#"{"logs": {"retention": {"value": 2, "unit": "years"}}}"#.utf8))
        #expect(badUnit.logs.retention == Settings.defaults.logs.retention)
        let written: String = String(decoding: try legacy.jsonData(), as: UTF8.self)
        #expect(!written.contains("retention_months") && written.contains("\"compress_after\""))
        #expect(try Settings(json: legacy.jsonData()) == legacy)
    }
}

@Suite("Journals: compact follow-ups")
struct CompactTests {
    @Test("Decisions and posts are written without the pre event's copies, and read back joined to it")
    func compact() throws {
        let logs: Logs = Logs()
        defer { logs.remove() }
        let pre: JournalEntry = try logs.call(String(repeating: "x", count: 2000), id: "t1", at: date("2026-12-10T10:00:00Z"))
        let lines: [String] = try String(contentsOfFile: logs.store.path(of: .all, day: "2026-12-10"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0].contains("xxxx") && lines[0].contains("\"session_id\""))
        for line in lines.dropFirst() {
            #expect(!line.contains("xxxx") && !line.contains("session_id") && !line.contains("project_root"))
            #expect(line.contains("\"ref\":\"\(pre.id)\"") && line.contains("\"tool_use_id\":\"t1\"") && line.contains("\"level\":\"red\""))
            #expect(line.count < 400)
        }
        let call: CallRecord = try #require(logs.store.calls(month: "2026-12").calls.first)
        #expect(call.entry.command == pre.command && call.decision?.decision == .allow && call.post?.exitCode == 0)
        // The red journal gets the follow-ups too, routed by their kept level
        #expect(logs.store.read(.red, day: "2026-12-10").entries.map(\.event) == [.pre, .decision, .post])
    }
}

@Suite("Journals: maintenance")
struct JournalMaintenanceTests {
    @Test("Month-long journals are split into days, then removed; a bad line goes with the line before")
    func split() throws {
        let logs: Logs = Logs()
        defer { logs.remove() }
        let store: JournalStore = logs.store
        let entries: [JournalEntry] = ["2026-11-30T23:59:00Z", "2026-12-01T00:00:00Z", "2026-12-01T08:00:00Z", "2026-12-17T12:00:00Z"]
            .enumerated().map { index, time in
                JournalEntry(event: .pre, call: .bash(command: "cmd\(index)", runInBackground: false), level: .red, project: nil,
                             context: EventContext(sessionID: "s", toolUseID: "t\(index)"), at: date(time))
            }
        var text: Data = Data()
        for (index, entry) in entries.enumerated() {
            text.append(try store.encodedLine(entry))
            if index == 2 { text.append(Data("not json\n".utf8)) }
        }
        try AtomicFile.write(text, to: store.legacyPath(of: .red, month: "2026-12"), permissions: 0o600)
        try AtomicFile.write(text, to: store.legacyPath(of: .all, month: "2026-12"), permissions: 0o600)
        #expect(store.months() == ["2026-12"])
        #expect(store.calls(month: "2026-12").calls.count == 4, "read before the split")
        #expect(store.findEntry(id: entries[3].id, in: .all, near: date("2026-12-17T13:00:00Z")) == entries[3])

        let report: JournalMaintenanceReport = store.maintain(settings(keep: LogDuration(value: 6, unit: .months)), now: date("2026-12-18T12:00:00Z"))
        #expect(report.split == ["2026-12"] && report.failures.isEmpty)
        #expect(!logs.exists(store.legacyPath(of: .red, month: "2026-12")))
        #expect(store.days() == ["2026-11-30", "2026-12-01", "2026-12-17"])
        #expect(store.read(.red, day: "2026-11-30").entries.map(\.command) == ["cmd0"])
        let first: JournalContents = store.read(.red, day: "2026-12-01")
        #expect(first.entries.map(\.command) == ["cmd1", "cmd2"] && first.invalidLines == 1)
        #expect(store.read(.all, day: "2026-12-17").entries.map(\.command) == ["cmd3"])
        #expect(store.calls(month: "2026-12").calls.count == 3 && store.calls(month: "2026-11").calls.count == 1)
    }

    @Test("Days are deleted whole once they ended longer ago than the retention, in any unit; other files stay")
    func prune() throws {
        let logs: Logs = Logs()
        defer { logs.remove() }
        let store: JournalStore = logs.store
        try logs.touch(["2026-05-31", "2026-06-17", "2026-06-18", "2026-12-15", "2026-12-16", "2026-12-17", "2026-12-18"])
        try AtomicFile.write(Data(), to: store.layout.logsFolder + "/notes.txt", permissions: 0o600)
        try AtomicFile.createFolder(store.layout.logsFolder + "/2026-12/drafts")
        let now: Date = date("2026-12-18T12:00:00Z")
        // Six months back is June 18 at noon: June 17 ended before, June 18 did not
        #expect(store.expiredDays(retention: LogDuration(value: 6, unit: .months), now: now) == ["2026-05-31", "2026-06-17"])
        // 36 hours back is December 17 at midnight: the 16th ended then
        #expect(store.expiredDays(retention: LogDuration(value: 36, unit: .hours), now: now).suffix(2) == ["2026-12-15", "2026-12-16"])
        #expect(store.expiredDays(retention: LogDuration(value: 1, unit: .days), now: now).last == "2026-12-16")
        #expect(store.expiredDays(retention: LogDuration(value: 1, unit: .hours), now: now).last == "2026-12-17")
        #expect(try store.prune(retention: LogDuration(value: 6, unit: .months), now: now) == ["2026-05-31", "2026-06-17"])
        #expect(!logs.exists(store.layout.logsFolder + "/2026-05"), "an emptied month goes too")
        #expect(store.days() == ["2026-06-18", "2026-12-15", "2026-12-16", "2026-12-17", "2026-12-18"])
        #expect(try store.prune(retention: LogDuration(value: 1, unit: .weeks), now: now) == ["2026-06-18"])
        #expect(logs.exists(store.layout.logsFolder + "/notes.txt") && logs.exists(store.layout.logsFolder + "/2026-12/drafts"))
        #expect(try store.prune(retention: LogDuration(value: 1, unit: .weeks), now: now).isEmpty)
    }

    @Test("Past days are compressed when asked, today never; reading, finding and later lines still work")
    func compress() throws {
        let logs: Logs = Logs()
        defer { logs.remove() }
        let store: JournalStore = logs.store
        let old: JournalEntry = try logs.call("rm -rf old", id: "t1", at: date("2026-12-16T10:00:00Z"))
        let recent: JournalEntry = try logs.call("rm -rf recent", id: "t2", at: date("2026-12-17T23:00:00Z"))
        _ = try logs.call("rm -rf today", id: "t3", at: date("2026-12-18T09:00:00Z"))
        let now: Date = date("2026-12-18T12:00:00Z")
        let before: [CallRecord] = store.calls(month: "2026-12").calls
        #expect(store.compressibleDays(after: LogDuration(value: 1, unit: .days), now: now) == ["2026-12-16"])
        #expect(store.compressibleDays(after: LogDuration(value: 1, unit: .hours), now: now) == ["2026-12-16", "2026-12-17"])

        let off: JournalMaintenanceReport = store.maintain(settings(keep: LogDuration(value: 6, unit: .months)), now: now)
        #expect(off.compressed.isEmpty)
        let report: JournalMaintenanceReport = store.maintain(settings(keep: LogDuration(value: 3, unit: .days),
                                                                       compressAfter: LogDuration(value: 1, unit: .hours)), now: now)
        #expect(report.compressed == ["2026-12-16", "2026-12-17"] && report.deleted.isEmpty && report.failures.isEmpty)
        for day in ["2026-12-16", "2026-12-17"] {
            #expect(!logs.exists(store.path(of: .all, day: day)) && logs.exists(store.path(of: .all, day: day) + ".gz"))
            #expect(!logs.exists(store.path(of: .yellow, day: day) + ".gz"), "no file for journals that had none")
        }
        #expect(logs.exists(store.path(of: .all, day: "2026-12-18")))
        #expect(store.calls(month: "2026-12").calls == before)
        #expect(store.findEntry(id: recent.id, in: .all, near: now) == recent)
        #expect(store.findEntry(id: old.id, in: .all, near: now) == nil, "only today and yesterday are searched")

        // A late line in a compressed day joins the compressed copy at the next pass
        var late: JournalEntry = recent.followUp(.decision, at: date("2026-12-17T23:59:00Z"))
        late.decision = .notExecuted
        try store.append(late)
        #expect(store.read(.all, day: "2026-12-17").entries.count == 4)
        let again: JournalMaintenanceReport = store.maintain(settings(keep: LogDuration(value: 3, unit: .days),
                                                                      compressAfter: LogDuration(value: 1, unit: .hours)), now: now)
        #expect(again.compressed == ["2026-12-17"])
        #expect(!logs.exists(store.path(of: .all, day: "2026-12-17")))
        #expect(store.read(.all, day: "2026-12-17").entries.map(\.event) == [.pre, .decision, .post, .decision])

        // Three days later, the retention deletes compressed days like the others
        let later: JournalMaintenanceReport = store.maintain(settings(keep: LogDuration(value: 3, unit: .days),
                                                                      compressAfter: LogDuration(value: 1, unit: .hours)),
                                                             now: date("2026-12-21T12:00:00Z"))
        #expect(later.deleted == ["2026-12-16", "2026-12-17"] && later.compressed == ["2026-12-18"])
        #expect(store.days() == ["2026-12-18"])
    }

    @Test("A compressed file that does not decompress is counted as one bad line")
    func damaged() throws {
        let logs: Logs = Logs()
        defer { logs.remove() }
        try AtomicFile.write(Data("garbage".utf8), to: logs.store.path(of: .all, day: "2026-12-10") + ".gz", permissions: 0o600)
        let contents: JournalContents = logs.store.read(.all, day: "2026-12-10")
        #expect(contents.entries.isEmpty && contents.invalidLines == 1)
    }
}

@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let start: Date = Date(timeIntervalSince1970: 1_797_350_400)

private func pre(_ command: String, level: Level = .yellow, toolUseID: String, at seconds: TimeInterval = 0) -> JournalEntry {
    let context: EventContext = EventContext(sessionID: "s1", toolUseID: toolUseID, cwd: "/Users/user/proj")
    return JournalEntry(event: .pre, call: .bash(command: command, runInBackground: false), level: level,
                        project: Project(root: "/Users/user/proj"), context: context, at: start.addingTimeInterval(seconds))
}

@Suite("Call log")
struct CallLogTests {
    @Test("Follow-ups join their pre event; the latest decision wins")
    func joins() {
        var log: CallLog = CallLog(capacity: 10)
        let push: JournalEntry = pre("git push", level: .red, toolUseID: "t1")
        #expect(log.add(push) == .added(push.id))
        #expect(log.add(pre("npm test", toolUseID: "t2", at: 1)) == .added(pre("npm test", toolUseID: "t2").id))
        var ask: JournalEntry = push.followUp(.decision, at: start.addingTimeInterval(2))
        ask.decision = .ask
        #expect(log.add(ask) == .updated(push.id))
        var terminal: JournalEntry = push.followUp(.decision, at: start.addingTimeInterval(5))
        terminal.decision = .allow
        terminal.decisionSource = .terminal
        log.add(terminal)
        var post: JournalEntry = push.followUp(.post, at: start.addingTimeInterval(6))
        post.exitCode = 0
        log.add(post)

        #expect(log.records.count == 2)
        let call: CallRecord = try! #require(log.record(id: push.id))
        #expect(call.pre == push)
        #expect(call.decision?.decision == .allow)
        #expect(call.post?.exitCode == 0)
        #expect(call.entry == push && call.level == .red && call.timestamp == start)
    }

    @Test("A follow-up whose pre event is unknown starts its own call, shown from that entry")
    func orphan() {
        var log: CallLog = CallLog(capacity: 10)
        let earlier: JournalEntry = pre("make build", toolUseID: "t9")
        let post: JournalEntry = earlier.followUp(.post, at: start.addingTimeInterval(3))
        #expect(log.add(post) == .added(earlier.id))
        let call: CallRecord = try! #require(log.record(id: earlier.id))
        #expect(call.pre == nil && call.entry == post && call.entry.command == "make build")
        // The pre event, read later from the journals, becomes what is shown
        log.add(earlier)
        #expect(log.record(id: earlier.id)?.entry == earlier)
    }

    @Test("Past the capacity, the oldest calls go, a quarter at a time, and lookups stay right")
    func bounded() {
        var log: CallLog = CallLog(capacity: 8)
        let entries: [JournalEntry] = (0..<9).map { pre("echo \($0)", toolUseID: "t\($0)", at: TimeInterval($0)) }
        for entry in entries { log.add(entry) }
        #expect(log.records.map(\.entry.command) == (3..<9).map { "echo \($0)" })
        #expect(log.record(id: entries[2].id) == nil)
        for entry in entries[3...] { #expect(log.record(id: entry.id)?.entry == entry) }
        #expect(log.add(entries[8].followUp(.post)) == .updated(entries[8].id))
    }

    @Test("A month's calls come from all.jsonl and files-web.jsonl, joined and in time order")
    func history() throws {
        let root: String = PathTools.normalize(NSTemporaryDirectory()) + "/tocsin-calls-" + UUID().uuidString.prefix(8)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let journal: JournalStore = JournalStore(layout: StorageLayout(root: root))
        let first: JournalEntry = pre("rm -rf build", level: .red, toolUseID: "t1")
        let edit: JournalEntry = JournalEntry(event: .pre, call: .fileEdit(tool: "Write", path: "/Users/user/proj/a.txt"), level: .normal,
                                              project: nil, context: EventContext(sessionID: "s1", toolUseID: "t2"), at: start.addingTimeInterval(1))
        var decision: JournalEntry = first.followUp(.decision, at: start.addingTimeInterval(2))
        decision.decision = .deny
        for entry in [first, edit, decision] { try journal.append(entry) }
        try FileManager.default.createDirectory(atPath: root + "/logs/" + journal.month(of: start), withIntermediateDirectories: true)
        let path: String = journal.path(of: .all, month: journal.month(of: start))
        let handle: FileHandle = try #require(FileHandle(forWritingAtPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n".utf8))
        try handle.close()

        let (calls, invalid): ([CallRecord], Int) = journal.calls(month: journal.month(of: start))
        #expect(invalid == 1)
        #expect(calls.map(\.id) == [first.id, edit.id])
        #expect(calls[0].decision?.decision == .deny)
        #expect(calls[1].entry.filePath == "/Users/user/proj/a.txt")
        #expect(journal.calls(month: "1999-01").calls.isEmpty)
    }
}

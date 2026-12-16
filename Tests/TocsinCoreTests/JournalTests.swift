@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// A fresh folder under the system's temporary directory.
private func scratchFolder() -> String {
    PathTools.normalize(NSTemporaryDirectory()) + "/tocsin-journal-tests-" + UUID().uuidString
}

private let utc: TimeZone = TimeZone(identifier: "UTC")!
private let paris: TimeZone = TimeZone(identifier: "Europe/Paris")!
private let newYearsEve: Date = ISO8601DateFormatter().date(from: "2026-12-31T23:30:00Z")!
private let project: Project = Project(root: "/Users/user/proj")
private let context: EventContext = EventContext(sessionID: "s1", toolUseID: "toolu_01", promptID: "p1", permissionMode: "default",
                                                 transcriptPath: "/Users/user/.claude/projects/p/s1.jsonl", cwd: "/Users/user/proj/src")

private func entry(_ call: ToolCall, level: Level, event: JournalEntry.Event = .pre, toolUseID: String = "toolu_01",
                   at date: Date = newYearsEve) -> JournalEntry {
    var context: EventContext = context
    context.toolUseID = toolUseID
    return JournalEntry(event: event, call: call, level: level, project: project, context: context, at: date)
}

private func object(_ line: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
}

@Suite("Journals: entries")
struct JournalEntryTests {
    @Test("A pre event carries the call, its classification and where it came from, in snake_case")
    func preEvent() throws {
        let classification: Classification = Classification(
            level: .red,
            matches: [RuleMatch(ruleID: "fs.rm", level: .red, culprit: "train.py:42 rm", note: nil),
                      RuleMatch(ruleID: "smart.tool-protection", level: .red, culprit: "~/.claude", isLocked: true),
                      RuleMatch(ruleID: "smart.dynamic-command", level: .yellow, culprit: "x", note: "dynamic command, not analyzable")],
            journal: .commands, project: project, usesSudo: true, runsInBackground: false)
        let call: ToolCall = .bash(command: "sudo python3 train.py", runInBackground: true)
        let pre: JournalEntry = JournalEntry.pre(call: call, classification: classification, context: context,
                                                 description: "Train the model", at: newYearsEve)
        let line: Data = try JournalStore(layout: StorageLayout(root: "/x"), timeZone: paris).encodedLine(pre)
        #expect(line.last == UInt8(ascii: "\n") && line.dropLast().allSatisfy { $0 != UInt8(ascii: "\n") })
        let json: [String: Any] = try object(line)
        #expect(json["id"] as? String == JournalEntry.preID(context))
        #expect(json["timestamp"] as? String == "2027-01-01T00:30:00.000+01:00")
        #expect(json["event"] as? String == "pre" && json["ref"] == nil)
        #expect(json["session_id"] as? String == "s1" && json["tool_use_id"] as? String == "toolu_01")
        #expect(json["prompt_id"] as? String == "p1" && json["permission_mode"] as? String == "default")
        #expect(json["transcript_path"] as? String == "/Users/user/.claude/projects/p/s1.jsonl")
        #expect(json["cwd"] as? String == "/Users/user/proj/src")
        #expect(json["project_name"] as? String == "proj" && json["project_root"] as? String == "/Users/user/proj")
        #expect(json["tool_name"] as? String == "Bash" && json["command"] as? String == "sudo python3 train.py")
        #expect(json["description"] as? String == "Train the model")
        #expect(json["run_in_background"] as? Bool == true && json["sudo"] as? Bool == true)
        #expect(json["level"] as? String == "red")
        let rules: [[String: Any]] = try #require(json["rules"] as? [[String: Any]])
        #expect(rules.map { $0["rule_id"] as? String } == ["fs.rm", "smart.tool-protection", "smart.dynamic-command"])
        #expect(rules[0]["culprit"] as? String == "train.py:42 rm" && rules[0]["note"] == nil && rules[0]["locked"] == nil)
        #expect(rules[1]["locked"] as? Bool == true)
        #expect(rules[2]["note"] as? String == "dynamic command, not analyzable" && rules[2]["level"] as? String == "yellow")
        for absent in ["agent_id", "agent_type", "file_path", "url", "decision", "exit_code", "allowed_by", "issues"] {
            #expect(json[absent] == nil, "\(absent)")
        }
        // Paths stay readable: no escaped slashes
        #expect(String(decoding: line, as: UTF8.self).contains("\"/Users/user/proj\""))
    }

    @Test("Each tool fills its own target field")
    func targets() {
        #expect(entry(.fileEdit(tool: "NotebookEdit", path: "/p/a.ipynb"), level: .normal).filePath == "/p/a.ipynb")
        #expect(entry(.read(path: "/p/.env"), level: .red).filePath == "/p/.env")
        #expect(entry(.search(tool: "Grep", path: nil), level: .yellow).filePath == nil)
        #expect(entry(.webFetch(url: "https://example.com/a"), level: .normal).url == "https://example.com/a")
        let search: JournalEntry = entry(.webSearch(query: "swift flock"), level: .normal)
        #expect(search.query == "swift flock" && search.toolName == "WebSearch")
        #expect(entry(.other(tool: "Agent"), level: .normal).toolName == "Agent")
    }

    @Test("Post and decision events point at the pre event, whichever process writes them")
    func references() throws {
        let pre: JournalEntry = entry(.bash(command: "git push", runInBackground: false), level: .red)
        let decision: JournalEntry = entry(.bash(command: "git push", runInBackground: false), level: .red, event: .decision)
        let post: JournalEntry = entry(.bash(command: "git push", runInBackground: false), level: .red, event: .post)
        #expect(decision.ref == pre.id && post.ref == pre.id)
        #expect(decision.id != pre.id && post.id != pre.id && decision.id != post.id)
        let other: JournalEntry = entry(.bash(command: "git push", runInBackground: false), level: .red, toolUseID: "toolu_02")
        #expect(other.id != pre.id)
        let uuid: UUID = try #require(UUID(uuidString: pre.id))
        #expect(uuid.uuid.6 >> 4 == 8 && uuid.uuid.8 >> 6 == 2)
        // Without a tool_use_id, ids are random and nothing is referenced
        let loose: JournalEntry = entry(.bash(command: "ls", runInBackground: false), level: .normal, event: .post, toolUseID: "")
        #expect(loose.ref == nil && UUID(uuidString: loose.id) != nil)
    }

    @Test("Every field round-trips through a journal line")
    func roundTrip() throws {
        var post: JournalEntry = entry(.bash(command: "npm run dev", runInBackground: true), level: .yellow, event: .post)
        post.agentID = "a1"
        post.agentType = "general-purpose"
        post.exitCode = 0
        post.durationMs = 18
        post.interrupted = false
        post.backgroundTaskID = "bxvp4lifq"
        post.backgroundOutputPath = "/private/tmp/claude-501/p/s1/tasks/bxvp4lifq.output"
        post.issues = ["settings.json could not be read, defaults used"]
        var decision: JournalEntry = entry(.bash(command: "git push", runInBackground: false), level: .red, event: .decision,
                                           at: newYearsEve.addingTimeInterval(0.25))
        decision.decision = .notExecuted
        decision.decisionSource = .terminal
        decision.waitMs = 120_000
        decision.allowedBy = ["e1"]
        let folder: String = scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let store: JournalStore = JournalStore(layout: StorageLayout(root: folder), timeZone: paris)
        try store.append(post)
        try store.append(decision)
        let back: JournalContents = store.read(.all, month: "2027-01")
        #expect(back.entries == [post, decision] && back.invalidLines == 0)
        let line: [String: Any] = try object(try store.encodedLine(decision))
        #expect(line["decision"] as? String == "not-executed" && line["decision_source"] as? String == "terminal")
    }
}

@Suite("Journals: files")
struct JournalFileTests {
    @Test("Bash events go to all, other tools to files-web, and colors to their own journal")
    func routes() {
        let bash: ToolCall = .bash(command: "x", runInBackground: false)
        #expect(JournalName.routes(for: entry(bash, level: .normal)) == [.all])
        #expect(JournalName.routes(for: entry(bash, level: .yellow)) == [.all, .yellow])
        #expect(JournalName.routes(for: entry(bash, level: .orange)) == [.all, .orange])
        #expect(JournalName.routes(for: entry(bash, level: .red)) == [.all, .red])
        #expect(JournalName.routes(for: entry(.fileEdit(tool: "Write", path: "/etc/hosts"), level: .red)) == [.filesWeb, .red])
        #expect(JournalName.routes(for: entry(.webFetch(url: "https://a"), level: .normal)) == [.filesWeb])
        #expect(JournalName.routes(for: entry(.read(path: "/p/.env"), level: .red)) == [.filesWeb, .red])
    }

    @Test("Entries land in their month's folder, in the journal's time zone, readable by the user only")
    func monthlyFolders() throws {
        let folder: String = scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let layout: StorageLayout = StorageLayout(root: folder)
        try JournalStore(layout: layout, timeZone: utc).append(entry(.bash(command: "git push", runInBackground: false), level: .red))
        try JournalStore(layout: layout, timeZone: paris).append(entry(.bash(command: "ls", runInBackground: false), level: .normal))
        let store: JournalStore = JournalStore(layout: layout, timeZone: utc)
        #expect(store.months() == ["2026-12", "2027-01"])
        #expect(store.read(.all, month: "2026-12").entries.map(\.command) == ["git push"])
        #expect(store.read(.red, month: "2026-12").entries.count == 1)
        #expect(store.read(.all, month: "2027-01").entries.map(\.command) == ["ls"])
        #expect(store.read(.red, month: "2027-01").entries.isEmpty)
        var info: stat = stat()
        #expect(stat(store.path(of: .all, month: "2026-12"), &info) == 0 && info.st_mode & 0o777 == 0o600)
        #expect(stat(layout.logsFolder + "/2026-12", &info) == 0 && info.st_mode & 0o777 == 0o700)
    }

    @Test("A line cut short by a dead writer damages only itself; bad lines are counted, not returned")
    func damagedLines() throws {
        let folder: String = scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let store: JournalStore = JournalStore(layout: StorageLayout(root: folder), timeZone: utc)
        let path: String = store.path(of: .all, month: "2026-12")
        try AtomicFile.write(Data("not json\n\n{\"id\": \"cut".utf8), to: path)
        try store.append(entry(.bash(command: "ls", runInBackground: false), level: .normal))
        let contents: JournalContents = store.read(.all, month: "2026-12")
        #expect(contents.entries.map(\.command) == ["ls"] && contents.invalidLines == 2)
        #expect(store.read(.yellow, month: "2026-12").entries.isEmpty)
    }

    @Test("A writer that cannot get the lock gives up after the timeout, and still writes the other journals")
    func lockTimeout() throws {
        let folder: String = scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let store: JournalStore = JournalStore(layout: StorageLayout(root: folder), timeZone: utc, lockTimeout: 0.05)
        let held: String = store.path(of: .all, month: "2026-12")
        try AtomicFile.write(Data(), to: held)
        let descriptor: Int32 = open(held, O_RDONLY)
        defer { close(descriptor) }
        #expect(flock(descriptor, LOCK_EX) == 0)
        #expect(throws: StorageError(operation: "lock", path: held, code: ETIMEDOUT)) {
            try store.append(entry(.bash(command: "git push", runInBackground: false), level: .red))
        }
        #expect(store.read(.red, month: "2026-12").entries.count == 1)
        flock(descriptor, LOCK_UN)
        try store.append(entry(.bash(command: "git push", runInBackground: false), level: .red))
        #expect(store.read(.all, month: "2026-12").entries.count == 1)
    }

    @Test("Pruning removes whole months past the retention and nothing else")
    func prune() throws {
        let folder: String = scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let store: JournalStore = JournalStore(layout: StorageLayout(root: folder), timeZone: utc)
        let names: [String] = (1...12).map { String(format: "2026-%02d", $0) } + ["2025-11", "2026-13", "notes"]
        for name in names {
            try AtomicFile.createFolder(store.layout.logsFolder + "/" + name)
        }
        let now: Date = try #require(ISO8601DateFormatter().date(from: "2026-12-15T12:00:00Z"))
        #expect(store.expiredMonths(retentionMonths: 1, now: now).count == 11, "what a shorter retention would delete")
        #expect(try store.prune(retentionMonths: 6, now: now) == ["2025-11", "2026-01", "2026-02", "2026-03", "2026-04", "2026-05"])
        #expect(store.months() == (6...12).map { String(format: "2026-%02d", $0) })
        let left: [String] = try FileManager.default.contentsOfDirectory(atPath: store.layout.logsFolder)
        #expect(left.contains("notes") && left.contains("2026-13"))
        #expect(try store.prune(retentionMonths: 6, now: now).isEmpty)
    }
}

@Suite("Journals: concurrent writers")
struct JournalConcurrencyTests {
    /// Checks that a journal holds exactly the expected lines, each whole.
    private func expectComplete(_ store: JournalStore, _ journal: JournalName, ids: Set<String>) {
        let contents: JournalContents = store.read(journal, month: "2026-12")
        #expect(contents.invalidLines == 0, "\(journal) has torn lines")
        let found: [String] = contents.entries.compactMap(\.toolUseID)
        #expect(found.count == ids.count, "\(journal): \(found.count) lines for \(ids.count) entries")
        #expect(Set(found) == ids, "\(journal) lost or duplicated lines")
    }

    @Test("Threads appending at once neither tear nor lose a line")
    func threads() throws {
        let folder: String = scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let store: JournalStore = JournalStore(layout: StorageLayout(root: folder), timeZone: utc)
        let date: Date = Date(timeIntervalSince1970: 1_796_860_800)
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for index in 0..<100 {
                var line: JournalEntry = entry(.bash(command: "rm x", runInBackground: false), level: .red,
                                               toolUseID: "\(worker)-\(index)", at: date)
                line.description = String(repeating: "t", count: 4000)
                try? store.append(line)
            }
        }
        let ids: Set<String> = Set((0..<8).flatMap { worker in (0..<100).map { "\(worker)-\($0)" } })
        expectComplete(store, .all, ids: ids)
        expectComplete(store, .red, ids: ids)
    }

    @Test("20 processes × 200 lines: no torn or lost line")
    func processes() throws {
        let root: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper: URL = root.appendingPathComponent(".build/debug/tocsin-stress")
        try #require(FileManager.default.isExecutableFile(atPath: helper.path), "build tocsin-stress first (swift test builds it)")
        let folder: String = scratchFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let workers: Int = 20
        let lines: Int = 200
        let processes: [Process] = try (0..<workers).map { worker in
            let process: Process = Process()
            process.executableURL = helper
            process.arguments = [folder, String(worker), String(lines), "3000"]
            try process.run()
            return process
        }
        for process in processes {
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        let store: JournalStore = JournalStore(layout: StorageLayout(root: folder), timeZone: utc)
        let ids: Set<String> = Set((0..<workers).flatMap { worker in (0..<lines).map { "\(worker)-\($0)" } })
        expectComplete(store, .all, ids: ids)
        expectComplete(store, .red, ids: ids)
    }
}

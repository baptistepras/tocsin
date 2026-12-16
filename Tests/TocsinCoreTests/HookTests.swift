@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// The repository's root folder.
private let repository: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

/// The project path the payloads were captured in, replaced by each sandbox's own project.
private let capturedProject: String = "/private/tmp/tocsin-probe"

/// A captured payload from `Tests/fixtures/payloads`, as text.
private func fixture(_ name: String) throws -> String {
    try String(contentsOf: repository.appendingPathComponent("Tests/fixtures/payloads/\(name).json"), encoding: .utf8)
}

/// What one run of the hook printed and returned.
private struct HookResult {
    var output: String
    var status: Int32
    var seconds: Double

    /// The `permissionDecision` printed, if any.
    var decision: String? { answer?["permissionDecision"] as? String }
    var reason: String? { answer?["permissionDecisionReason"] as? String }

    private var answer: [String: Any]? {
        guard let data = output.data(using: .utf8), !data.isEmpty,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return object["hookSpecificOutput"] as? [String: Any]
    }
}

/// A Tocsin folder, a home folder and a git project of their own, removed by `remove()`. The hook runs with
/// `--root` on the Tocsin folder and `HOME` set to the home folder.
private struct Sandbox {
    let folder: String
    var root: String { folder + "/t" }
    var home: String { folder + "/home" }
    var project: String { folder + "/home/proj" }
    var layout: StorageLayout { StorageLayout(root: root) }

    init() throws {
        try #require(FileManager.default.isExecutableFile(atPath: repository.appendingPathComponent(".build/debug/tocsin-hook").path),
                     "build tocsin-hook first (swift test builds it)")
        // Short, and with symlinks resolved as the hook resolves them: the socket path must stay under 104 bytes
        let temporary: String = PathTools.normalize(NSTemporaryDirectory())
        let resolved: String = realpath(temporary, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? temporary
        folder = resolved + "/th-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: project + "/.git", withIntermediateDirectories: true)
        try AtomicFile.createFolder(root)
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: folder)
    }

    /// A captured payload moved into this sandbox's project, with fields replaced or added.
    func payload(_ name: String, _ changes: [String: Any] = [:], input: [String: Any] = [:]) throws -> [String: Any] {
        let text: String = try fixture(name).replacingOccurrences(of: capturedProject, with: project)
        var object: [String: Any] = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        for (key, value) in changes { object[key] = value }
        if !input.isEmpty {
            var toolInput: [String: Any] = object["tool_input"] as? [String: Any] ?? [:]
            for (key, value) in input { toolInput[key] = value }
            object["tool_input"] = toolInput
        }
        return object
    }

    /// A Bash PreToolUse for a command, with its own `tool_use_id`.
    func bash(_ command: String, id: String, _ changes: [String: Any] = [:]) throws -> [String: Any] {
        var all: [String: Any] = changes
        all["tool_use_id"] = id
        return try payload("bash-pre", all, input: ["command": command])
    }

    /// The same call's PostToolUse.
    func post(of pre: [String: Any], _ changes: [String: Any] = [:]) throws -> [String: Any] {
        var post: [String: Any] = try payload("bash-post", changes)
        for key in ["tool_use_id", "tool_input", "session_id"] { post[key] = pre[key] }
        return post
    }

    /// An event of the session that is not about a tool call.
    func sessionEvent(_ name: String, transcript: String) throws -> [String: Any] {
        try payload("stop", ["hook_event_name": name, "transcript_path": transcript])
    }

    func run(_ payload: [String: Any]) throws -> HookResult {
        try run(raw: try JSONSerialization.data(withJSONObject: payload))
    }

    func run(raw: Data) throws -> HookResult {
        let process: Process = Process()
        process.executableURL = repository.appendingPathComponent(".build/debug/tocsin-hook")
        process.arguments = ["--root", root]
        var environment: [String: String] = ProcessInfo.processInfo.environment
        environment["HOME"] = home
        process.environment = environment
        let input: Pipe = Pipe()
        let output: Pipe = Pipe()
        process.standardInput = input
        process.standardOutput = output
        let start: ContinuousClock.Instant = ContinuousClock.now
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: raw)
        try input.fileHandleForWriting.close()
        let printed: Data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let elapsed: Duration = ContinuousClock.now - start
        return HookResult(output: String(decoding: printed, as: UTF8.self), status: process.terminationStatus,
                          seconds: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
    }

    /// Every entry of a journal this month.
    func entries(_ journal: JournalName) -> [JournalEntry] {
        let store: JournalStore = JournalStore(layout: layout)
        return store.read(journal, month: store.month(of: Date())).entries
    }

    func pendingFiles() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: layout.pendingFolder)) ?? []
    }

    func setRedTimeout(_ seconds: Int) throws {
        var settings: Settings = .defaults
        settings.banners.redTimeoutSeconds = seconds
        try TocsinFiles(layout: layout).save(settings)
    }

    func setProtectionsOff() throws {
        var settings: Settings = .defaults
        settings.protectionsOff = true
        try TocsinFiles(layout: layout).save(settings)
    }
}

/// A stand-in for the app: records what it receives, and answers decision requests as told.
private final class FakeApp: @unchecked Sendable {
    enum Behavior {
        case answer(DecisionReply.Verdict, allowedBy: [String]?)
        /// Keeps the request without answering, as a banner nobody clicks.
        case silent
    }

    private let lock: NSLock = NSLock()
    private var received: [IPCMessage] = []
    private var server: IPCServer?

    init(socket: String, behavior: Behavior) throws {
        let replies: DispatchQueue = DispatchQueue(label: "tocsin.tests.fake-app")
        let server: IPCServer = IPCServer(socketPath: socket) { [weak self] connection, message in
            self?.lock.withLock { self?.received.append(message) }
            guard case .decisionRequest(let request) = message, case .answer(let verdict, let allowedBy) = behavior else { return }
            replies.asyncAfter(deadline: .now() + 0.05) {
                connection.send(.decision(DecisionReply(id: request.id, verdict: verdict, allowedBy: allowedBy)))
            }
        }
        try server.start()
        self.server = server
    }

    var messages: [IPCMessage] { lock.withLock { received } }

    func stop() {
        server?.stop()
    }
}

@Suite("Hook: captured payloads")
struct HookPayloadTests {
    @Test("Every captured PreToolUse: no output, exit 0, and the journals SPEC 3.1 asks for")
    func preToolUse() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        let names: [String] = try FileManager.default.contentsOfDirectory(atPath: repository.appendingPathComponent("Tests/fixtures/payloads").path)
            .filter { $0.contains("-pre") }.map { String($0.dropLast(".json".count)) }.sorted()
        #expect(names.count == 16)
        var toolUseIDs: [String: String] = [:]
        for name in names {
            let payload: [String: Any] = try sandbox.payload(name, ["tool_use_id": "toolu_" + name])
            toolUseIDs[name] = "toolu_" + name
            let result: HookResult = try sandbox.run(payload)
            #expect(result.status == 0, "\(name)")
            #expect(result.output.isEmpty, "\(name): \(result.output)")
        }
        let all: [JournalEntry] = sandbox.entries(.all)
        let filesWeb: [JournalEntry] = sandbox.entries(.filesWeb)
        func logged(_ name: String, in entries: [JournalEntry]) -> JournalEntry? {
            entries.first { $0.toolUseID == toolUseIDs[name] }
        }
        // Bash: every call, with its level, mode, subagent and description
        for name in names where name.hasPrefix("bash-") {
            let entry: JournalEntry? = logged(name, in: all)
            #expect(entry?.event == .pre, "\(name)")
            #expect(entry?.projectRoot == sandbox.project, "\(name)")
        }
        #expect(logged("bash-pre", in: all)?.level == .normal)
        #expect(logged("bash-pre", in: all)?.description == "Print hello")
        #expect(logged("bash-pre-background", in: all)?.level == .yellow)
        #expect(logged("bash-pre-background", in: all)?.runInBackground == true)
        #expect(logged("bash-pre-mode-bypassPermissions", in: all)?.permissionMode == "bypassPermissions")
        #expect(logged("bash-pre-subagent", in: all)?.agentType == "general-purpose")
        #expect(sandbox.entries(.yellow).map(\.toolUseID) == [toolUseIDs["bash-pre-background"]])
        // File and web tools go to their own journal
        for name in ["edit-pre", "write-pre", "notebookedit-pre"] {
            #expect(logged(name, in: filesWeb)?.level == .normal, "\(name)")
            #expect(logged(name, in: filesWeb)?.filePath?.hasPrefix(sandbox.project) == true, "\(name)")
        }
        #expect(logged("webfetch-pre-subagent", in: filesWeb)?.url == "https://example.com")
        #expect(logged("websearch-pre", in: filesWeb)?.query == "example domain iana")
        // Ordinary reads and other tools are not journaled
        for name in ["read-pre", "toolsearch-pre", "agent-pre"] {
            #expect(logged(name, in: all + filesWeb) == nil, "\(name)")
        }
        #expect(all.count + filesWeb.count == 16 - 3)
        #expect(sandbox.entries(.red).isEmpty && sandbox.pendingFiles().isEmpty)
    }

    @Test("Post events point at the pre event, with exit code, duration, interruption and background task")
    func postToolUse() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        let plain: [String: Any] = try sandbox.payload("bash-pre")
        let failing: [String: Any] = try sandbox.payload("bash-post-failure", ["hook_event_name": "PreToolUse"])
        let background: [String: Any] = try sandbox.payload("bash-post-background", ["hook_event_name": "PreToolUse"])
        for payload in [plain, failing, background] {
            #expect(try sandbox.run(payload).output.isEmpty)
        }
        for name in ["bash-post", "bash-post-failure", "bash-post-background"] {
            let result: HookResult = try sandbox.run(try sandbox.payload(name))
            #expect(result.status == 0 && result.output.isEmpty, "\(name)")
        }
        let all: [JournalEntry] = sandbox.entries(.all)
        func post(_ payload: [String: Any]) -> JournalEntry? {
            all.first { $0.event == .post && $0.toolUseID == payload["tool_use_id"] as? String }
        }
        func pre(_ payload: [String: Any]) -> JournalEntry? {
            all.first { $0.event == .pre && $0.toolUseID == payload["tool_use_id"] as? String }
        }
        #expect(post(plain)?.ref == pre(plain)?.id && pre(plain) != nil)
        #expect(post(plain)?.exitCode == 0)
        #expect(post(plain)?.durationMs == 843)
        #expect(post(plain)?.interrupted == false)
        #expect(post(plain)?.issues == nil)
        #expect(post(failing)?.exitCode == 1)
        #expect(post(failing)?.durationMs == 55)
        #expect(post(failing)?.ref == pre(failing)?.id)
        #expect(post(background)?.backgroundTaskID == "bxvp4lifq")
        #expect(post(background)?.backgroundOutputPath?.hasSuffix(".output") == true)
        // The post event takes the pre event's level: a background job stays yellow
        #expect(post(background)?.level == .yellow)
        #expect(sandbox.entries(.yellow).map(\.event) == [.pre, .post])

        // Without a pre event in the journal, the call is classified again, and that is noted
        let orphan: [String: Any] = try sandbox.payload("bash-post", ["tool_use_id": "toolu_orphan"])
        #expect(try sandbox.run(orphan).output.isEmpty)
        let entry: JournalEntry? = sandbox.entries(.all).first { $0.toolUseID == "toolu_orphan" }
        #expect(entry?.event == .post && entry?.ref != nil && entry?.level == .normal)
        #expect(entry?.issues == ["pre event not found; level computed again"])
        // An ordinary read's post is not journaled, as its pre was not
        #expect(try sandbox.run(try sandbox.payload("read-post")).output.isEmpty)
        #expect(sandbox.entries(.filesWeb).isEmpty)
    }

    @Test("Exit codes are read from the first line of the error")
    func exitCodes() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        let cases: [(String, Int?)] = [("Exit code 127\nzsh: command not found: x", 127), ("Exit code 2", 2),
                                       ("Command timed out", nil), ("Error: Exit code 1", nil)]
        for (index, (error, expected)) in cases.enumerated() {
            let payload: [String: Any] = try sandbox.payload("bash-post-failure", ["error": error, "tool_use_id": "toolu_x\(index)"])
            #expect(try sandbox.run(payload).output.isEmpty)
            #expect(sandbox.entries(.all).first { $0.toolUseID == "toolu_x\(index)" }?.exitCode == expected, "\(error)")
        }
    }
}

@Suite("Hook: red calls", .serialized)
struct HookRedTests {
    @Test("Allowed or denied in the app: the answer goes to Claude Code, the decision to the journal")
    func appDecides() throws {
        for (verdict, allowedBy) in [(DecisionReply.Verdict.allow, ["E1"]), (.deny, nil)] {
            let sandbox: Sandbox = try Sandbox()
            defer { sandbox.remove() }
            let app: FakeApp = try FakeApp(socket: sandbox.layout.socket, behavior: .answer(verdict, allowedBy: allowedBy))
            defer { app.stop() }
            let result: HookResult = try sandbox.run(try sandbox.bash("git push origin main", id: "toolu_red"))
            #expect(result.status == 0)
            #expect(result.decision == verdict.rawValue)
            #expect(result.reason == (verdict == .allow ? "Allowed by the user in Tocsin" : "Denied by the user in Tocsin"))
            let red: [JournalEntry] = sandbox.entries(.red)
            #expect(red.map(\.event) == [.pre, .decision])
            #expect(red.first?.rules?.first?.ruleID == "git.push")
            #expect(red.last?.ref == red.first?.id)
            #expect(red.last?.decision == (verdict == .allow ? .allow : .deny))
            #expect(red.last?.decisionSource == .user)
            #expect(red.last?.allowedBy == allowedBy)
            #expect((red.last?.waitMs ?? -1) >= 50)
            #expect(sandbox.entries(.all).count == 2)
            #expect(sandbox.pendingFiles().isEmpty)
            // The app got the request, then the decision event
            let request: DecisionRequest? = app.messages.compactMap { message -> DecisionRequest? in
                if case .decisionRequest(let request) = message { return request }
                return nil
            }.first
            #expect(request?.timeoutMs == 120_000)
            #expect(request?.entry.command == "git push origin main")
            #expect(request?.entry.description == "Print hello")
        }
    }

    @Test("No app: Claude Code's prompt decides, and the call waits for the terminal's answer")
    func noApp() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        let pre: [String: Any] = try sandbox.bash("rm -rf build", id: "toolu_rm")
        let result: HookResult = try sandbox.run(pre)
        #expect(result.decision == "ask")
        #expect(result.reason == "Tocsin flagged this call as red (rm), and the Tocsin app is not running.")
        #expect(result.seconds < 2)
        #expect(sandbox.entries(.red).last?.decisionSource == .appUnreachable)
        #expect(sandbox.pendingFiles().count == 1)
        // Allowed in the terminal: the call ran, and its PostToolUse settles it
        #expect(try sandbox.run(try sandbox.post(of: pre)).output.isEmpty)
        let red: [JournalEntry] = sandbox.entries(.red)
        #expect(red.map(\.event) == [.pre, .decision, .decision, .post])
        #expect(red[2].decision == .allow && red[2].decisionSource == .terminal && red[2].ref == red[0].id)
        #expect(red[3].ref == red[0].id && red[3].exitCode == 0)
        #expect(sandbox.pendingFiles().isEmpty)
    }

    @Test("An app that does not answer in time: the blocking timeout from settings.json, then the prompt")
    func timeout() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.setRedTimeout(1)
        let app: FakeApp = try FakeApp(socket: sandbox.layout.socket, behavior: .silent)
        defer { app.stop() }
        let result: HookResult = try sandbox.run(try sandbox.bash("git push", id: "toolu_slow"))
        #expect(result.decision == "ask")
        #expect(result.reason == "Tocsin flagged this call as red (git push) and got no answer in the app in time.")
        #expect(result.seconds >= 1 && result.seconds < 3)
        let decision: JournalEntry? = sandbox.entries(.red).last
        #expect(decision?.decision == .ask && decision?.decisionSource == .timeoutFallback)
        #expect((decision?.waitMs ?? 0) >= 1000)
        #expect(sandbox.pendingFiles().count == 1)
    }

    @Test("Refusals in the terminal are read from the transcript at the next prompt, Stop or SessionEnd")
    func terminalOutcomes() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        let transcript: String = repository.appendingPathComponent("Tests/fixtures/transcripts/session.jsonl").path
        // In the fixture: toolu_A ran, toolu_C was refused in the terminal, toolu_D was blocked by a hook,
        // toolu_E has no result yet, and toolu_Z is not there
        for id in ["toolu_A", "toolu_C", "toolu_D", "toolu_E", "toolu_Z"] {
            #expect(try sandbox.run(try sandbox.bash("git push", id: id, ["transcript_path": transcript])).decision == "ask")
        }
        #expect(sandbox.pendingFiles().count == 5)
        func settled() -> [String: JournalEntry] {
            let entries: [JournalEntry] = sandbox.entries(.red).filter { $0.decisionSource == .terminal }
            return Dictionary(entries.map { ($0.toolUseID ?? "", $0) }, uniquingKeysWith: { first, _ in first })
        }
        // A new prompt: what the transcript shows is settled; a call without a result may still be running
        #expect(try sandbox.run(try sandbox.sessionEvent("UserPromptSubmit", transcript: transcript)).output.isEmpty)
        #expect(settled()["toolu_A"]?.decision == .allow)
        #expect(settled()["toolu_C"]?.decision == .deny)
        #expect(settled()["toolu_D"]?.decision == .notExecuted)
        #expect(settled()["toolu_D"]?.issues == ["blocked by another hook"])
        #expect(settled()["toolu_E"] == nil && settled()["toolu_Z"] == nil)
        #expect(sandbox.pendingFiles().count == 2)
        // The turn ended: a call with no result never ran
        #expect(try sandbox.run(try sandbox.sessionEvent("Stop", transcript: transcript)).output.isEmpty)
        #expect(settled()["toolu_E"]?.decision == .notExecuted)
        #expect(settled()["toolu_Z"] == nil)
        // The session ended: even a call missing from the transcript is closed
        #expect(try sandbox.run(try sandbox.sessionEvent("SessionEnd", transcript: transcript)).output.isEmpty)
        #expect(settled()["toolu_Z"]?.decision == .notExecuted)
        #expect(settled()["toolu_Z"]?.issues == ["call not found in the transcript"])
        #expect(sandbox.pendingFiles().isEmpty)
        // Each call is settled once, pointing at its pre event
        let red: [JournalEntry] = sandbox.entries(.red)
        #expect(red.filter { $0.decisionSource == .terminal }.count == 5)
        for entry in red where entry.decisionSource == .terminal {
            #expect(entry.ref == red.first { $0.event == .pre && $0.toolUseID == entry.toolUseID }?.id)
        }
        // Another session's events leave these calls alone
        #expect(try sandbox.run(try sandbox.bash("git push", id: "toolu_C", ["transcript_path": transcript, "session_id": "other"])).decision == "ask")
        #expect(try sandbox.run(try sandbox.sessionEvent("Stop", transcript: transcript)).output.isEmpty)
        #expect(sandbox.pendingFiles().count == 1)
    }

    @Test("A call covered by always allow is orange: no output, no waiting, the entries named")
    func alwaysAllowed() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        let context: ClassificationContext = ClassificationContext(cwd: sandbox.project, home: sandbox.home, temporaryDirectory: nil)
        let classification: Classification = Classifier(rules: try RuleBook.loadDefaults()).classify(command: "git push", context: context)
        var allowlist: Allowlist = Allowlist()
        let created: [AllowEntry] = try allowlist.allow(classification, subject: "git push", scope: .ruleEverywhere)
        try TocsinFiles(layout: sandbox.layout).save(allowlist)
        let result: HookResult = try sandbox.run(try sandbox.bash("git push origin main", id: "toolu_orange"))
        #expect(result.output.isEmpty && result.status == 0)
        #expect(sandbox.entries(.orange).map(\.allowedBy) == [created.map(\.id)])
        #expect(sandbox.entries(.red).isEmpty && sandbox.pendingFiles().isEmpty)
    }

    @Test("Protections off: a red call does not wait, the app gets it as an event, the journal says why")
    func protectionsOff() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.setProtectionsOff()
        let result: HookResult = try sandbox.run(try sandbox.bash("git push", id: "toolu_free"))
        #expect(result.output.isEmpty && result.status == 0 && result.seconds < 2)
        let red: [JournalEntry] = sandbox.entries(.red)
        #expect(red.map(\.event) == [.pre, .decision])
        #expect(red.first?.level == .red)
        #expect(red.last?.decision == .allow && red.last?.decisionSource == .protectionsOff && red.last?.ref == red.first?.id)
        #expect(sandbox.pendingFiles().isEmpty)
    }

    @Test("Protections off: tool protection and the built-in locked rules still block")
    func protectionsOffLocked() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.setProtectionsOff()
        let result: HookResult = try sandbox.run(try sandbox.bash("touch ~/.claude/settings.json", id: "toolu_locked"))
        #expect(result.decision == "ask")
        #expect(sandbox.entries(.red).last?.decisionSource == .appUnreachable)
        let stop: HookResult = try sandbox.run(try sandbox.bash("pkill Tocsin", id: "toolu_stop"))
        #expect(stop.decision == "ask")
        #expect(sandbox.entries(.red).last?.decisionSource == .appUnreachable)
        #expect(sandbox.entries(.red).first { $0.id == "toolu_stop" || $0.rules?.contains { $0.ruleID == "locked.stop-tocsin" } == true }?
            .rules?.first { $0.ruleID == "locked.stop-tocsin" }?.locked == true)
    }

    @Test("Red file edits: a protected file is red and goes to the files and red journals")
    func redEdit() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        let payload: [String: Any] = try sandbox.payload("edit-pre", ["tool_use_id": "toolu_settings"],
                                                         input: ["file_path": sandbox.home + "/.claude/settings.json"])
        #expect(try sandbox.run(payload).decision == "ask")
        #expect(sandbox.entries(.filesWeb).map(\.event) == [.pre, .decision])
        #expect(sandbox.entries(.red).first?.rules?.first?.locked == true)
        #expect(sandbox.entries(.all).isEmpty)
    }
}

@Suite("Hook: errors")
struct HookErrorTests {
    @Test("A payload that cannot be used is answered with ask, and logged")
    func badPayloads() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        let garbage: HookResult = try sandbox.run(raw: Data("not json".utf8))
        #expect(garbage.status == 0 && garbage.decision == "ask")
        #expect(garbage.reason == "Tocsin could not check this call: payload is not a JSON object.")
        let empty: HookResult = try sandbox.run(raw: Data())
        #expect(empty.decision == "ask")

        var missing: [String: Any] = try sandbox.payload("bash-pre", ["tool_use_id": "toolu_nocommand"])
        missing["tool_input"] = ["description": "No command"]
        let result: HookResult = try sandbox.run(missing)
        #expect(result.decision == "ask")
        #expect(result.reason == "Tocsin could not check this call: Bash input lacks a required field.")
        let logged: [JournalEntry] = sandbox.entries(.all)
        #expect(logged.map(\.event) == [.pre, .decision])
        #expect(logged.last?.decisionSource == .hookError)
        #expect(logged.first?.issues == ["Bash input lacks a required field"])
        #expect(sandbox.entries(.filesWeb).filter { $0.issues == ["payload is not a JSON object"] }.count == 2)
    }

    @Test("Damaged files: the defaults apply, and the issue is logged with the call")
    func damagedFiles() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        for file in [sandbox.layout.rulesFile, sandbox.layout.allowlistFile, sandbox.layout.settingsFile] {
            try AtomicFile.write(Data("{ damaged".utf8), to: file)
        }
        #expect(try sandbox.run(try sandbox.bash("ls", id: "toolu_ls")).output.isEmpty)
        #expect(sandbox.entries(.all).last?.issues?.count == 1)
        #expect(sandbox.entries(.all).last?.issues?.first?.hasPrefix("rules.json: ") == true)
        #expect(try sandbox.run(try sandbox.bash("git push", id: "toolu_push")).decision == "ask")
        let issues: [String] = sandbox.entries(.red).first?.issues ?? []
        #expect(issues.map { String($0.prefix { $0 != ":" }) } == ["rules.json", "allowlist.json", "settings.json"])
    }

    @Test("Other events and unknown ones print nothing")
    func otherEvents() throws {
        let sandbox: Sandbox = try Sandbox()
        defer { sandbox.remove() }
        for name in ["bash-permission-request", "stop"] {
            let result: HookResult = try sandbox.run(try sandbox.payload(name))
            #expect(result.status == 0 && result.output.isEmpty, "\(name)")
        }
        #expect(try sandbox.run(try sandbox.payload("stop", ["hook_event_name": "SomethingNew"])).output.isEmpty)
        #expect(sandbox.entries(.all).isEmpty && sandbox.entries(.filesWeb).isEmpty)
    }
}

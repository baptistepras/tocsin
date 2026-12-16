@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// Two projects and Claude Code's settings, on a virtual disk.
private let disk: VirtualFileSystem = VirtualFileSystem(files: [
    "/Users/user/app/.git/",
    "/Users/user/lib/.git/",
    "/Users/user/.claude/settings.json",
    "/Users/user/.claude/CLAUDE.md",
])

private let app: String = "/Users/user/app"
private let lib: String = "/Users/user/lib"

/// Classifies a call in a project.
private func classify(_ call: ToolCall, in project: String) throws -> Classification {
    let classifier: Classifier = Classifier(rules: try RuleBook.loadDefaults(), fileSystem: disk, clock: FrozenClock())
    let context: ClassificationContext = ClassificationContext(cwd: project, home: "/Users/user", temporaryDirectory: nil)
    return classifier.classify(call, context: context)
}

/// Classifies a shell command in a project.
private func classify(_ command: String, in project: String = app) throws -> Classification {
    try classify(.bash(command: command, runInBackground: false), in: project)
}

/// Classifies a command, then applies the allowlist.
private func level(_ command: String, in project: String = app, with allowlist: Allowlist) throws -> Level {
    let call: ToolCall = .bash(command: command, runInBackground: false)
    return allowlist.apply(to: try classify(call, in: project), subject: call.subject).level
}

/// Sequential ids, so tests can name entries.
private func counter() -> () -> String {
    var next: Int = 0
    return {
        next += 1
        return "e\(next)"
    }
}

/// An allowlist holding one entry for a command, in the given scope.
private func allowing(_ command: String, scope: AllowScope, in project: String = app) throws -> Allowlist {
    var allowlist: Allowlist = Allowlist()
    let call: ToolCall = .bash(command: command, runInBackground: false)
    try allowlist.allow(try classify(call, in: project), subject: call.subject, scope: scope, makeID: counter())
    return allowlist
}

@Suite("Always allow: scopes")
struct AllowScopeTests {
    @Test("This exact command, in this project")
    func exact() throws {
        let allowlist: Allowlist = try allowing("git push origin main", scope: .exactCommand)
        #expect(try level("git push origin main", with: allowlist) == .orange)
        #expect(try level("  git push origin main\n", with: allowlist) == .orange)
        #expect(try level("git push origin dev", with: allowlist) == .red)
        #expect(try level("git push origin main", in: lib, with: allowlist) == .red)
    }

    @Test("This rule, in this project")
    func ruleInProject() throws {
        let allowlist: Allowlist = try allowing("git push origin main", scope: .ruleInProject)
        #expect(allowlist.entries.first?.ruleID == "git.push")
        #expect(try level("git push origin dev", with: allowlist) == .orange)
        #expect(try level("git push --force", with: allowlist) == .orange)
        #expect(try level("git push origin main", in: lib, with: allowlist) == .red)
        #expect(try level("git reset --hard", with: allowlist) == .red)
    }

    @Test("This rule, everywhere")
    func ruleEverywhere() throws {
        let allowlist: Allowlist = try allowing("git push", scope: .ruleEverywhere)
        #expect(allowlist.entries.first?.projectRoot == nil)
        #expect(try level("git push origin dev", with: allowlist) == .orange)
        #expect(try level("git push origin dev", in: lib, with: allowlist) == .orange)
    }

    @Test("Yellow and normal calls are not changed, and there is nothing to allow")
    func notRed() throws {
        let allowlist: Allowlist = try allowing("git push", scope: .ruleEverywhere)
        #expect(try level("git commit -m x", with: allowlist) == .yellow)
        #expect(try level("ls", with: allowlist) == .normal)
        let call: ToolCall = .bash(command: "ls", runInBackground: false)
        #expect(throws: AllowlistError.nothingToAllow) {
            var copy: Allowlist = allowlist
            try copy.allow(try classify(call, in: app), subject: call.subject, scope: .exactCommand)
        }
    }

    @Test("Yellow reasons next to covered red ones still give orange")
    func withYellow() throws {
        let allowlist: Allowlist = try allowing("git push", scope: .ruleInProject)
        #expect(try level("git push &", with: allowlist) == .orange)
    }
}

@Suite("Always allow: every red reason must be covered")
struct AllowCoverageTests {
    @Test("Partial coverage stays red")
    func partial() throws {
        let allowlist: Allowlist = try allowing("git push", scope: .ruleInProject)
        #expect(try level("git push && rm -rf build", with: allowlist) == .red)
    }

    @Test("Allowing a command with two red rules covers both")
    func both() throws {
        let allowlist: Allowlist = try allowing("git push && rm -rf build", scope: .ruleInProject)
        #expect(allowlist.entries.compactMap(\.ruleID).sorted() == ["fs.rm", "git.push"])
        #expect(try level("git push && rm -rf build", with: allowlist) == .orange)
        #expect(try level("rm -rf dist", with: allowlist) == .orange)
    }

    @Test("An exact entry covers only the reasons it was granted for")
    func exactReasons() throws {
        var allowlist: Allowlist = Allowlist()
        let project: Project = Project(root: app)
        let first: RuleMatch = RuleMatch(ruleID: "fs.rm", level: .red, culprit: "train.py:12 rm")
        let later: RuleMatch = RuleMatch(ruleID: "fs.rm", level: .red, culprit: "train.py:40 rm")
        let before: Classification = Classification(level: .red, matches: [first], journal: .commands, project: project,
                                                    usesSudo: false, runsInBackground: false)
        try allowlist.allow(before, subject: "python3 train.py", scope: .exactCommand, makeID: counter())
        #expect(allowlist.apply(to: before, subject: "python3 train.py").level == .orange)
        // The script gained another rm: same command, new red reason
        var after: Classification = before
        after.matches = [first, later]
        #expect(allowlist.apply(to: after, subject: "python3 train.py").level == .red)
        // Allowing again extends the same entry instead of adding one
        try allowlist.allow(after, subject: "python3 train.py", scope: .exactCommand, makeID: counter())
        #expect(allowlist.entries.count == 1)
        #expect(allowlist.entries[0].reasons?.count == 2)
        #expect(allowlist.apply(to: after, subject: "python3 train.py").level == .orange)
    }

    @Test("Allowing an already covered call adds nothing")
    func alreadyCovered() throws {
        var allowlist: Allowlist = try allowing("git push", scope: .ruleEverywhere)
        let call: ToolCall = .bash(command: "git push", runInBackground: false)
        let added: [AllowEntry] = try allowlist.allow(try classify(call, in: app), subject: call.subject, scope: .ruleInProject)
        #expect(added.isEmpty)
        #expect(allowlist.entries.count == 1)
    }

    @Test("The most specific covering entry gets the use")
    func specificity() throws {
        var allowlist: Allowlist = try allowing("git push", scope: .ruleEverywhere)
        allowlist.entries.append(AllowEntry(id: "exact", scope: .exactCommand, ruleID: nil, command: "git push",
                                            reasons: [AllowedReason(ruleID: "git.push", culprit: "git push")], projectRoot: app,
                                            createdAt: Date(), useCount: 0, lastUsedAt: nil))
        let result: Classification = allowlist.apply(to: try classify("git push"), subject: "git push")
        #expect(result.allowedBy == ["exact"])
    }
}

@Suite("Always allow: tool protection and other tools")
struct AllowLockTests {
    @Test("Tool protection can never be allowed")
    func locked() throws {
        let call: ToolCall = .bash(command: "rm ~/.claude/settings.json", runInBackground: false)
        let result: Classification = try classify(call, in: app)
        var allowlist: Allowlist = Allowlist()
        do {
            try allowlist.allow(result, subject: call.subject, scope: .ruleEverywhere)
            Issue.record("allowing a protected write should fail")
        } catch {
            #expect(error == .locked(ruleIDs: ["smart.tool-protection"]))
        }
        #expect(allowlist.entries.isEmpty)
    }

    @Test("Even with every other red rule allowed, a protected write stays red")
    func lockedStaysRed() throws {
        var allowlist: Allowlist = try allowing("rm -rf build", scope: .ruleEverywhere)
        try allowlist.allow(try classify("touch ../outside"), subject: "touch ../outside", scope: .ruleEverywhere, makeID: counter())
        #expect(try level("rm ../x", with: allowlist) == .orange)
        #expect(try level("rm ~/.claude/settings.json", with: allowlist) == .red)
    }

    @Test("File tools: an edit outside the project can be allowed, protected settings cannot")
    func fileTools() throws {
        var allowlist: Allowlist = Allowlist()
        let claudeMD: ToolCall = .fileEdit(tool: "Edit", path: "/Users/user/.claude/CLAUDE.md")
        try allowlist.allow(try classify(claudeMD, in: app), subject: claudeMD.subject, scope: .exactCommand)
        #expect(allowlist.apply(to: try classify(claudeMD, in: app), subject: claudeMD.subject).level == .orange)
        let settings: ToolCall = .fileEdit(tool: "Edit", path: "/Users/user/.claude/settings.json")
        let result: Classification = try classify(settings, in: app)
        #expect(throws: AllowlistError.self) {
            var copy: Allowlist = allowlist
            try copy.allow(result, subject: settings.subject, scope: .ruleEverywhere)
        }
    }
}

@Suite("Always allow: uses, revoke and storage")
struct AllowStorageTests {
    @Test("Uses are counted and revoking applies from now on")
    func usesAndRevoke() throws {
        var allowlist: Allowlist = try allowing("git push", scope: .ruleInProject)
        let result: Classification = allowlist.apply(to: try classify("git push"), subject: "git push")
        let when: Date = Date(timeIntervalSince1970: 1_800_000_000)
        allowlist.recordUse(of: result.allowedBy, at: when)
        allowlist.recordUse(of: result.allowedBy, at: when)
        #expect(allowlist.entries[0].useCount == 2)
        #expect(allowlist.entries[0].lastUsedAt == when)
        let removed: Bool = allowlist.revoke("e1")
        let removedAgain: Bool = allowlist.revoke("e1")
        #expect(removed)
        #expect(!removedAgain)
        #expect(try level("git push", with: allowlist) == .red)
    }

    @Test("The JSON format round-trips")
    func json() throws {
        var allowlist: Allowlist = try allowing("git push && rm -rf build", scope: .exactCommand)
        allowlist.entries[0].createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        let data: Data = try allowlist.jsonData()
        let text: String = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"scope\" : \"exact-command\""))
        #expect(text.contains("\"rule_id\" : \"git.push\""))
        #expect(text.contains("2027-01-15T08:00:00Z"))
        #expect(try Allowlist(json: data) == allowlist)
    }
}

/// The pre event of a classified call, after a trip through JSON as over the socket.
private func preEntry(_ call: ToolCall, in project: String = app, with allowlist: Allowlist = Allowlist()) throws -> JournalEntry {
    let classification: Classification = allowlist.apply(to: try classify(call, in: project), subject: call.subject)
    let entry: JournalEntry = JournalEntry.pre(call: call, classification: classification,
                                               context: EventContext(sessionID: "s", toolUseID: "t", cwd: project))
    let encoder: JSONEncoder = JSONLines.encoder(timeZone: .current)
    return try JSONLines.decoder(timeZone: .current).decode(JournalEntry.self, from: encoder.encode(entry))
}

@Suite("Always allow: from a journaled call, as the app does")
struct AllowFromEntryTests {
    @Test("The call is rebuilt from the entry, so the exact command matches what the hook compares")
    func calls() throws {
        let calls: [ToolCall] = [.bash(command: "  git push origin main\n", runInBackground: false), .fileEdit(tool: "Write", path: "/etc/hosts"),
                                 .fileEdit(tool: "NotebookEdit", path: "/tmp/n.ipynb"), .read(path: "/Users/user/.ssh/id_rsa"),
                                 .webFetch(url: "https://example.com"), .webSearch(query: "tocsin"), .search(tool: "Grep", path: nil)]
        for call in calls {
            let entry: JournalEntry = JournalEntry(event: .pre, call: call, level: .red, project: nil, context: EventContext())
            #expect(entry.call == call)
            #expect(entry.call?.subject == call.subject)
        }
    }

    @Test("Always allow from the entry turns the same call orange, in the chosen scope")
    func scopes() throws {
        let push: ToolCall = .bash(command: "git push origin main", runInBackground: false)
        let entry: JournalEntry = try preEntry(push)
        #expect(entry.canAlwaysAllow)
        var exact: Allowlist = Allowlist()
        let created: [AllowEntry] = try exact.allow(entry, scope: .exactCommand, makeID: counter())
        #expect(created.map(\.id) == ["e1"] && created[0].command == "git push origin main")
        #expect(try level("git push origin main", with: exact) == .orange)
        #expect(try level("git push origin dev", with: exact) == .red)
        var everywhere: Allowlist = Allowlist()
        try everywhere.allow(entry, scope: .ruleEverywhere, makeID: counter())
        #expect(try level("git push origin dev", in: lib, with: everywhere) == .orange)

        // The orange call keeps its red rules and names the entry, so the banner can revoke it
        let orange: JournalEntry = try preEntry(push, with: exact)
        #expect(orange.level == .orange && orange.allowedBy == ["e1"])
        #expect(!orange.redMatches.isEmpty && !orange.canAlwaysAllow)
        let revoked: Bool = exact.revoke("e1")
        #expect(revoked)
        #expect(try level("git push origin main", with: exact) == .red)
    }

    @Test("Tool protection cannot be always allowed, and a call that is not red has nothing to allow")
    func refused() throws {
        let locked: JournalEntry = try preEntry(.bash(command: "rm ~/.claude/settings.json", runInBackground: false))
        #expect(locked.level == .red && !locked.canAlwaysAllow)
        let touched: JournalEntry = try preEntry(.bash(command: "touch ~/.claude/settings.json", runInBackground: false))
        #expect(touched.level == .red && !touched.canAlwaysAllow, "the manual test's harmless locked command")
        #expect(locked.protectionWarnings == [.toolProtection] && touched.protectionWarnings == [.toolProtection],
                "Allow asks for a confirmation first")
        var allowlist: Allowlist = Allowlist()
        #expect(throws: AllowlistError.locked(ruleIDs: ["smart.tool-protection"])) { try allowlist.allow(locked, scope: .exactCommand) }
        let plain: JournalEntry = try preEntry(.bash(command: "ls", runInBackground: false))
        #expect(!plain.canAlwaysAllow)
        #expect(throws: AllowlistError.nothingToAllow) { try allowlist.allow(plain, scope: .exactCommand) }
        var noProject: JournalEntry = try preEntry(.bash(command: "git push", runInBackground: false))
        noProject.projectRoot = nil
        #expect(noProject.protectionWarnings.isEmpty)
        #expect(!noProject.canAlwaysAllow)
        #expect(allowlist.entries.isEmpty)
    }

    @Test("Built-in locked rules are never always allowed, and give their warnings, most serious first")
    func builtInLocked() throws {
        let stop: JournalEntry = try preEntry(.bash(command: "pkill Tocsin", runInBackground: false))
        #expect(stop.level == .red && !stop.canAlwaysAllow && stop.protectionWarnings == [.stopsTocsin])
        var allowlist: Allowlist = Allowlist()
        #expect(throws: AllowlistError.locked(ruleIDs: ["locked.stop-tocsin"])) { try allowlist.allow(stop, scope: .exactCommand) }
        let both: JournalEntry = try preEntry(.bash(command: "crontab -e && diskutil eraseDisk APFS Empty disk4 && pkill Tocsin",
                                                    runInBackground: false))
        #expect(both.protectionWarnings == [.stopsTocsin, .permanent, .persistence])
        // An allowlist entry for the plain rule does not lower a locked one
        let pushed: JournalEntry = try preEntry(.bash(command: "rm -rf old", runInBackground: false))
        try allowlist.allow(pushed, scope: .ruleEverywhere)
        #expect(try level("rm -rf ~", with: allowlist) == .red)
    }
}

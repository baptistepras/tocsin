@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let repository: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

/// A file of `Tests/fixtures/settings`.
private func settingsFixture(_ name: String) throws -> Data {
    try Data(contentsOf: repository.appendingPathComponent("Tests/fixtures/settings/\(name).json"))
}

private func parse(_ text: String) throws -> JSONValue {
    try JSONValue(parsing: Data(text.utf8))
}

/// The samples written as Claude Code writes its settings, so they must come back byte for byte.
private let formattedSamples: [String] = ["user", "other-hooks", "old-tocsin", "hooks-not-object"]

private let registration: HookRegistration = HookRegistration(hookPath: "/Users/user/Library/Application Support/Tocsin/bin/tocsin-hook")

/// A fresh folder with symlinks resolved, removed by `remove()`.
private struct Folder {
    let path: String

    init() throws {
        let temporary: String = PathTools.normalize(NSTemporaryDirectory())
        let resolved: String = realpath(temporary, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? temporary
        path = resolved + "/ti-" + UUID().uuidString.prefix(8)
        try AtomicFile.createFolder(path)
    }

    func file(_ name: String) -> String { path + "/" + name }

    func write(_ data: Data, to name: String, permissions: mode_t = 0o600) throws {
        try AtomicFile.write(data, to: file(name), permissions: permissions)
    }

    func text(_ name: String) -> String? {
        FileManager.default.contents(atPath: file(name)).map { String(decoding: $0, as: UTF8.self) }
    }

    func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }
}

private func permissions(_ path: String) -> mode_t {
    var info: stat = stat()
    _ = stat(path, &info)
    return info.st_mode & 0o777
}

/// Runs a program and returns its exit status and output.
@discardableResult
private func run(_ program: String, _ arguments: [String], environment changes: [String: String?] = [:],
                 input: Data = Data()) throws -> (status: Int32, output: String, error: String) {
    let process: Process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    var environment: [String: String] = ProcessInfo.processInfo.environment
    environment["CLAUDE_CONFIG_DIR"] = nil
    for (key, value) in changes { environment[key] = value }
    process.environment = environment
    let stdin: Pipe = Pipe()
    let stdout: Pipe = Pipe()
    let stderr: Pipe = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    try stdin.fileHandleForWriting.write(contentsOf: input)
    try stdin.fileHandleForWriting.close()
    let output: Data = stdout.fileHandleForReading.readDataToEndOfFile()
    let error: Data = stderr.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: output, as: UTF8.self), String(decoding: error, as: UTF8.self))
}

private var debugHook: String { repository.appendingPathComponent(".build/debug/tocsin-hook").path }
private var unhookScript: String { repository.appendingPathComponent("scripts/tocsin-unhook").path }

@Suite("Install: JSON that keeps its order")
struct JSONDocumentTests {
    @Test("Settings written as Claude Code writes them come back byte for byte, and mean the same")
    func roundTrip() throws {
        for name in formattedSamples {
            let data: Data = try settingsFixture(name)
            let value: JSONValue = try JSONValue(parsing: data)
            #expect(value.formatted() + "\n" == String(decoding: data, as: UTF8.self), "\(name)")
        }
        let compact: JSONValue = try JSONValue(parsing: try settingsFixture("compact"))
        #expect(compact["model"] == .string("opus"))
        #expect(compact["n"] == .number("1e3"))
    }

    @Test("Keys keep their order; duplicates keep their first place and last value; numbers stay as written")
    func order() throws {
        let value: JSONValue = try parse(#"{"z": 1, "a": [1.50, -0, 2E+3], "m": {"y": true, "x": null}, "z": 2}"#)
        guard case .object(let members) = value else { Issue.record("not an object"); return }
        #expect(members.map(\.key) == ["z", "a", "m"])
        #expect(value["z"] == .number("2"))
        #expect(value["a"] == .array([.number("1.50"), .number("-0"), .number("2E+3")]))
        var edited: JSONValue = value
        edited.set("a", .null)
        edited.set("new", .bool(false))
        edited.remove("m")
        #expect(edited.formatted() == "{\n  \"z\": 2,\n  \"a\": null,\n  \"new\": false\n}")
        #expect(try parse("{}").formatted() == "{}")
        #expect(try parse("[ ]").formatted() == "[]")
        #expect(try parse(#"{"a": {}, "b": []}"#).formatted() == "{\n  \"a\": {},\n  \"b\": []\n}")
    }

    @Test("Strings are escaped as JavaScript escapes them")
    func strings() throws {
        let value: JSONValue = try parse(#"["a\"b\\c\/d", "\u0001\b\f\n\r\t", "é ✓ 😀 \u00e9 \ud83d\ude00", "\u2028"]"#)
        #expect(value == .array([.string("a\"b\\c/d"), .string("\u{01}\u{08}\u{0C}\n\r\t"), .string("é ✓ 😀 é 😀"), .string("\u{2028}")]))
        #expect(value.formatted() == "[\n  \"a\\\"b\\\\c/d\",\n  \"\\u0001\\b\\f\\n\\r\\t\",\n  \"é ✓ 😀 é 😀\",\n  \"\u{2028}\"\n]")
        // A lone surrogate cannot be kept, and becomes U+FFFD
        #expect(try parse(#""\ud800x""#) == .string("\u{FFFD}x"))
        // A byte order mark is skipped
        #expect(try JSONValue(parsing: Data([0xEF, 0xBB, 0xBF]) + Data("{}".utf8)) == .object([]))
    }

    @Test("Invalid JSON is refused with its line and column")
    func errors() throws {
        #expect(throws: JSONSyntaxError(message: "expected a key in quotes", line: 4, column: 1)) {
            try JSONValue(parsing: try settingsFixture("invalid"))
        }
        let cases: [(String, String)] = [
            ("", "unexpected end of file"), ("{} x", "unexpected text after the JSON value"), ("[1,]", "unexpected character"),
            ("01", "unexpected text after the JSON value"), ("1.", "invalid number"), ("\"a", "unterminated string"),
            ("\"\\x\"", "invalid escape"), ("\"\\u12g4\"", "invalid \\u escape"), ("\"a\u{01}\"", "control character in a string"),
            ("tru", "unexpected character"), ("{\"a\" 1}", "expected ':' after the key"), ("[1 2]", "expected ',' or ']'"),
            (String(repeating: "[", count: 65), "nested too deeply"),
        ]
        for (text, message) in cases {
            do {
                _ = try parse(text)
                Issue.record("accepted: \(text.prefix(20))")
            } catch let error as JSONSyntaxError {
                #expect(error.message == message, "\(text.prefix(20))")
            }
        }
        #expect(throws: JSONSyntaxError.self) { try JSONValue(parsing: Data([0x22, 0xFF, 0x22])) }
    }

    @Test("The diff shows removed and added lines with a little context")
    func diff() {
        let old: String = "a\nb\nc\nd\ne\nf\ng\nh\n"
        let new: String = "a\nb\nC\nd\ne\nf\ng\nh\ni\n"
        #expect(LineDiff.unified(old: old, new: new) == "  a\n  b\n- c\n+ C\n  d\n  e\n…\n  g\n  h\n+ i\n")
        #expect(LineDiff.unified(old: old, new: old).isEmpty)
        #expect(LineDiff.unified(old: "", new: "x\n") == "+ x\n")
    }
}

@Suite("Install: Tocsin's entries in Claude Code's settings")
struct HookRegistrationTests {
    @Test("Merging, then removing, gives back the original settings, byte for byte")
    func identity() throws {
        for name in ["user", "other-hooks", "compact"] {
            let original: JSONValue = try JSONValue(parsing: try settingsFixture(name))
            let merged: JSONValue = try registration.merged(into: original)
            #expect(merged != original, "\(name)")
            let (restored, removed): (JSONValue, Int) = try HookRegistration.removing(from: merged)
            #expect(removed == 6, "\(name)")
            #expect(restored == original, "\(name)")
            #expect(restored.formatted() == original.formatted(), "\(name)")
        }
    }

    @Test("The entries: a blocking PreToolUse on the watched tools, and short logging hooks on the other events")
    func entries() throws {
        let merged: JSONValue = try registration.merged(into: .object([]))
        let expected: String = """
            {
              "hooks": {
                "PreToolUse": [
                  {
                    "matcher": "Bash|Write|Edit|MultiEdit|NotebookEdit|Read|Grep|Glob|WebFetch|WebSearch",
                    "hooks": [
                      {
                        "type": "command",
                        "command": "/Users/user/Library/Application Support/Tocsin/bin/tocsin-hook",
                        "args": [
                          "hook"
                        ],
                        "timeout": 86400,
                        "onFailure": "block"
                      }
                    ]
                  }
                ],
                "PostToolUse": [
            """
        #expect(merged.formatted().hasPrefix(expected))
        guard case .object(let events)? = merged["hooks"] else { Issue.record("no hooks"); return }
        #expect(events.map(\.key) == ["PreToolUse", "PostToolUse", "PostToolUseFailure", "UserPromptSubmit", "Stop", "SessionEnd"])
        #expect(merged["hooks"]?["Stop"]?.formatted().contains("\"timeout\": 30") == true)
        #expect(merged["hooks"]?["Stop"]?.formatted().contains("onFailure") == false)
        #expect(merged["hooks"]?["PostToolUseFailure"]?.formatted().contains("\"matcher\": \"Bash\"") == true)
        // Another folder than the standard one is passed to the hook
        let other: HookRegistration = HookRegistration.forLayout(StorageLayout(root: "/tmp/t"), standard: StorageLayout(root: "/x"))
        #expect(other.hookPath == "/tmp/t/bin/tocsin-hook")
        #expect(other.arguments == ["--root", "/tmp/t", "hook"])
        #expect(HookRegistration.forLayout(StorageLayout(root: "/x"), standard: StorageLayout(root: "/x")).arguments == ["hook"])
    }

    @Test("Other hooks and settings are left alone; Tocsin's groups go after them")
    func otherHooks() throws {
        let original: JSONValue = try JSONValue(parsing: try settingsFixture("other-hooks"))
        let merged: JSONValue = try registration.merged(into: original)
        guard case .array(let pre)? = merged["hooks"]?["PreToolUse"] else { Issue.record("no PreToolUse"); return }
        #expect(pre.count == 2)
        #expect(pre.first == original["hooks"]?["PreToolUse"].flatMap { if case .array(let list) = $0 { list.first } else { nil } })
        #expect(merged["hooks"]?["Notification"] == original["hooks"]?["Notification"])
        for key in ["permissions", "env", "statusLine"] {
            #expect(merged[key] == original[key], "\(key)")
        }
        guard case .object(let members) = merged else { return }
        #expect(members.map(\.key) == ["permissions", "hooks", "env", "statusLine"])
    }

    @Test("Installing twice changes nothing, wherever the entries sit; status tells installed, outdated and missing")
    func idempotent() throws {
        let original: JSONValue = try JSONValue(parsing: try settingsFixture("other-hooks"))
        #expect(try registration.status(of: original) == .missing)
        let merged: JSONValue = try registration.merged(into: original)
        #expect(try registration.status(of: merged) == .installed)
        #expect(try registration.merged(into: merged) == merged)
        // A group the user added after Tocsin's does not make it outdated
        var later: JSONValue = merged
        guard case .array(var pre)? = merged["hooks"]?["PreToolUse"], case .object(var events)? = merged["hooks"] else { return }
        pre.append(try parse(#"{"matcher": "Write", "hooks": [{"type": "command", "command": "lint"}]}"#))
        events[0].value = .array(pre)
        later.set("hooks", .object(events))
        #expect(try registration.status(of: later) == .installed)
        #expect(try registration.merged(into: later) == later)
        // An edited timeout, or a missing event, is outdated, and installing repairs it
        let edited: JSONValue = try parse(merged.formatted().replacingOccurrences(of: "\"timeout\": 86400", with: "\"timeout\": 600"))
        #expect(try registration.status(of: edited) == .outdated)
        #expect(try registration.status(of: try registration.merged(into: edited)) == .installed)
        var partial: JSONValue = merged
        var hooks: JSONValue = try #require(merged["hooks"])
        hooks.remove("SessionEnd")
        partial.set("hooks", hooks)
        #expect(try registration.status(of: partial) == .outdated)
        #expect(try registration.merged(into: partial)["hooks"]?["SessionEnd"] != nil)
        // Another path is outdated too: the binary moved
        let moved: HookRegistration = HookRegistration(hookPath: "/opt/tocsin/tocsin-hook")
        #expect(try moved.status(of: merged) == .outdated)
    }

    @Test("Older Tocsin entries are replaced; a handler sharing their group stays")
    func olderEntries() throws {
        let original: JSONValue = try JSONValue(parsing: try settingsFixture("old-tocsin"))
        #expect(try registration.status(of: original) == .outdated)
        let merged: JSONValue = try registration.merged(into: original)
        #expect(try registration.status(of: merged) == .installed)
        guard case .array(let pre)? = merged["hooks"]?["PreToolUse"] else { Issue.record("no PreToolUse"); return }
        #expect(pre.count == 2)
        #expect(pre[0] == (try parse(#"{"matcher": "*", "hooks": [{"type": "command", "command": "~/bin/audit.sh"}]}"#)))
        #expect(merged["hooks"]?["PermissionRequest"] == nil)
        #expect(try HookRegistration.removing(from: original).removed == 2)
    }

    @Test("Shapes Tocsin cannot change safely are refused; already empty lists stay")
    func shapes() throws {
        #expect(throws: HookSettingsError.hooksNotAnObject) {
            try registration.merged(into: try JSONValue(parsing: try settingsFixture("hooks-not-object")))
        }
        #expect(throws: HookSettingsError.notAnObject) { try registration.merged(into: .array([])) }
        #expect(throws: HookSettingsError.eventNotAnArray("Stop")) { try registration.merged(into: try parse(#"{"hooks": {"Stop": {}}}"#)) }
        // A list Claude Code would not read anyway is left alone by removal
        let odd: JSONValue = try parse(#"{"hooks": {"Custom": "x", "Stop": []}, "a": 1}"#)
        #expect(try HookRegistration.removing(from: odd) == (odd, 0))
        // Known edge: an empty list Tocsin added to is gone after removal
        let withEmpty: JSONValue = try parse(#"{"hooks": {"Stop": []}}"#)
        #expect(try HookRegistration.removing(from: try registration.merged(into: withEmpty)).settings == .object([]))
    }
}

@Suite("Install: the settings file")
struct ClaudeSettingsFileTests {
    @Test("An update backs up the old file, keeps its permissions, and prints a diff")
    func update() throws {
        let folder: Folder = try Folder()
        defer { folder.remove() }
        try folder.write(try settingsFixture("user"), to: "settings.json", permissions: 0o644)
        let file: ClaudeSettingsFile = ClaudeSettingsFile(path: folder.file("settings.json"))
        let now: Date = Date(timeIntervalSince1970: 1_797_350_400)
        let change: ClaudeSettingsFile.Change = try file.update(now: now) { settings throws(HookSettingsError) in
            try registration.merged(into: settings)
        }
        #expect(change.changed)
        #expect(change.diff.contains("+   \"hooks\": {"))
        #expect(!change.diff.contains("- "))
        #expect(permissions(folder.file("settings.json")) == 0o644)
        let backup: String = try #require(change.backupPath)
        #expect(FileManager.default.contents(atPath: backup) == (try settingsFixture("user")))
        #expect(permissions(backup) == 0o600)
        #expect(PathTools.lastComponent(backup).hasPrefix("settings.json.tocsin-backup-2026"))
        // The same update again: nothing written, no new backup
        let again: ClaudeSettingsFile.Change = try file.update(now: now) { settings throws(HookSettingsError) in
            try registration.merged(into: settings)
        }
        #expect(!again.changed && again.backupPath == nil && again.diff.isEmpty)
        #expect(folder.names().count == 2)
        // A second change in the same second gets its own backup name
        let removal: ClaudeSettingsFile.Change = try file.update(now: now) { settings throws(HookSettingsError) in
            try HookRegistration.removing(from: settings).settings
        }
        #expect(removal.backupPath == backup + "-2")
        #expect(folder.text("settings.json") == String(decoding: try settingsFixture("user"), as: UTF8.self))
    }

    @Test("A missing file is created; invalid JSON or an odd shape changes nothing at all")
    func missingAndInvalid() throws {
        let folder: Folder = try Folder()
        defer { folder.remove() }
        let missing: ClaudeSettingsFile = ClaudeSettingsFile(path: folder.file(".claude/settings.json"))
        let created: ClaudeSettingsFile.Change = try missing.update { settings throws(HookSettingsError) in try registration.merged(into: settings) }
        #expect(created.changed && created.backupPath == nil)
        #expect(permissions(folder.file(".claude/settings.json")) == 0o600)
        #expect(try registration.status(of: missing.read()) == .installed)

        for name in ["invalid", "hooks-not-object"] {
            try folder.write(try settingsFixture(name), to: name + ".json")
            let file: ClaudeSettingsFile = ClaudeSettingsFile(path: folder.file(name + ".json"))
            #expect(throws: ClaudeSettingsFile.Failure.self) {
                try file.update { settings throws(HookSettingsError) in try registration.merged(into: settings) }
            }
            #expect(FileManager.default.contents(atPath: folder.file(name + ".json")) == (try settingsFixture(name)))
        }
        #expect(folder.names() == [".claude", "hooks-not-object.json", "invalid.json"])
    }

    @Test("A symlinked settings file is changed where it really is, and stays a symlink")
    func symlink() throws {
        let folder: Folder = try Folder()
        defer { folder.remove() }
        try folder.write(try settingsFixture("user"), to: "dotfiles-settings.json")
        try FileManager.default.createSymbolicLink(atPath: folder.file("settings.json"), withDestinationPath: folder.file("dotfiles-settings.json"))
        let change: ClaudeSettingsFile.Change = try ClaudeSettingsFile(path: folder.file("settings.json")).update { settings throws(HookSettingsError) in
            try registration.merged(into: settings)
        }
        #expect(change.writtenPath == folder.file("dotfiles-settings.json"))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: folder.file("settings.json"))) == folder.file("dotfiles-settings.json"))
        #expect(folder.text("dotfiles-settings.json")?.contains("tocsin-hook") == true)
    }

    @Test("The settings file is in CLAUDE_CONFIG_DIR when it is set, else in ~/.claude")
    func defaultPath() {
        #expect(ClaudeSettingsFile.defaultPath(environment: ["HOME": "/Users/user"]) == "/Users/user/.claude/settings.json")
        #expect(ClaudeSettingsFile.defaultPath(environment: ["HOME": "/Users/user", "CLAUDE_CONFIG_DIR": "/Users/user/cc/"])
            == "/Users/user/cc/settings.json")
        #expect(ClaudeSettingsFile.defaultPath(environment: ["HOME": "/Users/user", "CLAUDE_CONFIG_DIR": ""]) == "/Users/user/.claude/settings.json")
    }
}

@Suite("Install: the app's installer and uninstaller")
struct InstallationTests {
    @Test("The helpers are copied executable into the bin folder, replacing older ones")
    func placeHelpers() throws {
        let folder: Folder = try Folder()
        defer { folder.remove() }
        try folder.write(Data("new hook".utf8), to: "hook")
        try folder.write(Data("new unhook".utf8), to: "unhook")
        let layout: StorageLayout = StorageLayout(root: folder.file("Tocsin"))
        try AtomicFile.createFolder(layout.binFolder)
        try AtomicFile.write(Data("old hook".utf8), to: layout.hookBinary, permissions: 0o755)
        try Installation.placeHelpers(hook: folder.file("hook"), unhook: folder.file("unhook"), layout: layout)
        #expect(FileManager.default.contents(atPath: layout.hookBinary) == Data("new hook".utf8))
        #expect(FileManager.default.contents(atPath: layout.unhookScript) == Data("new unhook".utf8))
        #expect(permissions(layout.hookBinary) == 0o755 && permissions(layout.unhookScript) == 0o755)
        #expect(try FileManager.default.contentsOfDirectory(atPath: layout.binFolder).sorted() == ["tocsin-hook", "tocsin-unhook"])
        #expect(throws: Installation.Failure.self) {
            try Installation.placeHelpers(hook: folder.file("missing"), unhook: nil, layout: layout)
        }
        #expect(FileManager.default.contents(atPath: layout.hookBinary) == Data("new hook".utf8))
    }

    @Test("Removing the hooks keeps the other settings; invalid JSON or a leftover entry stops the uninstall")
    func removeHooks() throws {
        let folder: Folder = try Folder()
        defer { folder.remove() }
        let other: Data = try settingsFixture("other-hooks")
        let merged: JSONValue = try registration.merged(into: JSONValue(parsing: other))
        try folder.write(Data((merged.formatted() + "\n").utf8), to: "settings.json")
        let file: ClaudeSettingsFile = ClaudeSettingsFile(path: folder.file("settings.json"))
        let change: ClaudeSettingsFile.Change = try Installation.removeHooks(file)
        #expect(change.changed && change.backupPath != nil)
        #expect(folder.text("settings.json") == String(decoding: other, as: UTF8.self))
        #expect(!(try Installation.removeHooks(file)).changed)

        try folder.write(try settingsFixture("invalid"), to: "invalid.json")
        #expect(throws: Installation.Failure.self) { try Installation.removeHooks(ClaudeSettingsFile(path: folder.file("invalid.json"))) }
        #expect(FileManager.default.contents(atPath: folder.file("invalid.json")) == (try settingsFixture("invalid")))

        let leftover: String = "{\n  \"hooks\": {\n    \"Stop\": {\"command\": \"tocsin-hook hook\"}\n  }\n}\n"
        try folder.write(Data(leftover.utf8), to: "leftover.json")
        #expect(throws: Installation.Failure.hooksStillThere(path: folder.file("leftover.json"))) {
            try Installation.removeHooks(ClaudeSettingsFile(path: folder.file("leftover.json")))
        }
    }

    @Test("Removing the files takes the whole folder, or everything but the journals")
    func removeFiles() throws {
        let folder: Folder = try Folder()
        defer { folder.remove() }
        let layout: StorageLayout = StorageLayout(root: folder.file("Tocsin"))
        func fill() throws {
            try layout.createFolders()
            try AtomicFile.createFolder(layout.logsFolder + "/2026-12")
            for file in [layout.settingsFile, layout.rulesFile, layout.hookBinary, layout.logsFolder + "/2026-12/all.jsonl"] {
                try AtomicFile.write(Data("x".utf8), to: file, permissions: 0o600)
            }
        }
        try fill()
        try Installation.removeFiles(layout, keepLogs: true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: layout.root) == ["logs"])
        #expect(FileManager.default.fileExists(atPath: layout.logsFolder + "/2026-12/all.jsonl"))
        try fill()
        try Installation.removeFiles(layout, keepLogs: false)
        #expect(!FileManager.default.fileExists(atPath: layout.root))
        try Installation.removeFiles(layout, keepLogs: false)
        #expect(folder.names().isEmpty)
    }
}

@Suite("Install: commands, tocsin-unhook and make install", .serialized)
struct InstallCommandTests {
    @Test("tocsin-unhook gives the same file as uninstall-hooks")
    func unhookMatches() throws {
        let folder: Folder = try Folder()
        defer { folder.remove() }
        try FileManager.default.createDirectory(atPath: folder.file("t/bin"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: debugHook, toPath: folder.file("t/bin/tocsin-hook"))
        for name in ["user", "other-hooks", "old-tocsin"] {
            try folder.write(try settingsFixture(name), to: "\(name).json")
            let install = try run(folder.file("t/bin/tocsin-hook"), ["--root", folder.file("t"), "install-hooks", "--settings", folder.file("\(name).json")])
            #expect(install.status == 0, "\(name): \(install.error)")
            try FileManager.default.copyItem(atPath: folder.file("\(name).json"), toPath: folder.file("\(name)-script.json"))
            let uninstall = try run(debugHook, ["uninstall-hooks", "--settings", folder.file("\(name).json")])
            #expect(uninstall.status == 0 && uninstall.output.contains("were removed"), "\(name)")
            let script = try run("/bin/sh", [unhookScript, folder.file("\(name)-script.json")])
            #expect(script.status == 0 && script.output.contains("removed 6 Tocsin hook(s)"), "\(name): \(script.output)")
            #expect(folder.text("\(name).json") == folder.text("\(name)-script.json"), "\(name)")
            #expect(permissions(folder.file("\(name)-script.json")) == 0o600, "\(name)")
        }
        #expect(folder.text("user.json") == String(decoding: try settingsFixture("user"), as: UTF8.self))
        // Nothing of Tocsin's, or invalid JSON: unchanged, and no backup
        for name in ["user", "invalid"] {
            try folder.write(try settingsFixture(name), to: "plain-\(name).json")
            let script = try run("/bin/sh", [unhookScript, folder.file("plain-\(name).json")])
            #expect(script.output.contains("nothing changed"), "\(name): \(script.output)")
            #expect(FileManager.default.contents(atPath: folder.file("plain-\(name).json")) == (try settingsFixture(name)))
        }
        #expect(folder.names().filter { $0.hasPrefix("plain-") && $0.contains("backup") }.isEmpty)
    }

    @Test("install-hooks refuses a missing binary; check-hooks reports the state")
    func checks() throws {
        let folder: Folder = try Folder()
        defer { folder.remove() }
        let settings: String = folder.file("settings.json")
        let refused = try run(debugHook, ["--root", folder.file("t"), "install-hooks", "--settings", settings])
        #expect(refused.status == 1 && refused.error.contains("missing or not executable"))
        #expect(!FileManager.default.fileExists(atPath: settings))
        #expect(try run(debugHook, ["--root", folder.file("t"), "check-hooks", "--settings", settings]).output.contains("not installed"))

        try FileManager.default.createDirectory(atPath: folder.file("t/bin"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: debugHook, toPath: folder.file("t/bin/tocsin-hook"))
        let hook: String = folder.file("t/bin/tocsin-hook")
        #expect(try run(hook, ["--root", folder.file("t"), "install-hooks", "--settings", settings]).status == 0)
        let installed = try run(hook, ["--root", folder.file("t"), "check-hooks", "--settings", settings])
        #expect(installed.status == 0 && installed.output.contains("Hooks: installed"))
        try FileManager.default.removeItem(atPath: hook)
        let broken = try run(debugHook, ["--root", folder.file("t"), "check-hooks", "--settings", settings])
        #expect(broken.status == 1 && broken.output.contains("Binary: missing") && broken.output.contains("tocsin-unhook"))
        #expect(try run(debugHook, ["self-test"]).output.hasPrefix("self-test: ok"))
        #expect(try run(debugHook, ["unknown-command"]).status == 2)
    }

    @Test("make install's script installs, self-tests and registers; uninstall removes entries first, then files")
    func installAndUninstall() throws {
        let home: Folder = try Folder()
        defer { home.remove() }
        try AtomicFile.createFolder(home.file(".claude"))
        try home.write(try settingsFixture("other-hooks"), to: ".claude/settings.json")
        let environment: [String: String?] = ["HOME": home.path]
        let install = try run("/bin/sh", [repository.appendingPathComponent("scripts/install.sh").path, debugHook], environment: environment)
        #expect(install.status == 0, "\(install.error)")
        #expect(install.output.contains("self-test: ok"))
        #expect(install.output.contains("Tocsin's hooks are installed"))
        let root: String = home.file("Library/Application Support/Tocsin")
        #expect(permissions(root + "/bin/tocsin-hook") == 0o755)
        #expect(FileManager.default.isExecutableFile(atPath: root + "/bin/tocsin-unhook"))
        #expect(permissions(root) == 0o700)
        let settings: JSONValue = try ClaudeSettingsFile(path: home.file(".claude/settings.json")).read()
        #expect(try HookRegistration(hookPath: root + "/bin/tocsin-hook").status(of: settings) == .installed)

        // The registered command works as Claude Code runs it
        let payload: Data = Data(#"{"hook_event_name":"PreToolUse","session_id":"s","tool_use_id":"t1","tool_name":"Bash","tool_input":{"command":"git push"},"cwd":"/tmp"}"#.utf8)
        let answer = try run(root + "/bin/tocsin-hook", ["hook"], environment: environment, input: payload)
        #expect(answer.output.contains("\"permissionDecision\":\"ask\""))
        #expect(FileManager.default.fileExists(atPath: root + "/logs"))

        let uninstall = try run("/bin/sh", [repository.appendingPathComponent("scripts/uninstall.sh").path],
                                environment: ["HOME": home.path, "KEEP_LOGS": "1"])
        #expect(uninstall.status == 0, "\(uninstall.error)")
        #expect(home.text(".claude/settings.json") == String(decoding: try settingsFixture("other-hooks"), as: UTF8.self))
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []) == ["logs"])
        let again = try run("/bin/sh", [repository.appendingPathComponent("scripts/uninstall.sh").path], environment: environment)
        #expect(again.status == 0 && !FileManager.default.fileExists(atPath: root))
    }

    @Test("Uninstall stops before deleting anything when the entries cannot be removed")
    func uninstallStops() throws {
        let home: Folder = try Folder()
        defer { home.remove() }
        let root: String = home.file("Library/Application Support/Tocsin")
        try FileManager.default.createDirectory(atPath: root + "/bin", withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: debugHook, toPath: root + "/bin/tocsin-hook")
        try AtomicFile.createFolder(home.file(".claude"))
        let broken: String = "{\n  \"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"\(root)/bin/tocsin-hook\"}]}]},\n}\n"
        try home.write(Data(broken.utf8), to: ".claude/settings.json")
        let uninstall = try run("/bin/sh", [repository.appendingPathComponent("scripts/uninstall.sh").path], environment: ["HOME": home.path])
        #expect(uninstall.status == 1)
        #expect(uninstall.error.contains("no file was removed"))
        #expect(FileManager.default.isExecutableFile(atPath: root + "/bin/tocsin-hook"))
        #expect(home.text(".claude/settings.json") == broken)
    }
}

import Foundation
import TocsinCore

/// The subcommands run from a terminal: adding and removing Tocsin's entries in Claude Code's settings, checking
/// them, and the self-test `make install` runs before registering the binary.
enum Commands {
    /// Runs a subcommand and returns its exit status, or nil when `name` is not one.
    static func run(_ name: String, options: [String], layout: StorageLayout) -> Int32? {
        var options: [String] = options
        var settingsPath: String = ClaudeSettingsFile.defaultPath()
        if let index = options.firstIndex(of: "--settings"), index + 1 < options.count {
            settingsPath = options[index + 1]
            options.removeSubrange(index...index + 1)
        }
        let file: ClaudeSettingsFile = ClaudeSettingsFile(path: settingsPath)
        let registration: HookRegistration = HookRegistration.forLayout(layout)
        switch name {
        case "install-hooks": return installHooks(file, registration: registration)
        case "uninstall-hooks": return uninstallHooks(file)
        case "check-hooks": return checkHooks(file, registration: registration)
        case "self-test": return selfTest(layout: layout)
        default: return nil
        }
    }

    private static func installHooks(_ file: ClaudeSettingsFile, registration: HookRegistration) -> Int32 {
        // Registering a binary that is not there would block every Bash call
        guard FileManager.default.isExecutableFile(atPath: registration.hookPath) else {
            return fail("\(registration.hookPath) is missing or not executable; install it first (make install).")
        }
        do {
            let change: ClaudeSettingsFile.Change = try file.update { settings throws(HookSettingsError) in
                try registration.merged(into: settings)
            }
            report(change, done: "Tocsin's hooks are installed in", unchanged: "Tocsin's hooks were already installed in")
            return 0
        } catch {
            return fail(error.description)
        }
    }

    private static func uninstallHooks(_ file: ClaudeSettingsFile) -> Int32 {
        do {
            let change: ClaudeSettingsFile.Change = try file.update { settings throws(HookSettingsError) in
                try HookRegistration.removing(from: settings).settings
            }
            report(change, done: "Tocsin's hooks were removed from", unchanged: "No Tocsin hook found in")
            return 0
        } catch {
            return fail(error.description)
        }
    }

    private static func checkHooks(_ file: ClaudeSettingsFile, registration: HookRegistration) -> Int32 {
        let status: HookStatus
        do {
            status = try registration.status(of: file.read())
        } catch let failure as ClaudeSettingsFile.Failure {
            return fail(failure.description)
        } catch {
            return fail("\(error)")
        }
        let binary: Bool = FileManager.default.isExecutableFile(atPath: registration.hookPath)
        switch status {
        case .installed: print("Hooks: installed in \(file.path).")
        case .outdated: print("Hooks: present in \(file.path), but not as Tocsin installs them. Run make install to repair them.")
        case .missing: print("Hooks: not installed in \(file.path).")
        }
        print(binary ? "Binary: \(registration.hookPath)." : "Binary: missing at \(registration.hookPath).")
        if status != .missing && !binary {
            print("Every Bash call is blocked while the hooks point to a missing binary. Run tocsin-unhook, or make install.")
        }
        return status == .installed && binary ? 0 : 1
    }

    /// Runs the hook on sample calls in a throwaway folder, and reads the real files, so a binary that would block
    /// Claude Code is never registered.
    private static func selfTest(layout: StorageLayout) -> Int32 {
        let folder: String = PathTools.normalize(NSTemporaryDirectory()) + "/tocsin-self-test-" + UUID().uuidString.prefix(8)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let scratch: StorageLayout = StorageLayout(root: folder + "/t")
        let hook: Hook = Hook(layout: scratch)
        func payload(_ command: String, id: String) -> Data {
            let object: [String: Any] = [
                "hook_event_name": "PreToolUse", "session_id": "self-test", "tool_use_id": id, "cwd": folder,
                "tool_name": "Bash", "tool_input": ["command": command, "description": "Tocsin self-test"],
            ]
            return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        }
        var failures: [String] = []
        do {
            try AtomicFile.createFolder(folder)
        } catch {
            return fail("self-test: cannot create \(folder): \(error)")
        }
        let start: Date = Date()
        if let answer = hook.handle(.success(payload("echo tocsin-self-test", id: "toolu_self_test_1"))) {
            failures.append("a normal command was answered: \(String(decoding: answer.data, as: UTF8.self))")
        }
        let elapsed: Int = Int(Date().timeIntervalSince(start) * 1000)
        guard case .ask = hook.handle(.success(payload("git push", id: "toolu_self_test_2"))) else {
            return fail("self-test: a red command with no app was not answered with ask")
        }
        let journal: JournalStore = JournalStore(layout: scratch)
        let logged: [JournalEntry] = journal.read(.all, month: journal.month(of: Date())).entries
        if logged.map(\.level) != [.normal, .red, .red] { failures.append("unexpected journal: \(logged.map(\.level))") }
        if hook.handle(.success(Data("{\"hook_event_name\":\"Stop\",\"session_id\":\"self-test\"}".utf8))) != nil {
            failures.append("Stop was answered")
        }
        // The real files: problems are reported, not fatal, since the hook falls back to the defaults
        let files: TocsinFiles = TocsinFiles(layout: layout)
        let issues: [String] = [("rules.json", files.loadRules().issue), ("allowlist.json", files.loadAllowlist().issue),
                                ("settings.json", files.loadSettings().issue)].compactMap { name, issue in issue.map { "\(name): \($0)" } }
        for issue in issues { print("self-test: warning: \(issue)") }
        guard failures.isEmpty else { return fail("self-test: " + failures.joined(separator: "; ")) }
        print("self-test: ok (tocsin-hook \(Tocsin.version), a normal command took \(elapsed) ms)")
        return 0
    }

    private static func report(_ change: ClaudeSettingsFile.Change, done: String, unchanged: String) {
        guard change.changed else { return print("\(unchanged) \(change.writtenPath); nothing changed.") }
        print(change.diff, terminator: "")
        print("\(done) \(change.writtenPath).")
        if let backup = change.backupPath { print("Backup of the previous file: \(backup)") }
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data(("tocsin-hook: " + message + "\n").utf8))
        return 1
    }
}

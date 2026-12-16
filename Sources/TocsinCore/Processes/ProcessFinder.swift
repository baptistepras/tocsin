import Foundation

/// A process as one scan saw it. Arguments are only read for the processes that can matter (Claude Code and what
/// runs below it); for the others they are empty.
public struct ProcessSnapshot: Sendable, Equatable, Identifiable {
    public var pid: Int32
    public var parent: Int32
    public var group: Int32
    /// The executable's short name, as the kernel keeps it (at most 16 bytes).
    public var name: String
    public var arguments: [String]
    public var started: Date?

    public var id: Int32 { pid }

    public init(pid: Int32, parent: Int32, group: Int32, name: String, arguments: [String] = [], started: Date? = nil) {
        self.pid = pid
        self.parent = parent
        self.group = group
        self.name = name
        self.arguments = arguments
        self.started = started
    }
}

/// Finds the process running a call (SPEC 7.5). The hook gets no PID, so the command line is matched among the
/// descendants of Claude Code's processes. Claude Code runs a Bash call as `zsh -c '… eval '<command>' …'`, in a
/// process group of its own, so the shell is the process to stop: its group holds everything the command started.
public enum ProcessFinder {
    /// Whether a process is Claude Code itself: the `claude` executable, or Node running its CLI.
    public static func isClaude(_ process: ProcessSnapshot) -> Bool {
        if PathTools.lastComponent(process.name) == "claude" { return true }
        if let first = process.arguments.first, PathTools.lastComponent(first) == "claude" { return true }
        return process.arguments.prefix(3).contains { $0.contains("@anthropic-ai/claude-code/") }
    }

    /// Whether arguments must be read for this process before `matches` can use it: a possible Claude Code process.
    public static func mayBeClaude(name: String) -> Bool {
        let base: String = PathTools.lastComponent(name)
        return base == "claude" || base == "node"
    }

    /// Every process below a Claude Code process, Claude Code's own excluded.
    public static func descendantsOfClaude(in processes: [ProcessSnapshot]) -> [ProcessSnapshot] {
        let roots: [Int32] = processes.filter(isClaude).map(\.pid)
        return descendants(of: roots, in: processes).filter { !isClaude($0) }
    }

    /// The processes running this command below Claude Code: the outermost ones, so a shell and the same command
    /// inside it count once. Several mean several identical calls are running, and the user picks one.
    public static func matches(for command: String, in processes: [ProcessSnapshot]) -> [ProcessSnapshot] {
        let forms: [String] = quotedForms(of: command)
        let found: [ProcessSnapshot] = descendantsOfClaude(in: processes).filter { runs($0, forms: forms) }
        let pids: Set<Int32> = Set(found.map(\.pid))
        let byPID: [Int32: ProcessSnapshot] = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return found.filter { process in
            var parent: Int32 = process.parent
            var steps: Int = 0
            while parent > 1, steps < 64, let next = byPID[parent] {
                if pids.contains(parent) { return false }
                parent = next.parent
                steps += 1
            }
            return true
        }
    }

    /// What to signal to stop a process: it and everything below it, deepest first, and its process group when it
    /// leads one that no Claude Code process shares (so later children are caught too).
    public static func targets(of root: ProcessSnapshot, in processes: [ProcessSnapshot]) -> (processes: [ProcessSnapshot], group: Int32?) {
        let below: [ProcessSnapshot] = descendants(of: [root.pid], in: processes)
        let tree: [ProcessSnapshot] = ([root] + below).filter { $0.pid > 1 }
        let claudeGroups: Set<Int32> = Set(processes.filter(isClaude).map(\.group))
        let leads: Bool = root.group == root.pid && root.group > 1 && !claudeGroups.contains(root.group)
        return (tree.reversed(), leads ? root.group : nil)
    }

    /// The processes of an earlier scan still alive in this one: same PID, same arguments and start time, so a
    /// reused PID is not taken for the old process.
    public static func stillAlive(_ earlier: [ProcessSnapshot], in processes: [ProcessSnapshot]) -> [ProcessSnapshot] {
        let now: [Int32: ProcessSnapshot] = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return earlier.filter { old in
            guard let current = now[old.pid] else { return false }
            if let started = old.started, let again = current.started, started != again { return false }
            return current.name == old.name && (current.arguments.isEmpty || current.arguments == old.arguments)
        }
    }

    /// The shells running Bash calls below Claude Code, outermost only, each with the command it runs: what the
    /// Running page lists when no call heard by the app owns it.
    public static func claudeShells(in processes: [ProcessSnapshot]) -> [(process: ProcessSnapshot, command: String)] {
        let shells: [(process: ProcessSnapshot, command: String)] = descendantsOfClaude(in: processes).compactMap { process in
            bashCommand(of: process).map { (process: process, command: $0) }
        }
        let pids: Set<Int32> = Set(shells.map(\.process.pid))
        let byPID: [Int32: ProcessSnapshot] = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return shells.filter { shell in
            var parent: Int32 = shell.process.parent
            var steps: Int = 0
            while parent > 1, steps < 64, let next = byPID[parent] {
                if pids.contains(parent) { return false }
                parent = next.parent
                steps += 1
            }
            return true
        }
    }

    /// The command a Claude Code shell runs, read back from its `eval '…'`, or nil for any other process.
    public static func bashCommand(of process: ProcessSnapshot) -> String? {
        guard process.arguments.count >= 3, process.arguments.contains("-c"),
              let script = process.arguments.last, let start = script.range(of: "eval '") else { return nil }
        var command: String = ""
        var rest: Substring = script[start.upperBound...]
        while let quote = rest.firstIndex(of: "'") {
            command += rest[..<quote]
            let after: Substring = rest[quote...]
            if after.hasPrefix("'\"'\"'") {
                command += "'"
                rest = after.dropFirst(5)
            } else if after.hasPrefix("'\\''") {
                command += "'"
                rest = after.dropFirst(4)
            } else {
                return command
            }
        }
        return nil
    }

    /// How Claude Code may have written the command in its shell: inside `eval '…'`, with `'` escaped either way.
    static func quotedForms(of command: String) -> [String] {
        var forms: [String] = []
        for text in [command, command.trimmingCharacters(in: .whitespacesAndNewlines)] where !text.isEmpty {
            for escape in ["'\"'\"'", "'\\''"] {
                let form: String = "eval '" + text.replacingOccurrences(of: "'", with: escape) + "'"
                if !forms.contains(form) { forms.append(form) }
            }
        }
        return forms
    }

    private static func runs(_ process: ProcessSnapshot, forms: [String]) -> Bool {
        guard !process.arguments.isEmpty else { return false }
        let line: String = process.arguments.joined(separator: " ")
        return forms.contains { line.contains($0) }
    }

    private static func descendants(of roots: [Int32], in processes: [ProcessSnapshot]) -> [ProcessSnapshot] {
        var children: [Int32: [ProcessSnapshot]] = [:]
        for process in processes where process.pid != process.parent { children[process.parent, default: []].append(process) }
        var result: [ProcessSnapshot] = []
        var seen: Set<Int32> = Set(roots)
        var queue: [Int32] = roots
        while let next = queue.popLast() {
            for child in children[next] ?? [] where seen.insert(child.pid).inserted {
                result.append(child)
                queue.append(child.pid)
            }
        }
        return result
    }
}

@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// Claude Code's shell for a command, as observed on macOS: `zsh -c` with the command inside `eval '…'`.
private func shell(_ pid: Int32, parent: Int32, command: String) -> ProcessSnapshot {
    let quoted: String = command.replacingOccurrences(of: "'", with: "'\"'\"'")
    let script: String = "source /Users/user/.claude/shell-snapshots/snapshot-zsh-1.sh 2>/dev/null || true && eval '\(quoted)' < /dev/null && pwd -P >| /tmp/claude-1-cwd"
    return ProcessSnapshot(pid: pid, parent: parent, group: pid, name: "zsh", arguments: ["/bin/zsh", "-c", script])
}

/// A terminal, two Claude Code sessions, the shells they run, and an unrelated shell with the same command.
private let table: [ProcessSnapshot] = [
    ProcessSnapshot(pid: 1, parent: 0, group: 1, name: "launchd"),
    ProcessSnapshot(pid: 100, parent: 1, group: 100, name: "zsh"),
    ProcessSnapshot(pid: 200, parent: 100, group: 200, name: "claude", arguments: ["claude", "--resume"]),
    ProcessSnapshot(pid: 300, parent: 100, group: 300, name: "node", arguments: ["node", "/usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js"]),
    shell(210, parent: 200, command: "sleep 600"),
    ProcessSnapshot(pid: 211, parent: 210, group: 210, name: "sleep", arguments: ["sleep", "600"]),
    shell(220, parent: 200, command: "sleep 6000"),
    shell(310, parent: 300, command: "sleep 600"),
    shell(320, parent: 300, command: "echo 'it''s' && sleep 9"),
    ProcessSnapshot(pid: 400, parent: 100, group: 400, name: "zsh", arguments: ["/bin/zsh", "-c", "eval 'sleep 600'"]),
]

@Suite("Stop process: finding the process")
struct ProcessFinderTests {
    @Test("Claude Code is the claude executable or Node running its CLI, not other apps named Claude")
    func claude() {
        #expect(ProcessFinder.isClaude(table[2]) && ProcessFinder.isClaude(table[3]))
        #expect(!ProcessFinder.isClaude(ProcessSnapshot(pid: 5, parent: 1, group: 5, name: "Claude Helper", arguments: ["/Applications/Claude.app/Contents/MacOS/Claude Helper"])))
        #expect(ProcessFinder.mayBeClaude(name: "claude") && ProcessFinder.mayBeClaude(name: "node") && !ProcessFinder.mayBeClaude(name: "zsh"))
    }

    @Test("Only the shells below Claude Code match, never a same command elsewhere, nor a longer one")
    func matches() {
        #expect(ProcessFinder.matches(for: "sleep 600", in: table).map(\.pid).sorted() == [210, 310])
        #expect(ProcessFinder.matches(for: "sleep 6000", in: table).map(\.pid) == [220])
        #expect(ProcessFinder.matches(for: "  sleep 6000\n", in: table).map(\.pid) == [220])
        #expect(ProcessFinder.matches(for: "echo 'it''s' && sleep 9", in: table).map(\.pid) == [320])
        #expect(ProcessFinder.matches(for: "sleep 60", in: table).isEmpty)
    }

    @Test("A command run again inside its own shell counts once: the outermost")
    func outermost() {
        var nested: [ProcessSnapshot] = table
        nested.append(shell(212, parent: 211, command: "sleep 600"))
        #expect(ProcessFinder.matches(for: "sleep 600", in: nested).map(\.pid).sorted() == [210, 310])
    }

    @Test("Stopping signals the shell, what it started, deepest first, and its own group")
    func targets() {
        let (processes, group) = ProcessFinder.targets(of: table[4], in: table)
        #expect(processes.map(\.pid) == [211, 210])
        #expect(group == 210)
        let shared: ProcessSnapshot = ProcessSnapshot(pid: 230, parent: 200, group: 200, name: "zsh", arguments: ["/bin/zsh", "-c", "eval 'x'"])
        #expect(ProcessFinder.targets(of: shared, in: table + [shared]).group == nil, "never Claude Code's group")
    }

    @Test("A process counts as alive only if the same one is still there, not a reused PID")
    func alive() {
        let start: Date = Date(timeIntervalSince1970: 1000)
        let old: ProcessSnapshot = ProcessSnapshot(pid: 211, parent: 210, group: 210, name: "sleep", arguments: ["sleep", "600"], started: start)
        #expect(ProcessFinder.stillAlive([old], in: [old]).count == 1)
        #expect(ProcessFinder.stillAlive([old], in: []).isEmpty)
        var reused: ProcessSnapshot = old
        reused.started = Date(timeIntervalSince1970: 2000)
        #expect(ProcessFinder.stillAlive([old], in: [reused]).isEmpty)
        reused = ProcessSnapshot(pid: 211, parent: 1, group: 211, name: "python3", started: start)
        #expect(ProcessFinder.stillAlive([old], in: [reused]).isEmpty)
    }
}

@Suite("Running page: Claude Code's shells")
struct ClaudeShellsTests {
    @Test("Each shell below Claude Code gives back its command, quotes included; other processes give nothing")
    func shells() {
        let found: [(process: ProcessSnapshot, command: String)] = ProcessFinder.claudeShells(in: table)
        #expect(found.map(\.process.pid).sorted() == [210, 220, 310, 320], "not the sleep inside 210, not the shell outside Claude")
        #expect(found.first { $0.process.pid == 320 }?.command == "echo 'it''s' && sleep 9")
        let other: ProcessSnapshot = ProcessSnapshot(pid: 5, parent: 200, group: 5, name: "zsh",
                                                     arguments: ["/bin/zsh", "-c", "eval 'it'\\''s'"])
        #expect(ProcessFinder.bashCommand(of: other) == "it's", "the other escape")
        #expect(ProcessFinder.bashCommand(of: table[5]) == nil)
        let unterminated: ProcessSnapshot = ProcessSnapshot(pid: 6, parent: 200, group: 6, name: "zsh", arguments: ["zsh", "-c", "eval 'x"])
        #expect(ProcessFinder.bashCommand(of: unterminated) == nil)
    }
}

@Suite("Processes: finding Tocsin for kill")
struct LocalProcessesTests {
    @Test("This test process, the kernel and missing ids are not Tocsin; kill parses its signal option")
    func local() {
        let processes: LocalProcesses = LocalProcesses()
        #expect(!processes.isTocsin(pid: getpid()) && !processes.isTocsin(pid: 0) && !processes.isTocsin(pid: -5))
        #expect(!processes.isTocsinGroup(getpgrp()))
        #expect(ShellAnalyzer.killTargets(["-9", "12"]) == ["12"])
        #expect(ShellAnalyzer.killTargets(["-s", "TERM", "--", "-12"]) == ["-12"])
        #expect(ShellAnalyzer.killTargets(["-l"]).isEmpty && ShellAnalyzer.killTargets([]).isEmpty)
    }
}


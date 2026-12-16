@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let start: Date = Date(timeIntervalSince1970: 1_797_350_400)

private func call(_ command: String, level: Level = .yellow, project: String = "/Users/user/proj", session: String = "s1",
                  at seconds: TimeInterval = 0, description: String? = nil, rule: (String, String)? = nil) -> CallRecord {
    let context: EventContext = EventContext(sessionID: session, toolUseID: UUID().uuidString, cwd: project)
    var entry: JournalEntry = JournalEntry(event: .pre, call: .bash(command: command, runInBackground: false), level: level,
                                           project: Project(root: project), context: context, at: start.addingTimeInterval(seconds))
    entry.description = description
    if let rule {
        entry.rules = [LoggedRule(RuleMatch(ruleID: rule.0, level: level == .orange ? .red : level, culprit: rule.1))]
    }
    return CallRecord(entry)
}

@Suite("History")
struct HistoryTests {
    @Test("Filters combine levels, project, session, dates and every word of the search")
    func filters() {
        let push: CallRecord = call("git push origin main", level: .red, rule: ("git.push", "git push"))
        let test: CallRecord = call("swift test", project: "/Users/user/other", session: "s2", at: 3600, description: "Run the tests")
        let list: CallRecord = call("ls -la", level: .normal, at: 7200)
        let all: [CallRecord] = [push, test, list]
        var filter: HistoryFilter = HistoryFilter()
        #expect(filter.isEmpty && all.filter(filter.matches) == all)
        filter.levels = [.red, .yellow]
        #expect(all.filter(filter.matches) == [push, test])
        filter.projectRoot = "/Users/user/proj"
        #expect(all.filter(filter.matches) == [push])
        filter = HistoryFilter()
        filter.sessionID = "s2"
        #expect(all.filter(filter.matches) == [test])
        filter = HistoryFilter()
        filter.from = start.addingTimeInterval(3600)
        filter.until = start.addingTimeInterval(7200)
        #expect(all.filter(filter.matches) == [test], "from is included, until is not")
        filter = HistoryFilter()
        filter.text = "TESTS run"
        #expect(all.filter(filter.matches) == [test], "words in any order and case, here in the description")
        filter.text = "git.push"
        #expect(all.filter(filter.matches) == [push], "rule ids count")
        filter.text = "proj  ls"
        #expect(all.filter(filter.matches) == [list])
        filter.text = "café"
        #expect(all.filter(filter.matches).isEmpty)
        #expect(HistoryFilter.searchText(call("echo cafe")).range(of: "café", options: [.caseInsensitive, .diacriticInsensitive]) != nil)
    }

    @Test("CSV quotes what needs it and defuses formulas")
    func csv() {
        var records: [CallRecord] = [call("echo \"a, b\"\nls", level: .red, rule: ("x.rule", "echo")),
                                     call("=HYPERLINK(\"x\")", at: 60, description: "-1 then +1")]
        var decision: JournalEntry = records[0].entry.followUp(.decision, at: start.addingTimeInterval(1))
        decision.decision = .allow
        decision.decisionSource = .protectionsOff
        var post: JournalEntry = records[0].entry.followUp(.post, at: start.addingTimeInterval(2))
        post.exitCode = 1
        records[0] = CallLog.calls(from: [records[0].entry, decision, post])[0]
        let text: String = HistoryExport.csv(records, timeZone: TimeZone(identifier: "UTC")!)
        let lines: [String] = text.components(separatedBy: "\n")
        #expect(lines[0] == "time,level,project,session,tool,target,rules,decision,exit_code,description")
        #expect(lines[1] == "2026-12-15T16:00:00Z,red,proj,s1,Bash,\"echo \"\"a, b\"\"")
        #expect(lines[2] == "ls\",x.rule: echo,allow (protections-off),1,")
        #expect(lines[3] == "2026-12-15T16:01:00Z,yellow,proj,s1,Bash,\"'=HYPERLINK(\"\"x\"\")\",,,,'-1 then +1")
        #expect(text.hasSuffix("\n"))
    }

    @Test("Markdown escapes pipes and keeps commands as code")
    func markdown() {
        let records: [CallRecord] = [call("cat a | grep `b`", level: .red), call("printf 'a\nb'", at: 60)]
        let text: String = HistoryExport.markdown(records, title: "Tocsin history", headers: ["T", "L", "P", "S", "Tool", "Target",
                                                                                             "R", "D", "E", "Desc"],
                                                  timeZone: TimeZone(identifier: "UTC")!)
        let lines: [String] = text.components(separatedBy: "\n")
        #expect(lines[0] == "# Tocsin history" && lines[2] == "| T | L | P | S | Tool | Target | R | D | E | Desc |")
        #expect(lines[3] == "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
        #expect(lines[4] == "| 2026-12-15T16:00:00Z | red | proj | s1 | Bash | `` cat a \\| grep `b` `` |  |  |  |  |")
        #expect(lines[5] == "| 2026-12-15T16:01:00Z | yellow | proj | s1 | Bash | printf 'a<br>b' |  |  |  |  |")
    }

    @Test("A call split across two months' journals is joined back")
    func split() {
        let push: CallRecord = call("git push", level: .red)
        var decision: JournalEntry = push.entry.followUp(.decision, at: start.addingTimeInterval(1))
        decision.decision = .allow
        var post: JournalEntry = push.entry.followUp(.post, at: start.addingTimeInterval(2))
        post.exitCode = 0
        let newer: CallRecord = CallLog.calls(from: [decision, post])[0]
        let joined: CallRecord = newer.merging(push)
        #expect(joined.id == push.id && joined.pre == push.entry && joined.decision?.decision == .allow && joined.post?.exitCode == 0)
        #expect(push.merging(newer) == joined)
    }
}

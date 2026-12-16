@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let project: String = "/Users/user/proj"
private let disk: VirtualFileSystem = VirtualFileSystem(files: [project + "/.git/"])

/// Classifies a command in the project with the draft's rules, as "Test a command" does.
private func test(_ command: String, _ draft: RuleDraft, script: (path: String, content: String)? = nil) throws -> Classification {
    let book: RuleBook = try #require(draft.book)
    return CommandTest.run(command, cwd: project, rules: book, allowlist: Allowlist(), script: script, home: "/Users/user",
                           fileSystem: disk, processes: FixedProcesses())
}

@Suite("Rules editor: simple rules")
struct RuleDraftSimpleTests {
    @Test("The defaults are valid and recognized as the defaults")
    func defaults() {
        let draft: RuleDraft = RuleDraft.defaults
        #expect(draft.issues.isEmpty)
        #expect(draft.isDefault)
        #expect(draft.simpleRules(at: .red).contains { $0.id == "git.push" })
        #expect(draft.simpleRules(at: .orange).isEmpty)
    }

    @Test("Moving git push to yellow makes it yellow, and moving it back restores the defaults")
    func move() throws {
        var draft: RuleDraft = RuleDraft.defaults
        #expect(try test("git push", draft).level == .red)
        let changed1: Bool = draft.move("git.push", to: .yellow)
        #expect(changed1)
        #expect(!draft.isDefault)
        #expect(draft.simpleRules(at: .yellow).contains { $0.id == "git.push" })
        #expect(try test("git push origin main", draft).level == .yellow)
        let changed2: Bool = draft.move("git.push", to: .red)
        #expect(changed2)
        #expect(draft.isDefault)
    }

    @Test("Orange and unknown rules cannot be moved to")
    func moveRefused() {
        var draft: RuleDraft = RuleDraft.defaults
        let changed3: Bool = draft.move("git.push", to: .orange)
        #expect(!changed3)
        let changed4: Bool = draft.move("no.such-rule", to: .yellow)
        #expect(!changed4)
        #expect(draft.isDefault)
    }

    @Test("A deleted rule no longer matches")
    func remove() throws {
        var draft: RuleDraft = RuleDraft.defaults
        draft.remove("git.push")
        #expect(!draft.simpleRules(at: .red).contains { $0.id == "git.push" })
        #expect(try test("git push", draft).level == .normal)
    }

    @Test("An added rule gets a custom id from its pattern, numbered when taken, and matches")
    func add() throws {
        var draft: RuleDraft = RuleDraft.defaults
        let first: String = try draft.addSimpleRule(pattern: " terraform apply ", level: .red, description: "Changes infrastructure")
        let second: String = try draft.addSimpleRule(pattern: "terraform apply", level: .yellow, description: "")
        #expect(first == "custom.terraform-apply")
        #expect(second == "custom.terraform-apply-2")
        #expect(draft.simpleRules(at: .yellow).last?.description == "terraform apply")
        #expect(draft.issues.isEmpty)
        let result: Classification = try test("terraform apply -auto-approve", draft)
        #expect(result.level == .red)
        #expect(result.matched("custom.terraform-apply"))
    }

    @Test("A pattern of symbols only still gets a valid id")
    func addSymbols() throws {
        var draft: RuleDraft = RuleDraft.defaults
        #expect(try draft.addSimpleRule(pattern: "./*", level: .yellow, description: "Local programs") == "custom.rule")
        #expect(draft.issues.isEmpty)
    }

    @Test("An invalid pattern or the orange level is refused, and nothing is added")
    func addRefused() {
        var draft: RuleDraft = RuleDraft.defaults
        #expect(throws: RuleFormatError.self) { try draft.addSimpleRule(pattern: "  ", level: .red, description: "x") }
        #expect(throws: RuleFormatError.self) { try draft.addSimpleRule(pattern: "deploy", level: .orange, description: "x") }
        #expect(draft.isDefault)
    }
}

@Suite("Rules editor: smart rules and paths")
struct RuleDraftSmartTests {
    @Test("The manual checklist's cases: a dry-run push, a pattern without a command, a new secret, background switched off")
    func checklist() throws {
        var draft: RuleDraft = RuleDraft.defaults
        #expect(try test("git push --dry-run", draft).level == .red)
        #expect(throws: RuleFormatError.self) { try draft.addSimpleRule(pattern: "-x", level: .yellow, description: "") }
        try draft.addPath("*.secret", to: .secret)
        let withSecret: VirtualFileSystem = VirtualFileSystem(files: [project + "/.git/", project + "/notes.secret"])
        let read: Classification = CommandTest.run("cat notes.secret", cwd: project, rules: try #require(draft.book), allowlist: Allowlist(),
                                                   home: "/Users/user", fileSystem: withSecret, processes: FixedProcesses())
        #expect(read.level == .red && read.matched(SmartRuleCatalog.secretRead))
        #expect(try test("nohup sleep 1 &", draft).matched(SmartRuleCatalog.background))
        draft.setEnabled(smartRule: SmartRuleCatalog.background, false)
        #expect(!(try test("nohup sleep 1 &", draft).matched(SmartRuleCatalog.background)))
    }

    @Test("Tool protection keeps its level and stays on")
    func toolProtection() {
        var draft: RuleDraft = RuleDraft.defaults
        #expect(draft.isLocked(smartRule: SmartRuleCatalog.toolProtection))
        let changed5: Bool = draft.setLevel(ofSmartRule: SmartRuleCatalog.toolProtection, to: .yellow)
        #expect(!changed5)
        let changed6: Bool = draft.setEnabled(smartRule: SmartRuleCatalog.toolProtection, false)
        #expect(!changed6)
        #expect(draft.isDefault)
    }

    @Test("A smart rule's level and switch change, and on is written as no enabled key")
    func smart() throws {
        var draft: RuleDraft = RuleDraft.defaults
        #expect(!draft.isLocked(smartRule: SmartRuleCatalog.background))
        let changed7: Bool = draft.setLevel(ofSmartRule: SmartRuleCatalog.background, to: .red)
        #expect(changed7)
        #expect(try test("nohup ls &", draft).level == .red)
        let changed8: Bool = draft.setEnabled(smartRule: SmartRuleCatalog.background, false)
        #expect(changed8)
        #expect(try test("nohup ls &", draft).level == .normal)
        let changed9: Bool = draft.setEnabled(smartRule: SmartRuleCatalog.nativeFileOperations, true)
        #expect(changed9)
        #expect(draft.ruleSet.smartRules.first { $0.id == SmartRuleCatalog.nativeFileOperations }?.enabled == nil)
        #expect(draft.issues.isEmpty)
    }

    @Test("Paths are added once, checked, and removed")
    func paths() throws {
        var draft: RuleDraft = RuleDraft.defaults
        try draft.addPath(" ~/scratch ", to: .safe)
        #expect(draft.paths(.safe).last == "~/scratch")
        #expect(throws: RuleFormatError.self) { try draft.addPath("~/scratch", to: .safe) }
        #expect(throws: RuleFormatError.self) { try draft.addPath("$WORK/x", to: .secret) }
        #expect(throws: RuleFormatError.self) { try draft.addPath("", to: .secretExceptions) }
        #expect(try test("rm ~/scratch/old.log", draft).matches.allSatisfy { $0.ruleID != SmartRuleCatalog.outsideProject })
        draft.removePath("~/scratch", from: .safe)
        #expect(draft.isDefault)
    }

    @Test("A draft with a problem reports it and compiles to nothing")
    func issues() {
        var ruleSet: RuleSet = RuleDraft.defaults.ruleSet
        ruleSet.simpleRules[0].pattern = ""
        let draft: RuleDraft = RuleDraft(ruleSet)
        #expect(!draft.issues.isEmpty)
        #expect(draft.book == nil)
    }
}

@Suite("Rules editor: test a command")
struct CommandTestTests {
    @Test("Pasted script content stands for the file the command runs")
    func script() throws {
        let draft: RuleDraft = RuleDraft.defaults
        let content: String = "import os\nos.system(\"git push --force\")\n"
        let result: Classification = try test("python3 train.py", draft, script: (path: "train.py", content: content))
        #expect(result.level == .red)
        #expect(result.matches.contains { $0.ruleID == "git.push" && $0.culprit.hasPrefix("train.py:2") })
        #expect(try test("python3 train.py", draft).matched(SmartRuleCatalog.scriptNotAnalyzed))
    }

    @Test("The script a command runs is found for interpreters, paths and task runners, preferring the file on disk")
    func scriptPath() {
        let withMakefile: VirtualFileSystem = VirtualFileSystem(files: [project + "/Makefile", project + "/web/justfile"])
        func path(_ command: String, _ fileSystem: VirtualFileSystem = disk) -> String? {
            CommandTest.scriptPath(of: command, cwd: project, fileSystem: fileSystem)
        }
        #expect(path("python3 train.py --epochs 4") == "train.py")
        #expect(path("cd tools && bash deploy.sh prod") == "deploy.sh")
        #expect(path("./run.sh") == "./run.sh")
        #expect(path("make build", withMakefile) == "Makefile")
        #expect(path("make build") == "GNUmakefile")
        #expect(path("make -f build.mk all") == "build.mk")
        #expect(path("just -d web deploy", withMakefile) == "web/justfile")
        #expect(path("ls -la") == nil)
    }

    @Test("A red command covered by always allow comes out orange")
    func orange() throws {
        let draft: RuleDraft = RuleDraft.defaults
        let red: Classification = try test("git push", draft)
        var allowlist: Allowlist = Allowlist()
        try allowlist.allow(red, subject: "git push", scope: .exactCommand)
        let result: Classification = CommandTest.run("git push", cwd: project, rules: try #require(draft.book), allowlist: allowlist,
                                                     home: "/Users/user", fileSystem: disk, processes: FixedProcesses())
        #expect(result.level == .orange)
    }
}

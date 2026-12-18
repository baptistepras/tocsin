@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

private let project: String = "/Users/user/proj"

/// A clock that moves `step` nanoseconds forward each time it is read, so a test controls when time runs out.
private final class SteppingClock: InspectionClock, @unchecked Sendable {
    private var now: UInt64 = 0
    private let step: UInt64

    init(stepMilliseconds: UInt64) {
        step = stepMilliseconds * 1_000_000
    }

    func nanoseconds() -> UInt64 {
        defer { now += step }
        return now
    }
}

/// A virtual disk that counts the reads of each file.
private final class CountingFileSystem: FileSystemProbe, @unchecked Sendable {
    private let base: VirtualFileSystem
    private(set) var reads: [String: Int] = [:]

    init(_ base: VirtualFileSystem) {
        self.base = base
    }

    func kind(of path: String) -> FileKind? { base.kind(of: path) }
    func symlinkTarget(of path: String) -> String? { base.symlinkTarget(of: path) }
    func entries(of directory: String) -> [String] { base.entries(of: directory) }

    func read(_ path: String, limit: Int) -> FileRead {
        reads[PathTools.lastComponent(path), default: 0] += 1
        return base.read(path, limit: limit)
    }
}

private func limits(depth: Int? = 1, milliseconds: Int = 0, bytes: Int = 0, files: Int = 0, fileBytes: Int = 0) -> ScriptInspectionLimits {
    ScriptInspectionLimits(importDepth: depth, timeBudgetMilliseconds: milliseconds, totalBytes: bytes, maxFiles: files, maxFileBytes: fileBytes)
}

/// Classifies a command in the project with these limits; script files are named relative to the project.
private func classify(_ command: String, scripts: [String: String], limits: ScriptInspectionLimits,
                      clock: any InspectionClock = UptimeClock()) throws -> (Classification, CountingFileSystem) {
    var contents: [String: String] = [:]
    for (name, text) in scripts { contents[project + "/" + name] = text }
    let disk: CountingFileSystem = CountingFileSystem(VirtualFileSystem(files: [project + "/.git/"], contents: contents))
    var ruleSet: RuleSet = try RuleBook.loadDefaults().ruleSet
    ruleSet.scriptInspection = limits
    let classifier: Classifier = Classifier(rules: try RuleBook(ruleSet), fileSystem: disk, clock: clock)
    let context: ClassificationContext = ClassificationContext(cwd: project, home: "/Users/user", temporaryDirectory: "/var/folders/ab/T/")
    return (classifier.classify(command: command, context: context), disk)
}

/// The culprits of the matches that give a level (the normal script and runner rules left out).
private func culprits(_ result: Classification) -> [String] {
    result.matches.filter { $0.level != .normal }.map(\.culprit)
}

/// The "not fully analyzed" match, if any.
private func stopped(_ result: Classification) -> RuleMatch? {
    result.matches.first { $0.ruleID == SmartRuleCatalog.scriptNotAnalyzed && $0.note == "not fully analyzed" }
}

/// `main.py` imports `count` files, each running `ls`.
private func imports(_ count: Int) -> [String: String] {
    var scripts: [String: String] = ["main.py": (1...count).map { "import m\($0)\n" }.joined()]
    for index in 1...count { scripts["m\(index).py"] = "import os\nos.system('ls')\n" }
    return scripts
}

@Suite("Scripts: import loops and depth")
struct ScriptImportLoopTests {
    @Test("A two-file loop ends, each file read once, with no limit at all")
    func twoFileLoop() throws {
        let (result, disk) = try classify("python3 a.py", scripts: [
            "a.py": "import b\nimport os\nos.system('git push')\n",
            "b.py": "import a\nimport os\nos.system('rm -rf out')\n",
        ], limits: limits(depth: nil))
        #expect(culprits(result).contains("a.py:3 git push"), "\(culprits(result))")
        #expect(culprits(result).contains("b.py:3 rm"), "\(culprits(result))")
        #expect(disk.reads == ["a.py": 1, "b.py": 1])
        #expect(stopped(result) == nil)
    }

    @Test("A three-file loop ends, each file read once")
    func threeFileLoop() throws {
        let (result, disk) = try classify("python3 a.py", scripts: [
            "a.py": "import b\n",
            "b.py": "import c\n",
            "c.py": "import a\nimport os\nos.system('git push')\n",
        ], limits: limits(depth: nil))
        #expect(culprits(result) == ["c.py:3 git push"])
        #expect(disk.reads == ["a.py": 1, "b.py": 1, "c.py": 1])
    }

    @Test("A file imported from several places is read once")
    func sharedImport() throws {
        let (result, disk) = try classify("python3 main.py", scripts: [
            "main.py": "import x\nimport y\nimport z\n",
            "x.py": "import z\n",
            "y.py": "import z\n",
            "z.py": "import os\nos.system('git push')\n",
        ], limits: limits(depth: nil))
        #expect(culprits(result) == ["z.py:2 git push"])
        #expect(disk.reads == ["main.py": 1, "x.py": 1, "y.py": 1, "z.py": 1])
    }

    @Test("The import depth: 0 reads only the script, 1 its imports, 2 theirs, unlimited the whole chain")
    func depth() throws {
        let scripts: [String: String] = [
            "main.py": "import l1\nimport os\nos.system('git push')\n",
            "l1.py": "import l2\nimport os\nos.system('rm -rf one')\n",
            "l2.py": "import l3\nimport os\nos.system('rm -rf two')\n",
            "l3.py": "import os\nos.system('rm -rf three')\n",
        ]
        let expected: [(Int?, [String])] = [
            (0, ["main.py:3 git push"]),
            (1, ["main.py:3 git push", "l1.py:3 rm"]),
            (2, ["main.py:3 git push", "l1.py:3 rm", "l2.py:3 rm"]),
            (nil, ["main.py:3 git push", "l1.py:3 rm", "l2.py:3 rm", "l3.py:2 rm"]),
        ]
        for (depth, found) in expected {
            let (result, _) = try classify("python3 main.py", scripts: scripts, limits: limits(depth: depth))
            #expect(culprits(result) == found, "depth \(String(describing: depth))")
            #expect(stopped(result) == nil)
        }
    }

    @Test("The depth counts sourced files and scripts run by scripts too")
    func shellDepth() throws {
        let scripts: [String: String] = ["run.sh": "source ./lib.sh\n", "lib.sh": "bash ./deep.sh\n", "deep.sh": "git push\n"]
        let (one, _) = try classify("bash run.sh", scripts: scripts, limits: limits(depth: 1))
        #expect(one.level == .normal, "\(culprits(one))")
        let (two, _) = try classify("bash run.sh", scripts: scripts, limits: limits(depth: 2))
        #expect(culprits(two) == ["run.sh:1 ./lib.sh:1 ./deep.sh:1 git push"])
    }

    @Test("Scripts run by scripts deeper than the shell can follow are yellow, nested too deeply")
    func nestedTooDeeply() throws {
        var scripts: [String: String] = ["s6.sh": "git push\n"]
        for index in 1...5 { scripts["s\(index).sh"] = "bash s\(index + 1).sh\n" }
        let (result, _) = try classify("bash s1.sh", scripts: scripts, limits: limits(depth: nil))
        #expect(result.level == .yellow, "\(culprits(result))")
        #expect(result.matches.contains { $0.note == "nested too deeply, not analyzed" })
    }

    @Test("A task file runs again for each command that runs it")
    func taskFileTwice() throws {
        let (result, _) = try classify("make a && make b", scripts: ["Makefile": "a:\n\tgit push\nb:\n\trm -rf out\n"],
                                       limits: limits())
        #expect(culprits(result) == ["Makefile:2 git push", "Makefile:4 rm"])
    }
}

@Suite("Scripts: inspection budgets")
struct ScriptBudgetTests {
    @Test("The file count budget stops reading: yellow, not fully analyzed, naming the file not read")
    func fileCount() throws {
        let (result, disk) = try classify("python3 main.py", scripts: imports(4), limits: limits(files: 3))
        #expect(result.level == .yellow)
        #expect(stopped(result)?.culprit == "m3.py")
        #expect(disk.reads["m4.py"] == nil, "nothing is read past the budget")
        let (unlimited, _) = try classify("python3 main.py", scripts: imports(4), limits: limits(files: 0))
        #expect(unlimited.level == .normal, "0 means unlimited")
    }

    @Test("The total size budget stops reading")
    func totalSize() throws {
        let (result, _) = try classify("python3 main.py", scripts: imports(4), limits: limits(bytes: 70))
        #expect(stopped(result)?.culprit == "m2.py", "\(culprits(result))")
        let (unlimited, _) = try classify("python3 main.py", scripts: imports(4), limits: limits(bytes: 0))
        #expect(stopped(unlimited) == nil)
    }

    @Test("The time budget stops reading between files")
    func timeBetweenFiles() throws {
        // The clock moves 30 ms at each reading: the start, then before each file
        let (result, disk) = try classify("python3 main.py", scripts: imports(4), limits: limits(milliseconds: 100),
                                          clock: SteppingClock(stepMilliseconds: 30))
        #expect(stopped(result)?.culprit == "m3.py", "\(culprits(result))")
        #expect(disk.reads["m3.py"] == nil)
        let (unlimited, _) = try classify("python3 main.py", scripts: imports(4), limits: limits(milliseconds: 0),
                                          clock: SteppingClock(stepMilliseconds: 3_600_000))
        #expect(stopped(unlimited) == nil, "0 means unlimited")
    }

    @Test("The time budget stops reading inside a long file, which is never silently normal")
    func timeInsideFile() throws {
        let long: String = "import os\n" + String(repeating: "x = 1\n", count: 5000) + "os.system('git push')\n"
        let (result, _) = try classify("python3 long.py", scripts: ["long.py": long], limits: limits(milliseconds: 100),
                                       clock: SteppingClock(stepMilliseconds: 30))
        #expect(result.level == .yellow, "\(culprits(result))")
        #expect(stopped(result)?.culprit == "long.py")
        let (whole, _) = try classify("python3 long.py", scripts: ["long.py": long], limits: limits(milliseconds: 0),
                                      clock: SteppingClock(stepMilliseconds: 30))
        #expect(whole.level == .red)
    }

    @Test("The time budget stops the analysis of the calls a script holds, every 64 calls")
    func timeAmongCalls() throws {
        // Too few tokens for a check while reading: the clock is read between calls
        let calls: String = "import os\n" + String(repeating: "os.system('echo x')\n", count: 300) + "os.system('git push')\n"
        let (result, _) = try classify("python3 calls.py", scripts: ["calls.py": calls], limits: limits(milliseconds: 100),
                                       clock: SteppingClock(stepMilliseconds: 30))
        #expect(result.level == .yellow, "\(culprits(result))")
        #expect(stopped(result)?.culprit == "calls.py")
        let (whole, _) = try classify("python3 calls.py", scripts: ["calls.py": calls], limits: limits(milliseconds: 0),
                                      clock: SteppingClock(stepMilliseconds: 30))
        #expect(whole.level == .red)
    }

    @Test("The time budget stops a long shell script between its commands")
    func timeInsideShellScript() throws {
        let long: String = String(repeating: "echo x\n", count: 300) + "git push\n"
        let (result, _) = try classify("bash long.sh", scripts: ["long.sh": long], limits: limits(milliseconds: 100),
                                       clock: SteppingClock(stepMilliseconds: 30))
        #expect(result.level == .yellow, "\(culprits(result))")
        #expect(stopped(result)?.culprit == "long.sh")
        let (whole, _) = try classify("bash long.sh", scripts: ["long.sh": long], limits: limits(milliseconds: 0),
                                      clock: SteppingClock(stepMilliseconds: 30))
        #expect(whole.level == .red)
    }

    @Test("The one-file cap skips a larger file as too large; 0 reads it whole")
    func oneFileCap() throws {
        let script: [String: String] = ["big.py": "import os\n" + String(repeating: "# padding\n", count: 30) + "os.system('git push')\n"]
        let (capped, _) = try classify("python3 big.py", scripts: script, limits: limits(fileBytes: 100))
        #expect(capped.level == .yellow)
        #expect(capped.matches.contains { $0.culprit == "big.py" && $0.note == "too large, not analyzed" })
        let (whole, _) = try classify("python3 big.py", scripts: script, limits: limits(fileBytes: 0))
        #expect(whole.level == .red)
    }

    @Test("A budget reached is reported once, and later commands are still classified")
    func reportedOnce() throws {
        let (result, _) = try classify("python3 main.py; python3 m4.py; git push", scripts: imports(4), limits: limits(files: 2))
        #expect(result.matches.filter { $0.note == "not fully analyzed" }.count == 1, "\(culprits(result))")
        #expect(result.level == .red)
    }

    @Test("The defaults read as before: one import level, 100 ms, 16 MB, 200 files, 1 MB per file")
    func defaults() throws {
        let book: RuleBook = try RuleBook.loadDefaults(check: .full)
        #expect(book.ruleSet.scriptInspection == ScriptInspectionLimits.defaults)
        #expect(ScriptInspectionLimits.defaults == limits(depth: 1, milliseconds: 100, bytes: 16 << 20, files: 200, fileBytes: 1 << 20))
        var ruleSet: RuleSet = book.ruleSet
        ruleSet.scriptInspection = nil
        #expect(try RuleBook(ruleSet).inspectionLimits == .defaults, "a rules.json without the section keeps the defaults")
    }
}

@Suite("Scripts: inspection limits in rules.json")
struct ScriptLimitsFileTests {
    @Test("import_depth is a number or \"unlimited\"; missing keys keep their defaults; values are checked")
    func format() throws {
        let original: RuleSet = try RuleBook.loadDefaults().ruleSet
        var ruleSet: RuleSet = original
        ruleSet.scriptInspection = limits(depth: nil, milliseconds: 0)
        let draft: RuleDraft = RuleDraft(ruleSet)
        #expect(draft.issues.isEmpty)
        ruleSet.scriptInspection = limits(depth: -1, milliseconds: -5)
        let issues: [String] = RuleDraft(ruleSet).issues.map { "\($0.location): \($0.message)" }
        #expect(issues.contains { $0.hasPrefix("script_inspection.import_depth") }, "\(issues)")
        #expect(issues.contains { $0.hasPrefix("script_inspection.time_budget_ms") }, "\(issues)")

        let unlimited: RuleBook = try RuleBook(json: rulesJSON(#"{ "import_depth": "unlimited", "max_files": 7 }"#))
        #expect(unlimited.inspectionLimits == limits(depth: nil, milliseconds: 100, bytes: 16 << 20, files: 7, fileBytes: 1 << 20))
        for wrong in [#"{ "import_depth": "deep" }"#, #"{ "max_fils": 7 }"#] {
            #expect(throws: RuleSetError.self) { _ = try RuleBook(json: rulesJSON(wrong)) }
        }
    }

    /// The default rules with this `script_inspection` object.
    private func rulesJSON(_ limits: String) -> Data {
        let text: String = EmbeddedData.rulesJSON
        let start: String.Index = text.range(of: "\"script_inspection\": ")!.upperBound
        let end: String.Index = text[start...].firstIndex(of: "}")!
        return Data((String(text[..<start]) + limits + String(text[text.index(after: end)...])).utf8)
    }
}

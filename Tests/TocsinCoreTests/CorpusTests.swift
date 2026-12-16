@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// One case of the language-agnostic corpus (Tests/corpus/README.md), ready to run.
struct CorpusCase: Sendable, CustomTestStringConvertible {
    let file: String
    let id: String
    let call: ToolCall
    let cwd: String
    let home: String
    let temporaryDirectory: String?
    let projectRoot: String?
    let files: [String]
    /// File contents, for scripts.
    let contents: [String: String]
    let symlinks: [String: String]
    let allowlist: Allowlist
    let expectedLevel: Level
    let expectedRules: [String]
    let unexpectedRules: [String]
    /// Rule id and culprit pairs that must be among the matches (`train.py:4 rm`).
    let expectedCulprits: [AllowedReason]
    let expectedSudo: Bool?
    let expectedJournal: String?
    /// Tocsin's running processes, as `[{"pid": …, "group": …}]`; none by default.
    let tocsinProcesses: [(pid: Int32, group: Int32)]

    var testDescription: String { "\(file) › \(id)" }
}

/// Reads the corpus files.
enum CorpusLoader {
    static let folder: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("corpus")

    /// Every case, or an empty list when loading fails (the `loads` test reports why).
    static let cases: [CorpusCase] = (try? load()) ?? []

    /// Loads every `*.json` file of the corpus folder, in name order.
    static func load() throws -> [CorpusCase] {
        let names: [String] = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.sorted()
        var cases: [CorpusCase] = []
        for name in names {
            let data: Data = try Data(contentsOf: folder.appendingPathComponent(name))
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CorpusError("\(name): not an object") }
            let defaults: [String: Any] = root["defaults"] as? [String: Any] ?? [:]
            for (index, raw) in ((root["cases"] as? [[String: Any]]) ?? []).enumerated() {
                cases.append(try makeCase(raw, defaults: defaults, file: name, index: index))
            }
        }
        return cases
    }

    /// Builds one case; case values override the file's defaults, and its `fs` and `symlinks` add to them.
    private static func makeCase(_ raw: [String: Any], defaults: [String: Any], file: String, index: Int) throws -> CorpusCase {
        let id: String = raw["id"] as? String ?? "#\(index)"
        let fail: (String) -> CorpusError = { CorpusError("\(file) › \(id): \($0)") }
        let call: ToolCall
        if let command = raw["command"] as? String {
            call = .bash(command: command, runInBackground: raw["run_in_background"] as? Bool ?? false)
        } else if let tool = raw["tool"] as? [String: Any], let name = tool["name"] as? String,
                  let made = ToolCall(toolName: name, toolInput: tool["input"] as? [String: Any] ?? [:]) {
            call = made
        } else {
            throw fail("needs \"command\" or a valid \"tool\"")
        }
        let env: [String: String] = (raw["env"] ?? defaults["env"]) as? [String: String] ?? [:]
        guard let home = env["HOME"] else { throw fail("env.HOME is required") }
        guard let cwd = (raw["cwd"] ?? defaults["cwd"]) as? String else { throw fail("cwd is required") }
        guard let levelName = raw["expected_level"] as? String, let level = Level(rawValue: levelName) else {
            throw fail("expected_level must be red, orange, yellow or normal")
        }
        var symlinks: [String: String] = defaults["symlinks"] as? [String: String] ?? [:]
        symlinks.merge(raw["symlinks"] as? [String: String] ?? [:]) { _, new in new }
        var contents: [String: String] = try fileContents(defaults["files"], fail: fail)
        contents.merge(try fileContents(raw["files"], fail: fail)) { _, new in new }
        let culprits: [AllowedReason] = try (raw["expected_culprits"] as? [Any] ?? []).map { entry in
            guard let pair = entry as? [String: String], let rule = pair["rule_id"], let culprit = pair["culprit"] else {
                throw fail("expected_culprits entries need rule_id and culprit")
            }
            return AllowedReason(ruleID: rule, culprit: culprit)
        }
        let entries: [[String: Any]] = raw["allowlist"] as? [[String: Any]] ?? []
        return CorpusCase(
            file: file, id: id, call: call, cwd: cwd, home: home, temporaryDirectory: env["TMPDIR"],
            projectRoot: (raw["project_root"] ?? defaults["project_root"]) as? String,
            files: (defaults["fs"] as? [String] ?? []) + (raw["fs"] as? [String] ?? []), contents: contents, symlinks: symlinks,
            allowlist: Allowlist(entries: try entries.enumerated().map { try allowEntry($1, number: $0, fail: fail) }),
            expectedLevel: level, expectedRules: raw["expected_rules"] as? [String] ?? [],
            unexpectedRules: raw["unexpected_rules"] as? [String] ?? [], expectedCulprits: culprits,
            expectedSudo: raw["expected_sudo"] as? Bool,
            expectedJournal: raw["expected_journal"] as? String,
            tocsinProcesses: ((raw["tocsin_processes"] ?? defaults["tocsin_processes"]) as? [[String: Int]] ?? []).map {
                (pid: Int32($0["pid"] ?? 0), group: Int32($0["group"] ?? 0))
            })
    }

    /// A `files` map: each value is the text, or `{ "text": …, "repeat": n }` for the text repeated n times.
    private static func fileContents(_ raw: Any?, fail: (String) -> CorpusError) throws -> [String: String] {
        guard let raw else { return [:] }
        guard let map = raw as? [String: Any] else { throw fail("files must be an object") }
        return try map.mapValues { value in
            if let text = value as? String { return text }
            guard let spec = value as? [String: Any], let text = spec["text"] as? String, let count = spec["repeat"] as? Int, count >= 0 else {
                throw fail("a files value is a string or { \"text\", \"repeat\" }")
            }
            return String(repeating: text, count: count)
        }
    }

    /// An allowlist entry written without its bookkeeping fields (id, dates, use count).
    private static func allowEntry(_ raw: [String: Any], number: Int, fail: (String) -> CorpusError) throws -> AllowEntry {
        guard let scopeName = raw["scope"] as? String, let scope = AllowScope(rawValue: scopeName) else {
            throw fail("allowlist[\(number)].scope is invalid")
        }
        let reasons: [AllowedReason]? = (raw["reasons"] as? [[String: String]])?.compactMap { reason in
            guard let rule = reason["rule_id"], let culprit = reason["culprit"] else { return nil }
            return AllowedReason(ruleID: rule, culprit: culprit)
        }
        return AllowEntry(id: "corpus-\(number)", scope: scope, ruleID: raw["rule_id"] as? String, command: raw["command"] as? String,
                          reasons: reasons, projectRoot: raw["project_root"] as? String,
                          createdAt: Date(timeIntervalSince1970: 0), useCount: 0, lastUsedAt: nil)
    }
}

/// A problem in a corpus file.
struct CorpusError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

@Suite("Corpus")
struct CorpusTests {
    @Test("The corpus loads, with unique ids per file")
    func loads() throws {
        let cases: [CorpusCase] = try CorpusLoader.load()
        #expect(cases.count >= 300)
        let keys: [String] = cases.map(\.testDescription)
        #expect(Set(keys).count == keys.count)
    }

    @Test("Corpus case", arguments: CorpusLoader.cases)
    func run(_ testCase: CorpusCase) throws {
        let disk: VirtualFileSystem = VirtualFileSystem(files: testCase.files, symlinks: testCase.symlinks, contents: testCase.contents)
        let classifier: Classifier = Classifier(rules: try RuleBook.loadDefaults(), fileSystem: disk,
                                                processes: FixedProcesses(tocsin: testCase.tocsinProcesses), clock: FrozenClock())
        let context: ClassificationContext = ClassificationContext(cwd: testCase.cwd, home: testCase.home,
                                                                   temporaryDirectory: testCase.temporaryDirectory,
                                                                   projectRoot: testCase.projectRoot)
        let classified: Classification = classifier.classify(testCase.call, context: context)
        let result: Classification = testCase.allowlist.apply(to: classified, subject: testCase.call.subject)
        let summary: String = result.matches.map { "\($0.ruleID)[\($0.culprit)]" }.joined(separator: ", ")
        #expect(result.level == testCase.expectedLevel, "matches: \(summary)")
        for rule in testCase.expectedRules {
            #expect(result.matched(rule), "missing \(rule); matches: \(summary)")
        }
        for rule in testCase.unexpectedRules {
            #expect(!result.matched(rule), "unexpected \(rule); matches: \(summary)")
        }
        for expected in testCase.expectedCulprits {
            #expect(result.matches.contains { $0.ruleID == expected.ruleID && $0.culprit == expected.culprit },
                    "missing \(expected.ruleID)[\(expected.culprit)]; matches: \(summary)")
        }
        if let sudo = testCase.expectedSudo {
            #expect(result.usesSudo == sudo)
        }
        if let journal = testCase.expectedJournal {
            #expect(result.journal.rawValue == journal)
        }
    }
}

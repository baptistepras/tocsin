import Foundation

/// The path lists the rules editor shows.
public enum RulePathList: String, Sendable, CaseIterable {
    case safe = "safe_paths"
    case secret = "secret_paths"
    case secretExceptions = "secret_exceptions"
}

/// An editable copy of a rule set, as the rules editor changes it: simple rules moved between levels, added or
/// deleted, smart rules switched, path lists edited. Locked rules cannot be changed; `issues` checks the whole set.
public struct RuleDraft: Sendable, Equatable {
    public private(set) var ruleSet: RuleSet
    /// The levels a rule can have in the editor: orange only comes from "always allow".
    public static let levels: [Level] = [.red, .yellow, .normal]

    public init(_ ruleSet: RuleSet) {
        self.ruleSet = ruleSet
    }

    /// The rules compiled into Tocsin.
    public static let defaults: RuleDraft = {
        do {
            return RuleDraft(try RuleFileDecoder.decode(Data(EmbeddedData.rulesJSON.utf8), check: .fast))
        } catch {
            preconditionFailure("Data/rules.json does not load: \(error)")
        }
    }()

    /// Whether the draft is the compiled-in rule set.
    public var isDefault: Bool { self == RuleDraft.defaults }

    /// How much of the scripts behind a command is read; the defaults when the file does not say.
    public var inspectionLimits: ScriptInspectionLimits {
        get { ruleSet.scriptInspection ?? .defaults }
        set { ruleSet.scriptInspection = newValue }
    }

    /// The user's simple rules at a level, in file order.
    public func simpleRules(at level: Level) -> [SimpleRule] {
        ruleSet.simpleRules.filter { $0.level == level }
    }

    /// Moves a simple rule to another level; false for an unknown rule or a level rules cannot have.
    @discardableResult
    public mutating func move(_ id: String, to level: Level) -> Bool {
        guard RuleDraft.levels.contains(level), let index = ruleSet.simpleRules.firstIndex(where: { $0.id == id }) else { return false }
        ruleSet.simpleRules[index].level = level
        return true
    }

    /// Deletes a simple rule.
    public mutating func remove(_ id: String) {
        ruleSet.simpleRules.removeAll { $0.id == id }
    }

    /// Adds a simple rule and returns its new id, `custom.` plus words of the pattern. An empty description becomes
    /// the pattern. Throws the pattern's problem when it does not compile.
    @discardableResult
    public mutating func addSimpleRule(pattern: String, level: Level, description: String) throws(RuleFormatError) -> String {
        let pattern: String = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try CommandPattern(pattern)
        guard RuleDraft.levels.contains(level) else { throw RuleFormatError("orange is not a rule level") }
        let description: String = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let id: String = newID(for: pattern)
        ruleSet.simpleRules.append(SimpleRule(id: id, level: level, pattern: pattern, description: description.isEmpty ? pattern : description))
        return id
    }

    /// Whether a smart rule's level and switch are fixed: tool protection, or a rule the file marks locked.
    public func isLocked(smartRule id: String) -> Bool {
        SmartRuleCatalog.definition(for: id)?.locked == true || ruleSet.smartRules.first { $0.id == id }?.locked == true
    }

    /// Sets a smart rule's level; false when it is locked or unknown.
    @discardableResult
    public mutating func setLevel(ofSmartRule id: String, to level: Level) -> Bool {
        guard RuleDraft.levels.contains(level), !isLocked(smartRule: id),
              let index = ruleSet.smartRules.firstIndex(where: { $0.id == id }) else { return false }
        ruleSet.smartRules[index].level = level
        return true
    }

    /// Switches a smart rule on or off; false when it is locked or unknown. On is written as no `enabled` key.
    @discardableResult
    public mutating func setEnabled(smartRule id: String, _ enabled: Bool) -> Bool {
        guard !isLocked(smartRule: id), let index = ruleSet.smartRules.firstIndex(where: { $0.id == id }) else { return false }
        ruleSet.smartRules[index].enabled = enabled ? nil : false
        return true
    }

    public func paths(_ list: RulePathList) -> [String] {
        switch list {
        case .safe: ruleSet.safePaths
        case .secret: ruleSet.secretPaths
        case .secretExceptions: ruleSet.secretExceptions
        }
    }

    /// Adds a path pattern at the end of a list; throws its problem, or when the list has it already.
    public mutating func addPath(_ entry: String, to list: RulePathList) throws(RuleFormatError) {
        let entry: String = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try PathPattern(entry)
        guard !paths(list).contains(entry) else { throw RuleFormatError("already in the list") }
        setPaths(paths(list) + [entry], list)
    }

    public mutating func removePath(_ entry: String, from list: RulePathList) {
        setPaths(paths(list).filter { $0 != entry }, list)
    }

    private mutating func setPaths(_ entries: [String], _ list: RulePathList) {
        switch list {
        case .safe: ruleSet.safePaths = entries
        case .secret: ruleSet.secretPaths = entries
        case .secretExceptions: ruleSet.secretExceptions = entries
        }
    }

    /// Every problem the hook would find in the draft; empty when it can be saved.
    public var issues: [RuleIssue] {
        do {
            _ = try RuleBook(ruleSet, check: .full)
            return []
        } catch {
            return error.issues
        }
    }

    /// The draft compiled, for testing commands before saving; nil when it has problems.
    public var book: RuleBook? {
        try? RuleBook(ruleSet, check: .full)
    }

    /// `custom.` and the pattern's letters and digits joined by dashes, numbered when taken.
    private func newID(for pattern: String) -> String {
        var words: [String] = []
        var current: String = ""
        for character in pattern.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        var base: String = "custom." + (words.isEmpty ? "rule" : words.joined(separator: "-"))
        if base.count > 48 { base = String(base.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
        let taken: Set<String> = Set(ruleSet.simpleRules.map(\.id) + ruleSet.smartRules.map(\.id) + LockedRules.simpleRules.map(\.id))
        guard taken.contains(base) else { return base }
        var number: Int = 2
        while taken.contains("\(base)-\(number)") { number += 1 }
        return "\(base)-\(number)"
    }
}

/// "Test a command" in the rules editor: classifies a command as the hook would, with the draft rules, the
/// always-allow list, and optionally a script's content standing in for the file the command runs.
public enum CommandTest {
    /// The level, rules and culprits the hook would give, orange included.
    public static func run(_ command: String, cwd: String, rules: RuleBook, allowlist: Allowlist,
                           script: (path: String, content: String)? = nil, home: String = NSHomeDirectory(),
                           fileSystem: any FileSystemProbe = LocalFileSystem(),
                           processes: any ProcessProbe = LocalProcesses()) -> Classification {
        var probe: any FileSystemProbe = fileSystem
        if let script, !script.path.isEmpty {
            let path: String = PathTools.normalize(script.path.hasPrefix("/") ? script.path : cwd + "/" + script.path)
            probe = OverlayFileSystem(base: fileSystem, paths: [path, PathTools.resolve(path, in: fileSystem)], content: script.content)
        }
        let call: ToolCall = .bash(command: command, runInBackground: false)
        let context: ClassificationContext = ClassificationContext(cwd: cwd, home: home,
                                                                   temporaryDirectory: ProcessInfo.processInfo.environment["TMPDIR"])
        let classification: Classification = Classifier(rules: rules, fileSystem: probe, processes: processes).classify(call, context: context)
        return classification.level == .red ? allowlist.apply(to: classification, subject: call.subject) : classification
    }

    /// The script a command runs (`train.py` in `python3 train.py`; for `make`, the Makefile found in `cwd`, else the
    /// first name make looks for), as written, so the editor can offer it as the file pasted content stands for.
    public static func scriptPath(of command: String, cwd: String, fileSystem: any FileSystemProbe = LocalFileSystem(),
                                  catalog: ScriptCatalog? = ScriptCatalog.defaults) -> String? {
        guard let catalog else { return nil }
        for simple in ShellParser.parse(command).commands where !simple.words.isEmpty {
            let texts: [String] = simple.words.map(\.text)
            if let (runner, match) = catalog.taskRunner(for: texts) {
                guard case .runs(let request) = match else { continue }
                let directory: String? = request.directory
                let folder: String = directory.map { PathTools.absolute($0, from: cwd) } ?? cwd
                let names: [String] = request.file.map { [$0] } ?? runner.syntax.files
                guard let name = names.first(where: { fileSystem.kind(of: PathTools.absolute($0, from: folder)) == .file }) ?? names.first
                else { continue }
                return directory.map { $0 + "/" + name } ?? name
            }
            if case .file(let index, _) = catalog.target(for: texts, isFile: { _ in true }, hasStandardInput: false) {
                return texts[index]
            }
        }
        return nil
    }
}

/// Another file system with one file added or replaced, for "Test a command" with pasted script content.
/// The file is known by its path as typed and with its folder's symlinks resolved (`/tmp` is `/private/tmp`).
struct OverlayFileSystem: FileSystemProbe {
    let base: any FileSystemProbe
    let paths: Set<String>
    let content: String

    func kind(of path: String) -> FileKind? {
        paths.contains(path) ? .file : base.kind(of: path)
    }

    func symlinkTarget(of path: String) -> String? {
        paths.contains(path) ? nil : base.symlinkTarget(of: path)
    }

    func entries(of directory: String) -> [String] {
        var names: [String] = base.entries(of: directory)
        for path in paths where PathTools.parent(of: path) == directory {
            let name: String = PathTools.lastComponent(path)
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    func read(_ path: String, limit: Int) -> FileRead {
        guard paths.contains(path) else { return base.read(path, limit: limit) }
        let data: Data = Data(content.utf8)
        return data.count > limit ? .tooLarge(data.count) : .contents(data)
    }
}

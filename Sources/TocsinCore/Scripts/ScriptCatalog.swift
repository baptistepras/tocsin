import Foundation

/// The script patterns, validated and prepared: finds the script behind a command and the language of a file.
public struct ScriptCatalog: Sendable {
    public let patterns: ScriptPatternSet
    let languages: [CompiledLanguage]
    let interpreters: [CompiledInterpreter]
    let runners: [CompiledInterpreter]
    let taskRunners: [CompiledTaskRunner]
    let scriptRules: [Glob]
    /// The script and runner rules: normal rules that never hide another rule matching the same command.
    let passiveRules: [Glob]
    private let interpreterNames: NameIndex
    private let runnerNames: NameIndex
    private let taskRunnerNames: NameIndex

    /// The compiled-in defaults, loaded on first use; nil only if they are broken (a test guards against that).
    public static let defaults: ScriptCatalog? = try? loadDefaults()

    /// Loads the copy of `Data/script-patterns.json` compiled into Tocsin.
    public static func loadDefaults(check: RuleCheck = .fast) throws(RuleSetError) -> ScriptCatalog {
        try ScriptCatalog(json: Data(EmbeddedData.scriptPatternsJSON.utf8), check: check)
    }

    /// Decodes and validates a patterns file, reporting every problem with its location.
    public init(json: Data, check: RuleCheck = .full) throws(RuleSetError) {
        var issues: [RuleIssue] = []
        if check == .full {
            do {
                issues = ScriptPatternValidation.unknownKeys(in: try JSONSerialization.jsonObject(with: json))
            } catch {
                throw RuleSetError(issues: [RuleIssue(location: "file", message: "not valid JSON (\(error.localizedDescription))")])
            }
        }
        let set: ScriptPatternSet
        do {
            set = try JSONDecoder().decode(ScriptPatternSet.self, from: json)
        } catch let error as DecodingError {
            throw RuleSetError(issues: issues + [RuleFileDecoder.describe(error)])
        } catch {
            throw RuleSetError(issues: issues + [RuleIssue(location: "file", message: error.localizedDescription)])
        }
        issues += ScriptPatternValidation.check(set)
        guard issues.isEmpty else { throw RuleSetError(issues: issues) }
        self.init(validated: set)
    }

    /// Prepares a set that already passed validation.
    private init(validated set: ScriptPatternSet) {
        patterns = set
        languages = set.languages.map(CompiledLanguage.init)
        var interpreters: [CompiledInterpreter] = []
        for (index, language) in set.languages.enumerated() {
            interpreters += language.interpreters.map { CompiledInterpreter($0, language: index) }
        }
        self.interpreters = interpreters
        runners = set.runners.map { CompiledInterpreter($0, language: nil) }
        taskRunners = (set.taskRunners ?? []).map(CompiledTaskRunner.init)
        scriptRules = (set.scriptRules ?? []).map(Glob.init)
        passiveRules = scriptRules + (set.runnerRules ?? []).map(Glob.init)
        interpreterNames = NameIndex(interpreters.map(\.names))
        runnerNames = NameIndex(runners.map(\.names))
        taskRunnerNames = NameIndex(taskRunners.map(\.names))
    }

    /// The language reading files of unknown languages, if the patterns define one.
    var genericLanguage: Int? {
        languages.firstIndex { $0.syntax.resolvedKind == .generic }
    }

    /// The first task runner the command is, with what it asks for.
    func taskRunner(for texts: [String]) -> (CompiledTaskRunner, CompiledTaskRunner.Match)? {
        guard let first = texts.first else { return nil }
        for index in taskRunnerNames.candidates(CommandPattern.baseName(first)) {
            let runner: CompiledTaskRunner = taskRunners[index]
            let match: CompiledTaskRunner.Match = runner.match(texts)
            if case .none = match { continue }
            return (runner, match)
        }
        return nil
    }

    /// The language with this id.
    func language(id: String) -> Int? {
        languages.firstIndex { $0.syntax.id == id }
    }

    /// What a command runs: a script file, code given inline, or code on standard input. `isFile` says
    /// whether a word names an existing regular file. Nil when the command runs no script Tocsin can read.
    func target(for texts: [String], isFile: (Int) -> Bool, hasStandardInput: Bool) -> ScriptTarget? {
        target(for: texts, start: 0, isFile: isFile, hasStandardInput: hasStandardInput)
    }

    private func target(for texts: [String], start: Int, isFile: (Int) -> Bool, hasStandardInput: Bool) -> ScriptTarget? {
        guard start < texts.count else { return nil }
        let name: String = CommandPattern.baseName(texts[start])
        for interpreter in interpreterNames.candidates(name).map({ interpreters[$0] }) where interpreter.matches(texts, at: start) {
            switch interpreter.scan(texts, at: start, isFile: isFile) {
            case .stop:
                return nil
            case .found(let target):
                return target
            case .nothing:
                guard hasStandardInput, let language = interpreter.language, languages[language].syntax.resolvedKind == .code else { continue }
                return .standardInput(language: language, origin: CommandPattern.baseName(texts[start]))
            }
        }
        for runner in runnerNames.candidates(name).map({ runners[$0] }) where runner.matches(texts, at: start) {
            guard let position = runner.firstPositional(texts, at: start) else { continue }
            if isFile(position) { return .file(wordIndex: position, language: nil) }
            return target(for: texts, start: position, isFile: isFile, hasStandardInput: hasStandardInput)
        }
        if texts[start].utf8.contains(UInt8(ascii: "/")), isFile(start) { return .file(wordIndex: start, language: nil) }
        return nil
    }

    /// The language of a file read from disk: from its `#!` line, else from its extension.
    func language(ofText text: Substring, path: String) -> Int? {
        if text.hasPrefix("#!"), let name = ScriptCatalog.shebangInterpreter(text) {
            if let index = languages.firstIndex(where: { $0.shebangs.contains { $0.matches(name) } }) { return index }
        }
        let name: String = PathTools.lastComponent(path)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        let suffix: String = String(name[dot...]).lowercased()
        return languages.firstIndex { $0.extensions.contains(suffix) }
    }

    /// The interpreter named on a `#!` line, looking through `env` and its options.
    static func shebangInterpreter(_ text: Substring) -> String? {
        let line: Substring = text.dropFirst(2).prefix { $0 != "\n" }
        let parts: [Substring] = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
        guard let first = parts.first else { return nil }
        let name: String = CommandPattern.baseName(String(first))
        guard name == "env" else { return name }
        for part in parts.dropFirst() where !part.hasPrefix("-") && !part.contains("=") {
            return CommandPattern.baseName(String(part))
        }
        return nil
    }

    /// The file an import names, if it exists: relative to the importing file's folder.
    func resolve(_ reference: ImportReference, from directory: String, isFile: (String) -> Bool) -> String? {
        var name: Substring = Substring(reference.name)
        var base: String = directory
        if reference.syntax.kind == .module {
            let dots: Int = name.prefix { $0 == "." }.count
            name = name.dropFirst(dots)
            for _ in 1..<max(dots, 1) { base = PathTools.parent(of: base) }
            guard !name.isEmpty else { return nil }
            if let separator = reference.syntax.separator, !separator.isEmpty {
                name = Substring(name.replacingOccurrences(of: separator, with: "/"))
            }
        }
        for candidate in reference.syntax.candidates {
            let relative: String = candidate.replacingOccurrences(of: "{}", with: name)
            let path: String = PathTools.normalize(PathTools.absolute(relative, from: base))
            if isFile(path) { return path }
        }
        return nil
    }
}

/// What a command runs, found by `ScriptCatalog.target(for:isFile:hasStandardInput:)`.
enum ScriptTarget: Equatable {
    /// A file named by the word at this index; the language is nil when it must be detected from the file.
    case file(wordIndex: Int, language: Int?)
    /// Code given in the word at this index (`python -c '…'`); `origin` names it in culprits.
    case inline(wordIndex: Int, language: Int, origin: String)
    /// Code fed through a heredoc or a here-string.
    case standardInput(language: Int, origin: String)
}

/// An interpreter or runner, ready to match command words.
struct CompiledInterpreter: Sendable {
    let syntax: InterpreterSyntax
    let names: [Glob]
    /// Alternatives for each subcommand word (`run` in `deno run`).
    let subcommands: [[String]]
    let language: Int?
    private let withValue: Set<String>
    private let inline: Set<String>
    private let scripts: Set<String>
    private let stops: Set<String>

    /// Result of reading an interpreter's arguments.
    enum Scan {
        /// There is nothing to read, and no other interpreter should be tried (`python -m pytest`).
        case stop
        /// No script argument.
        case nothing
        case found(ScriptTarget)
    }

    init(_ syntax: InterpreterSyntax, language: Int?) {
        self.syntax = syntax
        let words: [Substring] = syntax.command.split(separator: " ")
        names = (words.first ?? "").split(separator: "|").map { Glob(String($0)) }
        subcommands = words.dropFirst().map { $0.split(separator: "|").map(String.init) }
        self.language = language
        withValue = Set(syntax.optionsWithValue ?? [])
        inline = Set(syntax.inlineOptions ?? [])
        scripts = Set(syntax.scriptOptions ?? [])
        stops = Set(syntax.stopOptions ?? [])
    }

    /// Whether the command at `start` is this interpreter, subcommands and required options included.
    func matches(_ texts: [String], at start: Int) -> Bool {
        let name: String = CommandPattern.baseName(texts[start])
        guard names.contains(where: { $0.matches(name) }) else { return false }
        for (offset, alternatives) in subcommands.enumerated() {
            let index: Int = start + 1 + offset
            guard index < texts.count, alternatives.contains(texts[index]) else { return false }
        }
        guard let required = syntax.requiredOptions, !required.isEmpty else { return true }
        return texts[(start + 1)...].contains { text in required.contains { text == $0 || text.hasPrefix($0 + "=") } }
    }

    /// Index of the first positional argument after the options.
    func firstPositional(_ texts: [String], at start: Int) -> Int? {
        var index: Int = start + 1 + subcommands.count
        while index < texts.count {
            let text: String = texts[index]
            if text == "--" { return index + 1 < texts.count ? index + 1 : nil }
            guard isOption(text) else { return index }
            index += withValue.contains(text) ? 2 : 1
        }
        return nil
    }

    /// Reads the arguments for inline code, a script option or a script file.
    func scan(_ texts: [String], at start: Int, isFile: (Int) -> Bool) -> Scan {
        guard let language else { return .nothing }
        let origin: String = CommandPattern.baseName(texts[start])
        var index: Int = start + 1 + subcommands.count
        while index < texts.count {
            let text: String = texts[index]
            if text == "--" {
                index += 1
                break
            }
            guard isOption(text) else { break }
            if stops.contains(text) { return .stop }
            if inline.contains(text) {
                guard index + 1 < texts.count else { return .stop }
                return .found(.inline(wordIndex: index + 1, language: language, origin: "\(origin) \(text)"))
            }
            if scripts.contains(text) {
                guard index + 1 < texts.count, isFile(index + 1) else { return .stop }
                return .found(.file(wordIndex: index + 1, language: language))
            }
            index += withValue.contains(text) ? 2 : 1
        }
        guard index < texts.count else { return .nothing }
        if syntax.inlinePositional == true {
            return .found(.inline(wordIndex: index, language: language, origin: origin))
        }
        return isFile(index) ? .found(.file(wordIndex: index, language: language)) : .nothing
    }

    private func isOption(_ text: String) -> Bool {
        (text.hasPrefix("-") && text != "-") || withValue.contains(text)
    }
}

/// A task runner, ready to read its command line.
struct CompiledTaskRunner: Sendable {
    let syntax: TaskRunnerSyntax
    let names: [Glob]
    /// Alternatives for each subcommand word (`run` in `npm run`).
    private let subcommands: [[String]]
    private let withValue: Set<String>
    private let fileOptions: Set<String>
    private let directoryOptions: Set<String>
    private let noRun: Set<String>

    /// What the command line asks for.
    struct Request {
        /// Tasks named on the command line, in order; empty means the default task.
        var tasks: [String] = []
        /// Arguments after the task, for runners that pass them on (just recipe parameters).
        var arguments: [String] = []
        /// `NAME=value` overrides (make, just).
        var assignments: [(String, String)] = []
        var file: String?
        var directory: String?
    }

    /// How a command line relates to this runner.
    enum Match {
        /// Another command.
        case none
        /// This runner, but nothing runs (`make -n`, `npm run` alone, `bun test`).
        case nothingRuns
        case runs(Request)
    }

    init(_ syntax: TaskRunnerSyntax) {
        self.syntax = syntax
        let words: [Substring] = syntax.command.split(separator: " ")
        names = (words.first ?? "").split(separator: "|").map { Glob(String($0)) }
        subcommands = words.dropFirst().map { $0.split(separator: "|").map(String.init) }
        withValue = Set(syntax.optionsWithValue ?? [])
        fileOptions = Set(syntax.fileOptions ?? [])
        directoryOptions = Set(syntax.directoryOptions ?? [])
        noRun = Set(syntax.noRunOptions ?? [])
    }

    /// Reads the command's words. Options may come before the subcommand words (`npm --prefix web run x`).
    func match(_ texts: [String]) -> Match {
        guard let first = texts.first, names.contains(where: { $0.matches(CommandPattern.baseName(first)) }) else { return .none }
        var request: Request = Request()
        var positionals: [String] = []
        var stopped: Bool = false
        var optionsEnded: Bool = false
        var index: Int = 1
        while index < texts.count {
            let text: String = texts[index]
            index += 1
            if optionsEnded || !text.hasPrefix("-") || text == "-" {
                if syntax.format != .packageScripts, !optionsEnded, positionals.count >= subcommands.count,
                   let equal = text.firstIndex(of: "="), ShellAnalyzer.isAssignment(text) {
                    request.assignments.append((String(text[..<equal]), String(text[text.index(after: equal)...])))
                } else {
                    positionals.append(text)
                }
                continue
            }
            if text == "--" {
                // npm passes what follows to the script; make and just read on
                if syntax.format == .packageScripts, positionals.count > subcommands.count { break }
                optionsEnded = true
                continue
            }
            let (name, inlineValue): (String, String?) = CompiledTaskRunner.split(text)
            if noRun.contains(name) || isNoRunCluster(text) { stopped = true }
            let takesValue: Bool = fileOptions.contains(name) || directoryOptions.contains(name) || withValue.contains(name)
            var value: String? = inlineValue
            if takesValue, value == nil, index < texts.count {
                value = texts[index]
                index += 1
            }
            if fileOptions.contains(name) { request.file = value }
            if directoryOptions.contains(name) { request.directory = value }
        }
        for (offset, alternatives) in subcommands.enumerated() {
            guard offset < positionals.count, alternatives.contains(positionals[offset]) else { return .none }
        }
        positionals.removeFirst(subcommands.count)
        if stopped { return .nothingRuns }
        if let task = syntax.task {
            request.tasks = [task]
            return .runs(request)
        }
        guard let firstTask = positionals.first else { return syntax.defaultTask == true ? .runs(request) : .nothingRuns }
        if (syntax.ignoredTasks ?? []).contains(firstTask) { return .nothingRuns }
        if syntax.allPositionals == true {
            request.tasks = positionals
        } else {
            request.tasks = [firstTask]
            request.arguments = Array(positionals.dropFirst())
        }
        return .runs(request)
    }

    /// `--file=x` as a name and a value.
    private static func split(_ text: String) -> (String, String?) {
        guard text.hasPrefix("--"), let equal = text.firstIndex(of: "=") else { return (text, nil) }
        return (String(text[..<equal]), String(text[text.index(after: equal)...]))
    }

    /// Whether a group of short options (`-sn`) holds a no-run option.
    private func isNoRunCluster(_ text: String) -> Bool {
        guard !text.hasPrefix("--"), text.count > 2, text.dropFirst().allSatisfy(\.isLetter) else { return false }
        return text.dropFirst().contains { noRun.contains("-\($0)") }
    }
}

/// Validation of a patterns file beyond what decoding checks.
enum ScriptPatternValidation {
    /// Keys the format does not define, at every level.
    static func unknownKeys(in object: Any) -> [RuleIssue] {
        guard let top = object as? [String: Any] else {
            return [RuleIssue(location: "file", message: "the top level must be an object")]
        }
        var issues: [RuleIssue] = check(top, allowed: ScriptPatternSet.CodingKeys.allCases.map(\.rawValue), at: "file")
        for (index, runner) in ((top["runners"] as? [Any]) ?? []).enumerated() {
            if let runner = runner as? [String: Any] {
                issues += check(runner, allowed: InterpreterSyntax.CodingKeys.allCases.map(\.rawValue), at: "runners[\(index)]")
            }
        }
        for (index, runner) in ((top["task_runners"] as? [Any]) ?? []).enumerated() {
            if let runner = runner as? [String: Any] {
                issues += check(runner, allowed: TaskRunnerSyntax.CodingKeys.allCases.map(\.rawValue), at: "task_runners[\(index)]")
            }
        }
        for (index, language) in ((top["languages"] as? [Any]) ?? []).enumerated() {
            guard let language = language as? [String: Any] else { continue }
            let at: String = "languages[\(index)]" + ((language["id"] as? String).map { " (\($0))" } ?? "")
            issues += check(language, allowed: LanguageSyntax.CodingKeys.allCases.map(\.rawValue), at: at)
            if let notebook = language["notebook"] as? [String: Any] {
                issues += check(notebook, allowed: NotebookSyntax.CodingKeys.allCases.map(\.rawValue), at: "\(at).notebook")
            }
            let nested: [(String, [String])] = [
                ("interpreters", InterpreterSyntax.CodingKeys.allCases.map(\.rawValue)),
                ("strings", StringSyntax.CodingKeys.allCases.map(\.rawValue)),
                ("calls", CallSyntax.CodingKeys.allCases.map(\.rawValue)),
                ("imports", ["keyword", "kind", "separator", "candidates"]),
            ]
            for (key, allowed) in nested {
                for (position, entry) in ((language[key] as? [Any]) ?? []).enumerated() {
                    if let entry = entry as? [String: Any] { issues += check(entry, allowed: allowed, at: "\(at).\(key)[\(position)]") }
                }
            }
        }
        return issues
    }

    private static func check(_ object: [String: Any], allowed: [String], at location: String) -> [RuleIssue] {
        object.keys.filter { !allowed.contains($0) }.sorted().map { RuleIssue(location: location, message: "unknown key \($0.debugDescription)") }
    }

    /// Checks values: version, sizes, ids, markers and templates.
    static func check(_ set: ScriptPatternSet) -> [RuleIssue] {
        var issues: [RuleIssue] = []
        func add(_ location: String, _ message: String) { issues.append(RuleIssue(location: location, message: message)) }
        if set.version != 1 { add("version", "unsupported version \(set.version) (expected 1)") }
        if set.maxFileBytes <= 0 { add("max_file_bytes", "must be positive") }
        for (index, runner) in set.runners.enumerated() {
            checkInterpreter(runner, at: "runners[\(index)]", add: add)
        }
        for (index, runner) in (set.taskRunners ?? []).enumerated() {
            let at: String = "task_runners[\(index)]"
            checkInterpreter(InterpreterSyntax(command: runner.command), at: at, add: add)
            if runner.files.isEmpty || runner.files.contains("") { add(at, "needs non-empty file names") }
        }
        for rule in set.scriptRules ?? [] where rule.isEmpty { add("script_rules", "empty rule id") }
        for rule in set.runnerRules ?? [] where rule.isEmpty { add("runner_rules", "empty rule id") }
        if set.languages.filter({ $0.resolvedKind == .generic }).count > 1 { add("languages", "at most one language may be generic") }
        var seen: Set<String> = []
        for (index, language) in set.languages.enumerated() {
            let at: String = "languages[\(index)] (\(language.id))"
            if !isValidID(language.id) { add(at, "id must be lowercase letters, digits and dashes") }
            if !seen.insert(language.id).inserted { add(at, "duplicate id") }
            if (language.resolvedKind == .notebook) != (language.notebook != nil) {
                add(at, "a notebook language needs a notebook entry, and only it may have one")
            }
            for suffix in language.extensions where !suffix.hasPrefix(".") || suffix.count < 2 {
                add("\(at).extensions", "\(suffix.debugDescription) must start with a dot")
            }
            for (position, interpreter) in language.interpreters.enumerated() {
                checkInterpreter(interpreter, at: "\(at).interpreters[\(position)]", add: add)
            }
            for marker in language.lineComments ?? [] where marker.isEmpty { add("\(at).line_comments", "empty marker") }
            for (position, pair) in (language.blockComments ?? []).enumerated() where pair.count != 2 || pair.contains("") {
                add("\(at).block_comments[\(position)]", "needs an opening and a closing marker")
            }
            for (position, pair) in (language.lists ?? []).enumerated() where pair.count != 2 || pair[0].isEmpty || pair[1].count != 1 {
                add("\(at).lists[\(position)]", "needs an opening marker and a one-character closing marker")
            }
            for (position, string) in (language.strings ?? []).enumerated() {
                let location: String = "\(at).strings[\(position)]"
                if string.open.isEmpty || string.close == "" { add(location, "empty open or close marker") }
                if let escape = string.escape, escape.unicodeScalars.count != 1 { add(location, "escape must be one character") }
                if (string.interpolation ?? []).contains("") { add(location, "empty interpolation marker") }
            }
            for (position, call) in (language.calls ?? []).enumerated() {
                let location: String = "\(at).calls[\(position)]"
                if call.names.isEmpty || call.names.contains("") { add(location, "needs non-empty names") }
                if (call.argument ?? 0) < 0 { add(location, "argument must be 0 or more") }
            }
            for (position, entry) in (language.imports ?? []).enumerated() {
                let location: String = "\(at).imports[\(position)]"
                if entry.keyword.isEmpty { add(location, "empty keyword") }
                if entry.candidates.isEmpty || entry.candidates.contains(where: { !$0.contains("{}") }) {
                    add(location, "every candidate must contain {}")
                }
            }
        }
        return issues
    }

    /// Lowercase letters, digits and dashes, starting with a letter.
    private static func isValidID(_ id: String) -> Bool {
        guard let first = id.unicodeScalars.first, ("a"..."z").contains(first) else { return false }
        return id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || $0.isASCIIDigit || $0 == "-" }
    }

    private static func checkInterpreter(_ interpreter: InterpreterSyntax, at location: String, add: (String, String) -> Void) {
        let words: [Substring] = interpreter.command.split(separator: " ")
        if words.isEmpty || words.contains(where: { $0.split(separator: "|", omittingEmptySubsequences: false).contains("") }) {
            add(location, "command \(interpreter.command.debugDescription) needs a name and non-empty alternatives")
        }
    }
}

/// Entries by literal command name, plus those whose name has a wildcard, so that a command is only tested
/// against the entries that can match it. Candidates keep the entries' order, since the first match wins.
struct NameIndex: Sendable {
    private let byName: [String: [Int]]
    private let wildcards: [Int]

    init(_ names: [[Glob]]) {
        var byName: [String: [Int]] = [:]
        var wildcards: [Int] = []
        for (index, globs) in names.enumerated() {
            if globs.allSatisfy(\.isLiteral) {
                for glob in Set(globs) { byName[glob.pattern, default: []].append(index) }
            } else {
                wildcards.append(index)
            }
        }
        self.byName = byName
        self.wildcards = wildcards
    }

    /// The entries that may match this command name, in order.
    func candidates(_ name: String) -> [Int] {
        let literal: [Int] = byName[name] ?? []
        if wildcards.isEmpty { return literal }
        if literal.isEmpty { return wildcards }
        return (literal + wildcards).sorted()
    }
}

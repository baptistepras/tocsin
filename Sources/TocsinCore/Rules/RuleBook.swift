import Foundation

/// A validated rule set, compiled for matching. Build one with `init(_:)`, `init(json:)` or `loadDefaults()`.
public struct RuleBook: Sendable {
    public let ruleSet: RuleSet
    public let safePaths: [PathPattern]
    public let secretPaths: [PathPattern]
    public let secretExceptions: [PathPattern]
    public let personalConfigPaths: [PathPattern]
    public let protectedPaths: [PathPattern]
    /// Smart-rule parameters that hold patterns, compiled, by rule id then parameter name.
    public let smartPatterns: [String: [String: [CommandPattern]]]
    let simpleRules: [CompiledSimpleRule]
    /// Indices into `simpleRules` by literal command name, and the rules whose name has a wildcard or a slash.
    let rulesByName: [String: [Int]]
    let otherRules: [Int]
    let optionsWithValue: [String: Set<String>]
    let infoArguments: Set<String>
    /// Positions in `ruleSet.smartRules`, by id.
    private let smartRuleIndices: [String: Int]

    /// Validates and compiles a rule set; throws every problem found at once.
    public init(_ ruleSet: RuleSet, check: RuleCheck = .full) throws(RuleSetError) {
        var compiler: RuleCompiler = RuleCompiler(check: check)
        let simpleRules: [CompiledSimpleRule] = compiler.compileSimpleRules(ruleSet.simpleRules)
            + compiler.compileSimpleRules(LockedRules.simpleRules, builtIn: true)
        let smartPatterns: [String: [String: [CommandPattern]]] = compiler.compileSmartRules(ruleSet.smartRules)
        compiler.checkUniqueIDs(ruleSet)
        let safePaths: [PathPattern] = compiler.compilePaths(ruleSet.safePaths, key: "safe_paths")
        let secretPaths: [PathPattern] = compiler.compilePaths(ruleSet.secretPaths, key: "secret_paths")
        let secretExceptions: [PathPattern] = compiler.compilePaths(ruleSet.secretExceptions, key: "secret_exceptions")
        let personalConfigPaths: [PathPattern] = compiler.compilePaths(ruleSet.personalConfigPaths, key: "personal_config_paths")
        let protectedPaths: [PathPattern] = compiler.compilePaths(ruleSet.protectedPaths, key: "protected_paths")
        compiler.checkTopLevel(ruleSet)
        guard compiler.issues.isEmpty else { throw RuleSetError(issues: compiler.issues) }

        self.ruleSet = ruleSet
        self.simpleRules = simpleRules
        var rulesByName: [String: [Int]] = [:]
        var otherRules: [Int] = []
        for (index, compiled) in simpleRules.enumerated() {
            if let names = compiled.pattern.literalNames {
                for name in Set(names) { rulesByName[name, default: []].append(index) }
            } else {
                otherRules.append(index)
            }
        }
        self.rulesByName = rulesByName
        self.otherRules = otherRules
        self.smartPatterns = smartPatterns
        self.safePaths = safePaths
        self.secretPaths = secretPaths
        self.secretExceptions = secretExceptions
        self.personalConfigPaths = personalConfigPaths
        self.protectedPaths = protectedPaths
        self.optionsWithValue = ruleSet.commands.mapValues { Set($0.optionsWithValue ?? []) }
        self.infoArguments = Set(ruleSet.infoArguments)
        self.smartRuleIndices = Dictionary(ruleSet.smartRules.enumerated().map { ($1.id, $0) }) { first, _ in first }
    }

    /// Decodes, validates and compiles a rules file; decoding errors (and, in full mode, unknown keys) are issues.
    public init(json: Data, check: RuleCheck = .full) throws(RuleSetError) {
        let ruleSet: RuleSet = try RuleFileDecoder.decode(json, check: check)
        try self.init(ruleSet, check: check)
    }

    /// The rules compiled into Tocsin (from `Data/rules.json`, which the tests check in full).
    public static func loadDefaults(check: RuleCheck = .fast) throws(RuleSetError) -> RuleBook {
        try RuleBook(json: Data(EmbeddedData.rulesJSON.utf8), check: check)
    }

    /// How much of the scripts behind a command is read.
    public var inspectionLimits: ScriptInspectionLimits {
        ruleSet.scriptInspection ?? .defaults
    }

    /// The smart rule with this id, if the rule set has it.
    public func smartRule(_ id: String) -> SmartRule? {
        smartRuleIndices[id].map { ruleSet.smartRules[$0] }
    }

    /// The smart rule with this id when it is present and enabled.
    func enabledSmartRule(_ id: String) -> SmartRule? {
        smartRule(id).flatMap { $0.isEnabled ? $0 : nil }
    }

    /// A smart rule's parameter values (empty when absent).
    func parameter(_ key: String, of id: String) -> [String] {
        smartRule(id)?.parameters?[key] ?? []
    }

    /// How a command reads its arguments, by base name.
    func syntax(_ name: String) -> CommandSyntax? {
        ruleSet.commands[name]
    }

    /// Splits a command's arguments (words after the name) using its syntax entry.
    func arguments(of name: String, _ arguments: [String]) -> CommandArguments {
        CommandArguments(arguments, optionsWithValue: optionsWithValue[name] ?? [])
    }

    /// Matches a pattern against a command's words; returns the split arguments when it matches.
    func match(_ pattern: CommandPattern, words: [String]) -> CommandArguments? {
        guard let name = words.first, pattern.matchesName(name) else { return nil }
        let parsed: CommandArguments = arguments(of: CommandPattern.baseName(name), Array(words.dropFirst()))
        return pattern.match(parsed) == nil ? nil : parsed
    }

    /// Whether a simple rule whose id matches one of the globs can match a command with this name; a quick filter
    /// before `matchSimpleRules`.
    func mayMatch(_ name: String, ruleIDs: [Glob]) -> Bool {
        let candidates: [Int] = (rulesByName[CommandPattern.baseName(name)] ?? []) + otherRules
        return candidates.contains { index in
            let compiled: CompiledSimpleRule = simpleRules[index]
            return ruleIDs.contains { $0.matches(compiled.rule.id) } && compiled.pattern.matchesName(name)
        }
    }

    /// Simple rules matching one command, given as its words (name first, already expanded by the caller).
    /// When a normal rule matches, it wins: only the normal matches are returned, plus the locked ones, which nothing
    /// hides. Rules whose id matches `passive` (the script runners, whose content is inspected instead) never win that way.
    public func matchSimpleRules(_ words: [String], passive: [Glob] = []) -> [SimpleRuleMatch] {
        guard let name = words.first else { return [] }
        let arguments: [String] = Array(words.dropFirst())
        let base: String = CommandPattern.baseName(name)
        let candidates: [Int] = ((rulesByName[base] ?? []) + otherRules).sorted()
        let parsed: CommandArguments = CommandArguments(arguments, optionsWithValue: optionsWithValue[base] ?? [])
        let infoOnly: Bool = !arguments.isEmpty && arguments.allSatisfy(infoArguments.contains)
        var matches: [SimpleRuleMatch] = []
        for compiled in candidates.map({ simpleRules[$0] }) where compiled.pattern.matchesName(name) {
            if infoOnly, compiled.rule.skipInfoOnly == true { continue }
            guard let indices = compiled.match(parsed) else { continue }
            let wordIndices: [Int] = [0] + indices.map { $0 + 1 }.sorted()
            let culprit: String = wordIndices.map { words[$0] }.joined(separator: " ")
            matches.append(SimpleRuleMatch(rule: compiled.rule, culprit: culprit, wordIndices: wordIndices))
        }
        let normal: [SimpleRuleMatch] = matches.filter { match in
            match.rule.level == .normal && !passive.contains { $0.matches(match.rule.id) }
        }
        return normal.isEmpty ? matches : normal + matches.filter { $0.rule.locked == true }
    }
}

/// How thoroughly a rules file is checked when loaded.
public enum RuleCheck: Sendable {
    /// Everything, including unknown keys and regular expression syntax: for files a person edits.
    case full
    /// Skips the checks that only catch hand-editing mistakes, to keep the hook fast.
    /// An invalid regular expression then simply matches nothing.
    case fast
}

/// One simple rule that matched, with the words responsible.
public struct SimpleRuleMatch: Sendable, Equatable {
    public let rule: SimpleRule
    /// The matched words joined by spaces, for example `git push` or `git branch -D`.
    public let culprit: String
    /// Indices of the matched words in the command's words (0 is the command name).
    public let wordIndices: [Int]
}

/// Every problem found in a rules file.
public struct RuleSetError: Error, Sendable, Equatable, CustomStringConvertible {
    public let issues: [RuleIssue]

    public var description: String {
        issues.map(\.description).joined(separator: "\n")
    }
}

/// One problem, with where it is (for example `simple_rules[3] (git.push).pattern`).
public struct RuleIssue: Sendable, Equatable, CustomStringConvertible {
    public let location: String
    public let message: String

    public var description: String { "\(location): \(message)" }
}

/// A simple rule with its pattern and argument conditions compiled.
struct CompiledSimpleRule: Sendable {
    let rule: SimpleRule
    let pattern: CommandPattern
    let anyArgument: [ArgumentMatcher]
    let everyArgument: [ArgumentMatcher]

    /// Indices of the arguments responsible for the match, or nil when the rule does not match.
    func match(_ arguments: CommandArguments) -> [Int]? {
        guard var indices = pattern.match(arguments) else { return nil }
        if rule.exact == true, arguments.positionals.count != pattern.positionalCount { return nil }
        if !anyArgument.isEmpty {
            let found = arguments.positionals.first { entry in anyArgument.contains { $0.matches(entry.word) } }
            guard let found else { return nil }
            indices.append(found.index)
        }
        if !everyArgument.isEmpty {
            guard !arguments.all.isEmpty else { return nil }
            let allMatch: Bool = arguments.all.allSatisfy { word in everyArgument.contains { $0.matches(word) } }
            guard allMatch else { return nil }
        }
        return Array(Set(indices))
    }
}

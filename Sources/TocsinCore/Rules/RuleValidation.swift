import Foundation

/// Decodes a rules file, reporting unknown keys (usually typos) and decoding errors with their location.
enum RuleFileDecoder {
    /// Decodes the file, or throws every problem found.
    static func decode(_ data: Data, check: RuleCheck) throws(RuleSetError) -> RuleSet {
        var issues: [RuleIssue] = []
        if check == .full {
            do {
                issues = unknownKeys(in: try JSONSerialization.jsonObject(with: data))
            } catch {
                throw RuleSetError(issues: [RuleIssue(location: "file", message: "not valid JSON (\(error.localizedDescription))")])
            }
        }
        do {
            let ruleSet: RuleSet = try JSONDecoder().decode(RuleSet.self, from: data)
            if issues.isEmpty { return ruleSet }
        } catch let error as DecodingError {
            issues.append(describe(error))
        } catch {
            issues.append(RuleIssue(location: "file", message: error.localizedDescription))
        }
        throw RuleSetError(issues: issues)
    }

    /// Keys that the format does not define, at the top level, in rules and in command syntax entries.
    static func unknownKeys(in object: Any) -> [RuleIssue] {
        guard let top = object as? [String: Any] else {
            return [RuleIssue(location: "file", message: "the top level must be an object")]
        }
        var issues: [RuleIssue] = check(top, allowed: RuleSet.CodingKeys.allCases.map(\.rawValue), at: "file")
        for (key, allowed) in [("simple_rules", SimpleRule.CodingKeys.allCases.map(\.rawValue)),
                               ("smart_rules", SmartRule.CodingKeys.allCases.map(\.rawValue))] {
            for (index, rule) in ((top[key] as? [Any]) ?? []).enumerated() {
                guard let rule = rule as? [String: Any] else { continue }
                let id: String = (rule["id"] as? String).map { " (\($0))" } ?? ""
                issues += check(rule, allowed: allowed, at: "\(key)[\(index)]\(id)")
            }
        }
        if let limits = top["script_inspection"] as? [String: Any] {
            issues += check(limits, allowed: ScriptInspectionLimits.CodingKeys.allCases.map(\.rawValue), at: "script_inspection")
        }
        for (name, syntax) in (top["commands"] as? [String: Any]) ?? [:] {
            guard let syntax = syntax as? [String: Any] else { continue }
            issues += check(syntax, allowed: CommandSyntax.CodingKeys.allCases.map(\.rawValue), at: "commands.\(name)")
            if let prefix = syntax["prefix"] as? [String: Any] {
                issues += check(prefix, allowed: PrefixSyntax.CodingKeys.allCases.map(\.rawValue), at: "commands.\(name).prefix")
            }
            if let search = syntax["search"] as? [String: Any] {
                issues += check(search, allowed: SearchSyntax.CodingKeys.allCases.map(\.rawValue), at: "commands.\(name).search")
            }
        }
        return issues
    }

    /// One issue per key of the object that is not allowed, in sorted order.
    private static func check(_ object: [String: Any], allowed: [String], at location: String) -> [RuleIssue] {
        object.keys.filter { !allowed.contains($0) }.sorted().map { RuleIssue(location: location, message: "unknown key \($0.debugDescription)") }
    }

    /// Turns a decoding error into an issue located by its JSON path.
    static func describe(_ error: DecodingError) -> RuleIssue {
        let context: DecodingError.Context
        var message: String
        switch error {
        case .typeMismatch(let type, let ctx):
            context = ctx
            message = "expected \(type)"
        case .valueNotFound(let type, let ctx):
            context = ctx
            message = "missing \(type) value"
        case .keyNotFound(let key, let ctx):
            context = ctx
            message = "missing key \(key.stringValue.debugDescription)"
        case .dataCorrupted(let ctx):
            context = ctx
            message = ctx.debugDescription
        @unknown default:
            return RuleIssue(location: "file", message: error.localizedDescription)
        }
        if case .dataCorrupted = error, context.codingPath.last?.stringValue == "level" {
            message = "unknown level (use red, yellow or normal)"
        }
        let path: String = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        let location: String = path.hasPrefix(".") ? String(path.dropFirst()) : (path.isEmpty ? "file" : path)
        return RuleIssue(location: location, message: message)
    }
}

/// Validates a decoded rule set and compiles it, collecting every problem instead of stopping at the first.
struct RuleCompiler {
    let check: RuleCheck
    private(set) var issues: [RuleIssue] = []

    /// Records a problem.
    private mutating func report(_ location: String, _ message: String) {
        issues.append(RuleIssue(location: location, message: message))
    }

    /// Whether an id has the `group.name` shape: lowercase letters, digits and dashes, parts joined by dots.
    static func isValidID(_ id: String) -> Bool {
        let parts: [Substring] = id.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            guard let first = part.first, first != "-" else { return false }
            return part.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        }
    }

    /// Checks the fields every rule has: id shape, level and description.
    private mutating func checkCommon(id: String, level: Level, description: String, at location: String) {
        if !RuleCompiler.isValidID(id) {
            report(location, "invalid id \(id.debugDescription) (lowercase words joined by dots, like git.push)")
        }
        if level == .orange {
            report(location, "orange is not a rule level: it comes from \"always allow\" on red commands")
        }
        if description.trimmingCharacters(in: .whitespaces).isEmpty {
            report(location, "missing description")
        }
    }

    /// Compiles the simple rules; rules with a problem are reported and left out.
    /// Compiles simple rules; `builtIn` is for `Data/locked-rules.json`, the only rules that may be locked.
    mutating func compileSimpleRules(_ rules: [SimpleRule], builtIn: Bool = false) -> [CompiledSimpleRule] {
        var compiled: [CompiledSimpleRule] = []
        for (index, rule) in rules.enumerated() {
            let location: String = "\(builtIn ? "locked_rules" : "simple_rules")[\(index)] (\(rule.id))"
            let before: Int = issues.count
            checkCommon(id: rule.id, level: rule.level, description: rule.description, at: location)
            if rule.id.hasPrefix("smart.") {
                report(location, "the smart. prefix is reserved for smart rules")
            }
            if builtIn {
                if rule.locked != true || rule.level != .red || rule.warning == nil {
                    report(location, "a built-in rule must be locked, red and have a warning")
                }
            } else {
                if rule.id.hasPrefix("locked.") { report(location, "the locked. prefix is reserved for Tocsin's built-in rules") }
                if rule.locked != nil || rule.warning != nil { report(location, "only Tocsin's built-in rules can be locked") }
            }
            var pattern: CommandPattern?
            do {
                pattern = try CommandPattern(rule.pattern)
            } catch {
                report(location + ".pattern", error.message)
            }
            let anyArgument: [ArgumentMatcher] = compileMatchers(rule.anyArgument, at: location + ".any_argument")
            let everyArgument: [ArgumentMatcher] = compileMatchers(rule.everyArgument, at: location + ".every_argument")
            if issues.count == before, let pattern {
                compiled.append(CompiledSimpleRule(rule: rule, pattern: pattern, anyArgument: anyArgument, everyArgument: everyArgument))
            }
        }
        return compiled
    }

    /// Compiles an optional list of argument conditions; an empty list is an error since it would never match.
    private mutating func compileMatchers(_ values: [String]?, at location: String) -> [ArgumentMatcher] {
        guard let values else { return [] }
        if values.isEmpty { report(location, "must not be empty (remove the key instead)") }
        var matchers: [ArgumentMatcher] = []
        for (index, value) in values.enumerated() {
            if !value.hasPrefix(ArgumentMatcher.regexPrefix), value.contains("|") {
                report("\(location)[\(index)]", "| does not separate alternatives here: use one entry per alternative")
                continue
            }
            do {
                matchers.append(try ArgumentMatcher.parse(value, checkingSyntax: check == .full))
            } catch {
                report("\(location)[\(index)]", error.message)
            }
        }
        return matchers
    }

    /// Checks the smart rules against the catalog and compiles their pattern parameters.
    mutating func compileSmartRules(_ rules: [SmartRule]) -> [String: [String: [CommandPattern]]] {
        var patterns: [String: [String: [CommandPattern]]] = [:]
        for (index, rule) in rules.enumerated() {
            let location: String = "smart_rules[\(index)] (\(rule.id))"
            checkCommon(id: rule.id, level: rule.level, description: rule.description, at: location)
            guard let definition = SmartRuleCatalog.definition(for: rule.id) else {
                report(location, "unknown smart rule (Tocsin has no code for it)")
                continue
            }
            if definition.locked, rule.locked == false {
                report(location, "this rule is locked and cannot be unlocked")
            }
            if definition.locked || rule.locked == true {
                if rule.level != .red { report(location, "a locked rule must stay red") }
                if !rule.isEnabled { report(location, "a locked rule cannot be disabled") }
            }
            for (name, values) in (rule.parameters ?? [:]).sorted(by: { $0.key < $1.key }) {
                let parameterLocation: String = "\(location).parameters.\(name)"
                guard let kind = definition.parameters[name] else {
                    report(parameterLocation, "unknown parameter")
                    continue
                }
                if values.isEmpty { report(parameterLocation, "must not be empty") }
                for (valueIndex, value) in values.enumerated() {
                    let valueLocation: String = "\(parameterLocation)[\(valueIndex)]"
                    switch kind {
                    case .commandNames:
                        if value.isEmpty || value.contains(where: \.isWhitespace) { report(valueLocation, "not a command name") }
                    case .values:
                        if value.trimmingCharacters(in: .whitespaces).isEmpty { report(valueLocation, "empty value") }
                    case .patterns:
                        do {
                            patterns[rule.id, default: [:]][name, default: []].append(try CommandPattern(value))
                        } catch {
                            report(valueLocation, error.message)
                        }
                    }
                }
            }
        }
        if !rules.contains(where: { $0.id == SmartRuleCatalog.toolProtection }) {
            report("smart_rules", "\(SmartRuleCatalog.toolProtection) is required")
        }
        return patterns
    }

    /// Reports ids used more than once, across simple and smart rules.
    mutating func checkUniqueIDs(_ ruleSet: RuleSet) {
        var seen: Set<String> = []
        for id in ruleSet.simpleRules.map(\.id) + ruleSet.smartRules.map(\.id) where !seen.insert(id).inserted {
            report("rules", "duplicate id \(id.debugDescription)")
        }
    }

    /// Parses a path list; entries with a problem are reported and left out.
    mutating func compilePaths(_ entries: [String], key: String) -> [PathPattern] {
        var patterns: [PathPattern] = []
        for (index, entry) in entries.enumerated() {
            do {
                patterns.append(try PathPattern(entry))
            } catch {
                report("\(key)[\(index)]", error.message)
            }
        }
        return patterns
    }

    /// Checks the version, the script inspection limits, the info arguments and the command syntax table.
    mutating func checkTopLevel(_ ruleSet: RuleSet) {
        if ruleSet.version != RuleSet.currentVersion {
            report("version", "unsupported version \(ruleSet.version) (expected \(RuleSet.currentVersion))")
        }
        for issue in ruleSet.scriptInspection?.issues() ?? [] {
            report("script_inspection.\(issue.key)", issue.message)
        }
        for (index, argument) in ruleSet.infoArguments.enumerated() where argument.isEmpty || argument.contains(where: \.isWhitespace) {
            report("info_arguments[\(index)]", "not a single argument")
        }
        for (name, syntax) in ruleSet.commands.sorted(by: { $0.key < $1.key }) {
            if name.isEmpty || name.contains(where: { $0.isWhitespace || $0 == "/" }) {
                report("commands", "invalid command name \(name.debugDescription)")
            }
            let location: String = "commands.\(name)"
            let optionLists: [(String, [String]?)] = [
                ("options_with_value", syntax.optionsWithValue), ("writes_with", syntax.writesWith),
                ("script_options", syntax.scriptOptions), ("overwrite_unless", syntax.overwriteUnless),
                ("exec_options", syntax.execOptions), ("prefix.inert_options", syntax.prefix?.inertOptions),
                ("search.pattern_options", syntax.search?.patternOptions),
            ]
            for (key, options) in optionLists {
                for (index, option) in (options ?? []).enumerated() where !CommandPattern.isOption(option) || option == "--" {
                    report("\(location).\(key)[\(index)]", "\(option.debugDescription) is not an option")
                }
            }
            for (key, specs) in [("writes", syntax.writes), ("overwrites", syntax.overwrites)] {
                for (index, spec) in (specs ?? []).enumerated() where !CommandSyntax.isValidTargetSpec(spec) {
                    report("\(location).\(key)[\(index)]", "unknown argument spec \(spec.debugDescription)")
                }
            }
            if let module = syntax.moduleOption, !CommandPattern.isOption(module) {
                report("\(location).module_option", "\(module.debugDescription) is not an option")
            }
            if let prefix = syntax.prefix {
                for mark in prefix.marks ?? [] where !PrefixSyntax.knownMarks.contains(mark) {
                    report("\(location).prefix.marks", "unknown mark \(mark.debugDescription) (sudo or background)")
                }
                if let skip = prefix.skipPositionals, skip < 0 {
                    report("\(location).prefix.skip_positionals", "must not be negative")
                }
            }
            if let search = syntax.search, !SearchSyntax.knownRoots.contains(search.roots) {
                report("\(location).search.roots", "unknown value \(search.roots.debugDescription) (positionals, after_pattern or before_expression)")
            }
        }
    }
}

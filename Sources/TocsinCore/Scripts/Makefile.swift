/// A Makefile read far enough to know what a target's recipes run: rules, variables, includes.
/// Conditionals are not evaluated, so both branches count, which is the cautious reading.
struct Makefile {
    /// A recipe line with where it was written; `file` is the makefile as shown in culprits.
    struct RecipeLine: Equatable {
        let file: String
        let line: Int
        let text: String
    }

    struct Rule {
        var prerequisites: [String] = []
        var recipe: [RecipeLine] = []
    }

    /// A rule whose target holds `%` (`%.o: %.c`).
    struct PatternRule {
        let target: String
        let prerequisites: [String]
        let recipe: [RecipeLine]
    }

    private(set) var variables: [String: String] = [:]
    /// Command-line values, which win over the file's.
    private let overrides: [String: String]
    private(set) var rules: [String: Rule] = [:]
    private(set) var patternRules: [PatternRule] = []
    private(set) var defaultGoal: String?
    /// Commands run while the file is read: `$(shell …)` in immediate assignments, and `!=`.
    private(set) var parseCommands: [RecipeLine] = []
    private let builtins: [String: String]

    /// Special targets that are settings, not goals.
    private static let specialTargets: Set<String> = [
        ".PHONY", ".SUFFIXES", ".DEFAULT", ".PRECIOUS", ".INTERMEDIATE", ".NOTINTERMEDIATE", ".SECONDARY", ".SECONDEXPANSION",
        ".DELETE_ON_ERROR", ".IGNORE", ".LOW_RESOLUTION_TIME", ".SILENT", ".EXPORT_ALL_VARIABLES", ".NOTPARALLEL", ".ONESHELL", ".POSIX",
    ]
    private static let conditionals: Set<String> = ["ifeq", "ifneq", "ifdef", "ifndef", "else", "endif"]
    /// Bounds on recursive variable expansion: nesting, and variable references per expansion, so that a hostile
    /// makefile (`A = $(B)$(B)`, `B = $(C)$(C)`, …) cannot make the hook spin.
    private static let maxExpansionDepth: Int = 10
    private static let maxReferences: Int = 5_000

    /// `directory` is where make runs, for `$(CURDIR)`.
    init(overrides: [String: String], directory: String) {
        self.overrides = overrides
        builtins = ["MAKE": "make", "RM": "rm -f", "CC": "cc", "CXX": "c++", "AR": "ar", "LD": "ld", "CPP": "cc -E", "INSTALL": "install",
                    "SHELL": "/bin/sh", "MAKEFLAGS": "", "MFLAGS": "", "CURDIR": directory]
    }

    /// Reads one makefile. `include` lines call `load` with the expanded file name; it returns the included text and how
    /// to show it, or nil (missing, or too deep).
    mutating func read(_ text: String, file: String, load: (String) -> (text: String, file: String)?) {
        let lines: [Substring] = text.split(separator: "\n", omittingEmptySubsequences: false)
        var targets: [String]? = nil
        var startedRecipe: Bool = false
        var index: Int = 0
        while index < lines.count {
            let number: Int = index + 1
            var line: Substring = lines[index]
            if line.hasSuffix("\r") { line = line.dropLast() }
            index += 1
            if line.hasPrefix("\t"), let current = targets {
                var recipe: String = String(line.dropFirst())
                while recipe.hasSuffix("\\"), index < lines.count {
                    let next: Substring = lines[index]
                    recipe += "\n" + (next.hasPrefix("\t") ? next.dropFirst() : next)
                    index += 1
                }
                if !startedRecipe {
                    for target in current { rules[target, default: Rule()].recipe = [] }
                    startedRecipe = true
                }
                let entry: RecipeLine = RecipeLine(file: file, line: number, text: recipe)
                for target in current { rules[target, default: Rule()].recipe.append(entry) }
                continue
            }
            var logical: String = String(line)
            while logical.hasSuffix("\\"), index < lines.count {
                logical = String(logical.dropLast()) + " " + lines[index].trimmingCharacters(in: .whitespaces)
                index += 1
            }
            let content: String = Makefile.stripComment(logical).trimmingCharacters(in: .whitespaces)
            if content.isEmpty { continue }
            var words: [Substring] = content.split(whereSeparator: { $0 == " " || $0 == "\t" })
            let first: String = String(words[0])
            if Makefile.conditionals.contains(first) { continue }
            if first == "define" {
                let name: String = words.count > 1 ? String(words[1]) : ""
                var body: [Substring] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces) != "endef" {
                    body.append(lines[index])
                    index += 1
                }
                index += 1
                if !name.isEmpty { variables[name] = body.joined(separator: "\n") }
                targets = nil
                continue
            }
            if ["include", "-include", "sinclude"].contains(first) {
                targets = nil
                for name in expand(words.dropFirst().joined(separator: " "), depth: 0).split(separator: " ") {
                    if let included = load(String(name)) { read(included.text, file: included.file, load: { _ in nil }) }
                }
                continue
            }
            if first == "vpath" { continue }
            var statement: String = content
            while ["export", "unexport", "override", "private"].contains(first), words.count > 1 {
                statement = words.dropFirst().joined(separator: " ")
                words = statement.split(whereSeparator: { $0 == " " || $0 == "\t" })
                if !["export", "unexport", "override", "private"].contains(String(words[0])) { break }
            }
            if ["export", "unexport"].contains(first), !statement.contains("=") { continue }
            if assign(statement, file: file, line: number) {
                targets = nil
                continue
            }
            targets = rule(statement, file: file, line: number)
            startedRecipe = false
            if let current = targets, let inline = Makefile.inlineRecipe(statement) {
                for target in current { rules[target, default: Rule()].recipe = [RecipeLine(file: file, line: number, text: inline)] }
                startedRecipe = true
            }
        }
    }

    /// Text before a `#` that is not escaped.
    private static func stripComment(_ line: String) -> String {
        var previous: Character? = nil
        for (offset, c) in line.enumerated() {
            if c == "#", previous != "\\" { return String(line.prefix(offset)) }
            previous = c
        }
        return line
    }

    /// The first `:` or `=` outside `$( )`, with its position.
    private static func firstOperator(_ text: String) -> String.Index? {
        var depth: Int = 0
        var index: String.Index = text.startIndex
        while index < text.endIndex {
            let c: Character = text[index]
            if c == "(" || c == "{" { depth += 1 }
            if c == ")" || c == "}" { depth = max(0, depth - 1) }
            if depth == 0, c == ":" || c == "=" { return index }
            index = text.index(after: index)
        }
        return nil
    }

    /// Reads `NAME = value` and its variants; false when the line is not an assignment.
    private mutating func assign(_ statement: String, file: String, line: Int) -> Bool {
        guard let op = Makefile.firstOperator(statement) else { return false }
        var nameEnd: String.Index = op
        var kind: String = "="
        if statement[op] == ":" {
            let rest: Substring = statement[op...]
            guard let assignment = [":::=", "::=", ":="].first(where: { rest.hasPrefix($0) }) else { return false }
            kind = assignment
        } else if op > statement.startIndex {
            let before: Character = statement[statement.index(before: op)]
            if "?+!".contains(before) {
                nameEnd = statement.index(before: op)
                kind = String(before) + "="
            }
        }
        let name: String = statement[..<nameEnd].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains(" ") else { return false }
        let valueStart: String.Index = statement.index(op, offsetBy: kind.hasPrefix(":") ? kind.count : 1)
        let value: String = statement[valueStart...].trimmingCharacters(in: .whitespaces)
        switch kind {
        case "?=":
            if variables[name] == nil { variables[name] = value }
        case "+=":
            variables[name] = variables[name].map { $0 + " " + value } ?? value
        case "!=":
            parseCommands.append(RecipeLine(file: file, line: line, text: expand(value, depth: 0)))
            variables[name] = "$(shell " + value + ")"
        case ":=", "::=", ":::=":
            let expanded: String = expand(value, depth: 0)
            if value.contains("$(shell") || value.contains("${shell") {
                // `echo` keeps the substitutions, which are what runs, without a command of its own
                parseCommands.append(RecipeLine(file: file, line: line, text: "echo " + expanded))
            }
            // Keep `$$` for later: the stored value is expanded again where it is used
            variables[name] = expanded.replacingOccurrences(of: "$", with: "$$")
        default:
            variables[name] = value
        }
        return true
    }

    /// Reads a rule line; returns its targets, or nil when the line starts no recipe.
    private mutating func rule(_ statement: String, file: String, line: Int) -> [String]? {
        guard let colon = Makefile.firstOperator(statement), statement[colon] == ":" else { return nil }
        let names: [String] = expand(String(statement[..<colon]), depth: 0).split(separator: " ").map(String.init)
        var rest: Substring = statement[statement.index(after: colon)...]
        if rest.hasPrefix(":") { rest = rest.dropFirst() }
        if let semicolon = rest.firstIndex(of: ";") { rest = rest[..<semicolon] }
        // `target: VAR = value` sets a variable for the target
        if rest.contains("=") { return nil }
        let prerequisites: [String] = expand(String(rest), depth: 0).split(separator: " ").map(String.init).filter { $0 != "|" }
        var goals: [String] = []
        for name in names where !Makefile.specialTargets.contains(name) {
            if name.contains("%") {
                patternRules.append(PatternRule(target: name, prerequisites: prerequisites, recipe: []))
                goals.append(name)
                continue
            }
            rules[name, default: Rule()].prerequisites += prerequisites
            if defaultGoal == nil, !name.hasPrefix(".") || name.contains("/") { defaultGoal = name }
            goals.append(name)
        }
        return goals.isEmpty ? nil : goals
    }

    /// The recipe after `;` on a rule line.
    private static func inlineRecipe(_ statement: String) -> String? {
        guard let colon = firstOperator(statement), statement[colon] == ":",
              let semicolon = statement[colon...].firstIndex(of: ";") else { return nil }
        let recipe: String = statement[statement.index(after: semicolon)...].trimmingCharacters(in: .whitespaces)
        return recipe.isEmpty ? nil : recipe
    }

    /// The rule for a target, from an explicit rule or a matching pattern rule, with the pattern's stem.
    func rule(for target: String) -> (Rule, stem: String?)? {
        if let rule = rules[target], !rule.recipe.isEmpty || !rule.prerequisites.isEmpty {
            if rule.recipe.isEmpty, let pattern = patternRule(for: target) {
                return (Rule(prerequisites: rule.prerequisites + pattern.0.prerequisites, recipe: pattern.0.recipe), pattern.stem)
            }
            return (rule, nil)
        }
        return patternRule(for: target).map { ($0.0, $0.stem) }
    }

    private func patternRule(for target: String) -> (Rule, stem: String)? {
        for pattern in patternRules.reversed() where !pattern.recipe.isEmpty {
            guard let percent = pattern.target.firstIndex(of: "%") else { continue }
            let prefix: Substring = pattern.target[..<percent]
            let suffix: Substring = pattern.target[pattern.target.index(after: percent)...]
            guard target.count >= prefix.count + suffix.count, target.hasPrefix(prefix), target.hasSuffix(suffix) else { continue }
            let stem: String = String(target.dropFirst(prefix.count).dropLast(suffix.count))
            let prerequisites: [String] = pattern.prerequisites.map { $0.replacingOccurrences(of: "%", with: stem) }
            return (Rule(prerequisites: prerequisites, recipe: pattern.recipe), stem)
        }
        return nil
    }

    /// Attaches recipe lines to the pattern rules read so far; called once reading is over.
    mutating func finishPatterns() {
        patternRules = patternRules.map { pattern in
            PatternRule(target: pattern.target, prerequisites: pattern.prerequisites, recipe: rules[pattern.target]?.recipe ?? [])
        }
        for pattern in patternRules { rules[pattern.target] = nil }
    }

    /// Expands variables and functions as make would before handing a recipe line to the shell.
    /// `$(shell cmd)` becomes the substitution `$(cmd)`; other functions and unknown values become runtime values.
    func expand(_ text: String, automatic: [String: String] = [:], depth: Int) -> String {
        var budget: Int = Makefile.maxReferences
        return expand(text, automatic: automatic, depth: depth, budget: &budget)
    }

    private func expand(_ text: String, automatic: [String: String], depth: Int, budget: inout Int) -> String {
        guard depth < Makefile.maxExpansionDepth, budget > 0 else { return CallExtractor.dynamicWord }
        var result: String = ""
        var index: String.Index = text.startIndex
        while index < text.endIndex {
            let c: Character = text[index]
            index = text.index(after: index)
            guard c == "$", index < text.endIndex else {
                result.append(c)
                continue
            }
            let next: Character = text[index]
            index = text.index(after: index)
            if next == "$" {
                result.append("$")
                continue
            }
            guard next == "(" || next == "{" else {
                result += value(of: String(next), automatic: automatic, depth: depth, budget: &budget)
                continue
            }
            let close: Character = next == "(" ? ")" : "}"
            var nesting: Int = 1
            let start: String.Index = index
            while index < text.endIndex {
                if text[index] == next { nesting += 1 }
                if text[index] == close {
                    nesting -= 1
                    if nesting == 0 { break }
                }
                index = text.index(after: index)
            }
            let inner: String = String(text[start..<index])
            if index < text.endIndex { index = text.index(after: index) }
            result += reference(inner, automatic: automatic, depth: depth, budget: &budget)
        }
        return result
    }

    /// The value of `$(inner)`: a function call or a variable.
    private func reference(_ inner: String, automatic: [String: String], depth: Int, budget: inout Int) -> String {
        if let space = inner.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            let function: String = String(inner[..<space])
            if function == "shell" {
                return "$(" + expand(String(inner[inner.index(after: space)...]), automatic: automatic, depth: depth + 1, budget: &budget) + ")"
            }
            return CallExtractor.dynamicWord
        }
        // Substitution references (`$(SRC:.c=.o)`) and computed names are runtime values
        if inner.contains(":") || inner.contains("$") { return CallExtractor.dynamicWord }
        return value(of: inner, automatic: automatic, depth: depth, budget: &budget)
    }

    private func value(of name: String, automatic: [String: String], depth: Int, budget: inout Int) -> String {
        budget -= 1
        guard budget > 0 else { return CallExtractor.dynamicWord }
        if let value = automatic[name] { return value }
        if ["@", "<", "^", "+", "*", "?", "|"].contains(name.first.map(String.init) ?? "") { return CallExtractor.dynamicWord }
        if let value = overrides[name] ?? variables[name] { return expand(value, automatic: automatic, depth: depth + 1, budget: &budget) }
        if let value = builtins[name] { return value }
        // Probably from the environment, as in `$(HOME)`: the shell engine reads it as a variable
        return "${" + name + "}"
    }
}

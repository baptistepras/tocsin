/// A justfile read far enough to know what a recipe runs: recipes, their parameters and dependencies, variables.
struct Justfile {
    struct Parameter {
        let name: String
        /// `+name` or `*name`: takes every remaining argument.
        let isVariadic: Bool
        /// A literal default value.
        let defaultValue: String?
    }

    struct Line {
        let line: Int
        let text: String
    }

    struct Recipe {
        let name: String
        let line: Int
        /// The imported file it comes from, as shown in culprits; nil for the main justfile.
        var file: String? = nil
        var parameters: [Parameter] = []
        var dependencies: [String] = []
        var body: [Line] = []
    }

    private(set) var recipes: [String: Recipe] = [:]
    private(set) var defaultRecipe: String?
    /// Literal values; nil for a value only known at runtime.
    private(set) var variables: [String: String?] = [:]
    private(set) var aliases: [String: String] = [:]
    /// Backtick commands, run when the justfile is loaded.
    private(set) var commands: [Line] = []
    /// Files named by `import`, with their line.
    private(set) var imports: [Line] = []

    /// Reads a justfile. `overrides` are `name=value` arguments given on the command line.
    init(_ text: String, overrides: [(String, String)]) {
        let lines: [Substring] = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.hasSuffix("\r") ? $0.dropLast() : $0 }
        var index: Int = 0
        var markedDefault: Bool = false
        while index < lines.count {
            let number: Int = index + 1
            let line: Substring = lines[index]
            index += 1
            let content: String = line.trimmingCharacters(in: .whitespaces)
            if content.isEmpty || content.hasPrefix("#") || line.first == " " || line.first == "\t" { continue }
            if content.hasPrefix("[") {
                if content.contains("default") { markedDefault = true }
                continue
            }
            let words: [Substring] = content.split(whereSeparator: { $0 == " " || $0 == "\t" })
            switch String(words[0]) {
            case "set", "mod", "mod?", "unexport":
                continue
            case "import", "import?":
                if let path = Justfile.literal(words.dropFirst().joined(separator: " ")) { imports.append(Line(line: number, text: path)) }
                continue
            case "alias":
                if words.count >= 4, words[2] == ":=" { aliases[String(words[1])] = String(words[3]) }
                continue
            default:
                break
            }
            let statement: String = words[0] == "export" ? words.dropFirst().joined(separator: " ") : content
            if let assignment = statement.range(of: ":="), Justfile.isIdentifier(statement[..<assignment.lowerBound].trimmingCharacters(in: .whitespaces)) {
                let name: String = statement[..<assignment.lowerBound].trimmingCharacters(in: .whitespaces)
                let value: String = statement[assignment.upperBound...].trimmingCharacters(in: .whitespaces)
                variables[name] = evaluate(value, line: number)
                continue
            }
            guard var recipe = Justfile.header(content, line: number) else { continue }
            var body: [Line] = []
            while index < lines.count {
                let next: Substring = lines[index]
                if next.first == " " || next.first == "\t" {
                    body.append(Line(line: index + 1, text: String(next)))
                } else if next.trimmingCharacters(in: .whitespaces).isEmpty {
                    // A blank line belongs to the body when the body goes on after it
                    let rest: ArraySlice<Substring> = lines[(index + 1)...].drop { $0.trimmingCharacters(in: .whitespaces).isEmpty }
                    guard let following = rest.first, following.first == " " || following.first == "\t" else { break }
                    body.append(Line(line: index + 1, text: ""))
                } else {
                    break
                }
                index += 1
            }
            let indent: Int = body.first { !$0.text.isEmpty }.map { $0.text.prefix { $0 == " " || $0 == "\t" }.count } ?? 0
            recipe.body = body.map { Line(line: $0.line, text: String($0.text.dropFirst(min(indent, $0.text.prefix { $0 == " " || $0 == "\t" }.count)))) }
            if recipes[recipe.name] == nil {
                recipes[recipe.name] = recipe
                if defaultRecipe == nil || markedDefault { defaultRecipe = recipe.name }
            }
            markedDefault = false
        }
        for (name, value) in overrides { variables[name] = value }
    }

    /// Adds an imported justfile's recipes and variables, without replacing the main file's.
    mutating func merge(_ other: Justfile, file: String) {
        for (name, recipe) in other.recipes where recipes[name] == nil {
            var imported: Recipe = recipe
            imported.file = file
            recipes[name] = imported
        }
        for (name, value) in other.variables where variables[name] == nil { variables[name] = value }
        for (name, target) in other.aliases where aliases[name] == nil { aliases[name] = target }
        commands += other.commands
    }

    /// The recipe a name or alias stands for.
    func recipe(named name: String) -> Recipe? {
        recipes[name] ?? aliases[name].flatMap { recipes[$0] }
    }

    private static func isIdentifier(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, first.isIdentifierStart else { return false }
        return text.unicodeScalars.allSatisfy { $0.isIdentifierCharacter || $0 == "-" }
    }

    /// The text of a lone string literal.
    static func literal(_ text: String) -> String? {
        let value: String = text.trimmingCharacters(in: .whitespaces)
        for quote in ["\"\"\"", "'''", "\"", "'"] where value.count >= 2 * quote.count && value.hasPrefix(quote) && value.hasSuffix(quote) {
            let inner: String = String(value.dropFirst(quote.count).dropLast(quote.count))
            if inner.contains(quote.prefix(1)) { return nil }
            guard quote.hasPrefix("\"") else { return inner }
            return inner.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        }
        return nil
    }

    /// A variable's value when it is a literal; backticks are recorded as commands.
    private mutating func evaluate(_ value: String, line: Int) -> String? {
        if value.hasPrefix("`"), value.hasSuffix("`"), value.count >= 2 {
            let triple: Bool = value.hasPrefix("```") && value.count >= 6
            let command: String = String(value.dropFirst(triple ? 3 : 1).dropLast(triple ? 3 : 1))
            commands.append(Line(line: line, text: command))
            return nil
        }
        return Justfile.literal(value)
    }

    /// A recipe header: `@name param='x' +rest: dependency (other "arg") && after`.
    private static func header(_ content: String, line: Int) -> Recipe? {
        var text: Substring = Substring(content)
        if text.hasPrefix("@") { text = text.dropFirst() }
        let name: Substring = text.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        guard let first = name.first, first.isLetter || first == "_" else { return nil }
        var rest: Substring = text.dropFirst(name.count)
        // The colon that ends the parameters, outside quotes
        var quote: Character? = nil
        var colon: Substring.Index? = nil
        var index: Substring.Index = rest.startIndex
        while index < rest.endIndex {
            let c: Character = rest[index]
            if let open = quote {
                if c == open { quote = nil }
            } else if c == "\"" || c == "'" || c == "`" {
                quote = c
            } else if c == ":" {
                let after: Substring.Index = rest.index(after: index)
                if after < rest.endIndex, rest[after] == "=" { return nil }
                colon = index
                break
            }
            index = rest.index(after: index)
        }
        guard let colon else { return nil }
        var recipe: Recipe = Recipe(name: String(name), line: line)
        for token in Justfile.tokens(rest[..<colon]) {
            var parameter: Substring = Substring(token)
            let variadic: Bool = parameter.hasPrefix("+") || parameter.hasPrefix("*")
            if variadic { parameter = parameter.dropFirst() }
            if parameter.hasPrefix("$") { parameter = parameter.dropFirst() }
            let parts: [Substring] = parameter.split(separator: "=", maxSplits: 1)
            guard let parameterName = parts.first, !parameterName.isEmpty else { continue }
            recipe.parameters.append(Parameter(name: String(parameterName), isVariadic: variadic,
                                               defaultValue: parts.count > 1 ? literal(String(parts[1])) : nil))
        }
        rest = rest[rest.index(after: colon)...]
        var depth: Int = 0
        for token in Justfile.tokens(rest) {
            if token == "&&" { continue }
            if token.hasPrefix("(") {
                if depth == 0 { recipe.dependencies.append(String(token.dropFirst())) }
                depth += token.filter { $0 == "(" }.count - token.filter { $0 == ")" }.count
                continue
            }
            if depth > 0 {
                depth -= token.filter { $0 == ")" }.count - token.filter { $0 == "(" }.count
                continue
            }
            if isIdentifier(token) { recipe.dependencies.append(token) }
        }
        return recipe
    }

    /// Words separated by spaces, keeping quoted text together.
    private static func tokens(_ text: Substring) -> [String] {
        var result: [String] = []
        var current: String = ""
        var quote: Character? = nil
        for c in text {
            if let open = quote {
                current.append(c)
                if c == open { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
                current.append(c)
            } else if c == " " || c == "\t" {
                if !current.isEmpty { result.append(current) }
                current = ""
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// A recipe line with `{{…}}` replaced: literal variables and arguments by their value, anything else by a runtime value.
    func interpolate(_ text: String, values: [String: String?]) -> String {
        var result: String = ""
        var rest: Substring = Substring(text)
        while let open = rest.range(of: "{{") {
            result += rest[..<open.lowerBound]
            rest = rest[open.upperBound...]
            if rest.hasPrefix("{{") {
                result += "{{"
                rest = rest.dropFirst(2)
                continue
            }
            guard let close = rest.range(of: "}}") else {
                result += "{{"
                break
            }
            let expression: String = rest[..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            rest = rest[close.upperBound...]
            let known: String?? = values[expression] ?? variables[expression]
            result += (known ?? nil) ?? (Justfile.literal(expression) ?? CallExtractor.dynamicWord)
        }
        return result + rest
    }
}

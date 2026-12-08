/// Parses shell command lines into the simple commands they run.
public enum ShellParser {
    /// Parses a command line. It never fails: problems make the result low confidence instead.
    public static func parse(_ source: String) -> ParsedCommandLine {
        var engine: ParserEngine = ParserEngine(source: source, depth: 0, nesting: 0)
        engine.run()
        return ParsedCommandLine(commands: engine.commands, issues: engine.issues)
    }

    /// Splits a command line into bare tokens, ignoring all syntax. Used as a fallback when parsing is unsure.
    public static func scanTokens(_ source: String) -> [String] {
        let separators: Set<Unicode.Scalar> = [" ", "\t", "\n", "\r", ";", "&", "|", "(", ")", "<", ">",
                                               "'", "\"", "`", "$", "{", "}", "\\"]
        var tokens: [String] = []
        var current: String.UnicodeScalarView = String.UnicodeScalarView()
        for c in source.unicodeScalars {
            if separators.contains(c) {
                if !current.isEmpty { tokens.append(String(current)) }
                current = String.UnicodeScalarView()
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty { tokens.append(String(current)) }
        return tokens
    }

    /// Returns the shell code a command runs from a string: `bash -c '…'` (and sh, zsh, dash, ksh) or `eval …`.
    /// The words must start at the command name, after any prefix such as `sudo` has been removed.
    public static func embeddedScript(in words: ArraySlice<ShellWord>) -> EmbeddedScript? {
        guard let first: ShellWord = words.first else { return nil }
        let name: String = String(first.text.split(separator: "/").last ?? "")
        let arguments: ArraySlice<ShellWord> = words.dropFirst()

        if name == "eval" {
            guard !arguments.isEmpty else { return nil }
            return EmbeddedScript(source: arguments.map(\.text).joined(separator: " "),
                                  isLiteral: arguments.allSatisfy(\.isLiteral))
        }
        guard ["sh", "bash", "zsh", "dash", "ksh"].contains(name) else { return nil }

        // Options come first; -c may be grouped with others, as in -lc or -ec
        var wantsCommand: Bool = false
        var index: Int = arguments.startIndex
        while index < arguments.endIndex {
            let option: String = arguments[index].text
            if option == "--" {
                index += 1
                break
            }
            if option == "-o" || option == "+o" || option == "-O" || option == "+O" {
                index += 2  // takes a value
                continue
            }
            if option.hasPrefix("--") {
                index += 1
                continue
            }
            if option.count > 1, option.hasPrefix("-") || option.hasPrefix("+") {
                if option.hasPrefix("-") && option.dropFirst().contains("c") { wantsCommand = true }
                index += 1
                continue
            }
            break
        }
        guard wantsCommand, index < arguments.endIndex else { return nil }
        let script: ShellWord = arguments[index]
        return EmbeddedScript(source: script.text, isLiteral: script.isLiteral)
    }
}

/// Recursive-descent parser over lexer tokens. Compound commands (groups, if, loops, case, functions)
/// are flattened: what matters for classification is every simple command they contain.
struct ParserEngine {
    private let tokens: [ShellToken]
    private var pos: Int = 0
    private let depth: Int
    private var nesting: Int = 0
    private(set) var commands: [SimpleCommand] = []
    private(set) var issues: [String]
    private(set) var nextPipeline: Int = 0
    /// Line where each token starts.
    private let tokenLines: [Int]

    private static let maxSubstitutionDepth: Int = 12
    private static let maxNesting: Int = 32  // keeps recursion well within a 512 KB thread stack
    private static let misplacedKeywords: Set<String> = ["then", "elif", "else", "fi", "do", "done", "esac", "}"]

    /// Lexes the source; `depth` counts how many substitutions deep it sits, `nesting` how many recursion levels are already in use.
    init(source: String, depth: Int, nesting: Int) {
        var lexer: ShellLexer = ShellLexer(source)
        let result: (tokens: [ShellToken], lines: [Int], issues: [String]) = lexer.tokenize()
        tokens = result.tokens
        tokenLines = result.lines
        issues = result.issues
        self.depth = depth
        self.nesting = nesting
    }

    /// Parses every token.
    mutating func run() {
        parseList(until: [])
    }

    /// Parses commands separated by `;`, `&` or newlines, until a terminator keyword or operator.
    private mutating func parseList(until terminators: Set<String>) {
        while true {
            skipSeparators()
            guard let token: ShellToken = peek, !isTerminator(token, terminators) else { return }
            let before: Int = pos
            let start: Int = commands.count
            parseAndOr()
            if isOp("&") {
                for k in start..<commands.count { commands[k].isBackground = true }
                pos += 1
            } else if isOp(";") || isNewline {
                pos += 1
            }
            if pos == before {
                issues.append("unexpected token")
                pos += 1
            }
        }
    }

    /// Parses pipelines joined with `&&` or `||`.
    private mutating func parseAndOr() {
        parsePipeline()
        while isOp("&&") || isOp("||") {
            pos += 1
            skipNewlines()
            parsePipeline()
        }
    }

    /// Parses commands joined with `|` or `|&`, and records their place in the pipeline.
    private mutating func parsePipeline() {
        if keyword(peek) == "!" { pos += 1 }
        var elements: [Range<Int>] = []
        while true {
            let start: Int = commands.count
            parseCommand()
            elements.append(start..<commands.count)
            guard isOp("|") || isOp("|&") else { break }
            pos += 1
            skipNewlines()
            if peek == nil {
                issues.append("pipe without a command")
                break
            }
        }
        guard elements.count > 1 else { return }
        let id: Int = newPipeline()
        for (index, range) in elements.enumerated() {
            for k in range where !commands[k].isSubstitution && commands[k].pipelineCount == 1 {
                commands[k].pipeline = id
                commands[k].pipelineIndex = index
                commands[k].pipelineCount = elements.count
            }
        }
    }

    /// Parses one command: simple, grouped, or a compound keyword construct.
    private mutating func parseCommand() {
        guard let token: ShellToken = peek else { return }
        nesting += 1
        defer { nesting -= 1 }
        if nesting > ParserEngine.maxNesting {
            issues.append("nesting too deep")
            pos = tokens.count
            return
        }

        switch token {
        case .op("("):
            pos += 1
            parseList(until: [")"])
            expectOp(")")
            parseTrailingRedirections()
        case .op(let op):
            issues.append("unexpected '\(op)'")
            pos += 1
        case .newline:
            return
        case .redirection:
            parseSimpleCommand()
        case .word:
            switch keyword(token) ?? "" {
            case "{":
                pos += 1
                parseList(until: ["}"])
                expectKeyword("}")
                parseTrailingRedirections()
            case "if":
                parseIf()
            case "while", "until":
                pos += 1
                parseList(until: ["do"])
                parseDoBlock()
            case "for", "select":
                parseFor()
            case "case":
                parseCase()
            case "function":
                parseFunctionKeyword()
            case "[[":
                parseDoubleBracket()
            case let word where ParserEngine.misplacedKeywords.contains(word):
                issues.append("unexpected '\(word)'")
                pos += 1
            default:
                if isFunctionDefinition {
                    pos += 3
                    skipNewlines()
                    parseCommand()
                } else {
                    parseSimpleCommand()
                }
            }
        }
    }

    /// Parses `if … then … [elif … then …] [else …] fi`.
    private mutating func parseIf() {
        pos += 1
        parseList(until: ["then"])
        expectKeyword("then")
        parseList(until: ["elif", "else", "fi"])
        while keyword(peek) == "elif" {
            pos += 1
            parseList(until: ["then"])
            expectKeyword("then")
            parseList(until: ["elif", "else", "fi"])
        }
        if keyword(peek) == "else" {
            pos += 1
            parseList(until: ["fi"])
        }
        expectKeyword("fi")
        parseTrailingRedirections()
    }

    /// Parses `do … done` and the redirections after it.
    private mutating func parseDoBlock() {
        expectKeyword("do")
        parseList(until: ["done"])
        expectKeyword("done")
        parseTrailingRedirections()
    }

    /// Parses `for name [in words]; do … done` (or select). The header becomes a command so its substitutions are seen.
    private mutating func parseFor() {
        let start: Int = pos
        var header: [ShellWord] = []
        while case .word(let word)? = peek {
            if !header.isEmpty && keyword(peek) == "do" { break }
            header.append(word)
            pos += 1
        }
        makeCommand(words: header, start: start)
        skipSeparators()
        parseDoBlock()
    }

    /// Parses `case word in pattern) … ;; esac`.
    private mutating func parseCase() {
        let start: Int = pos
        var header: [ShellWord] = []
        if case .word(let word)? = peek {
            header.append(word)
            pos += 1
        }
        if case .word(let subject)? = peek {
            header.append(subject)
            pos += 1
        }
        makeCommand(words: header, start: start)
        skipNewlines()
        expectKeyword("in")

        while true {
            skipSeparators()
            guard let token: ShellToken = peek else {
                issues.append("unterminated case")
                return
            }
            if keyword(token) == "esac" {
                pos += 1
                break
            }
            let before: Int = pos
            if isOp("(") { pos += 1 }
            // Skip the pattern, up to its closing parenthesis
            while let item: ShellToken = peek {
                if case .op(")") = item {
                    pos += 1
                    break
                }
                if case .newline = item {
                    issues.append("bad case pattern")
                    break
                }
                pos += 1
            }
            parseList(until: [";;", ";&", ";;&", "esac"])
            if isOp(";;") || isOp(";&") || isOp(";;&") { pos += 1 }
            if pos == before { pos += 1 }
        }
        parseTrailingRedirections()
    }

    /// Parses `function name [()] body`.
    private mutating func parseFunctionKeyword() {
        pos += 1
        if case .word? = peek { pos += 1 }
        if isOp("("), pos + 1 < tokens.count, case .op(")") = tokens[pos + 1] { pos += 2 }
        skipNewlines()
        parseCommand()
    }

    /// Parses `[[ … ]]` as one command; its operators (`<`, `&&`, …) belong to the test, not to the shell.
    private mutating func parseDoubleBracket() {
        let start: Int = pos
        var words: [ShellWord] = []
        var closed: Bool = false
        scan: while let token: ShellToken = peek {
            switch token {
            case .word(let word):
                words.append(word)
                pos += 1
                if keyword(token) == "]]" {
                    closed = true
                    break scan
                }
            case .newline:
                break scan
            default:
                pos += 1
            }
        }
        if !closed { issues.append("unterminated [[") }
        makeCommand(words: words, start: start)
        parseTrailingRedirections()
    }

    /// Parses assignments, words and redirections up to the next operator.
    private mutating func parseSimpleCommand() {
        let start: Int = pos
        var assignments: [ShellWord] = []
        var words: [ShellWord] = []
        var redirections: [ShellRedirection] = []
        scan: while let token: ShellToken = peek {
            switch token {
            case .word(let word):
                if words.isEmpty && ParserEngine.isAssignment(word) {
                    assignments.append(word)
                } else {
                    words.append(word)
                }
                pos += 1
            case .redirection:
                redirections.append(parseRedirection())
            default:
                break scan
            }
        }
        makeCommand(assignments: assignments, words: words, redirections: redirections, start: start)
    }

    /// Parses one redirection and its target word.
    private mutating func parseRedirection() -> ShellRedirection {
        guard case .redirection(let descriptor, let op, let heredoc)? = peek else {
            return ShellRedirection(op: .output, target: nil)
        }
        pos += 1
        var target: ShellWord?
        if case .word(let word)? = peek {
            target = word
            pos += 1
        } else {
            issues.append("redirection without a target")
        }
        return ShellRedirection(fileDescriptor: descriptor, op: op, target: target, heredoc: heredoc)
    }

    /// Records redirections that follow a group or loop as a command without words, such as `done > log`.
    private mutating func parseTrailingRedirections() {
        let start: Int = pos
        var redirections: [ShellRedirection] = []
        while case .redirection? = peek {
            redirections.append(parseRedirection())
        }
        makeCommand(redirections: redirections, start: start)
    }

    /// Adds a command, after the commands its substitutions run.
    private mutating func makeCommand(assignments: [ShellWord] = [], words: [ShellWord] = [],
                                      redirections: [ShellRedirection] = [], start: Int) {
        guard !(assignments.isEmpty && words.isEmpty && redirections.isEmpty) else { return }
        let line: Int = start < tokenLines.count ? tokenLines[start] : (tokenLines.last ?? 1)
        var sources: [String] = []
        for word in assignments + words { sources += word.substitutions }
        for redirection in redirections {
            if let heredoc: Heredoc = redirection.heredoc {
                if heredoc.expands { sources += ShellLexer.substitutions(inExpandableText: heredoc.body) }
            } else if let target: ShellWord = redirection.target {
                sources += target.substitutions
            }
        }
        for source in sources { parseNested(source, line: line) }
        commands.append(SimpleCommand(assignments: assignments, words: words, redirections: redirections,
                                      pipeline: newPipeline(), line: line))
    }

    /// Parses the source of a substitution and adds its commands.
    private mutating func parseNested(_ source: String, line: Int) {
        guard depth < ParserEngine.maxSubstitutionDepth else {
            issues.append("substitutions nested too deep")
            return
        }
        var inner: ParserEngine = ParserEngine(source: source, depth: depth + 1, nesting: nesting + 1)
        inner.run()
        let base: Int = nextPipeline
        for var command in inner.commands {
            command.isSubstitution = true
            command.pipeline += base
            command.line = line
            commands.append(command)
        }
        nextPipeline += inner.nextPipeline
        issues += inner.issues
    }

    /// True for `NAME=value` and `NAME+=value`.
    static func isAssignment(_ word: ShellWord) -> Bool {
        guard case .literal(let head)? = word.parts.first else { return false }
        let scalars: [Unicode.Scalar] = Array(head.unicodeScalars)
        guard let equals: Int = scalars.firstIndex(of: "="), equals > 0 else { return false }
        var name: ArraySlice<Unicode.Scalar> = scalars[0..<equals]
        if name.last == "+" { name = name.dropLast() }
        guard let first: Unicode.Scalar = name.first, first.isIdentifierStart else { return false }
        return name.allSatisfy(\.isIdentifierCharacter)
    }

    private var peek: ShellToken? {
        pos < tokens.count ? tokens[pos] : nil
    }

    private var isNewline: Bool {
        if case .newline? = peek { return true }
        return false
    }

    /// True for `name ( )`, the start of a function definition.
    private var isFunctionDefinition: Bool {
        guard pos + 2 < tokens.count, keyword(tokens[pos]) != nil,
              case .op("(") = tokens[pos + 1], case .op(")") = tokens[pos + 2] else { return false }
        return true
    }

    /// True when the next token is the given operator.
    private func isOp(_ op: String) -> Bool {
        if case .op(let current)? = peek { return current == op }
        return false
    }

    /// The text of an unquoted, plain word, which may be a reserved word.
    private func keyword(_ token: ShellToken?) -> String? {
        guard case .word(let word)? = token, !word.hasQuoting, word.parts.count == 1,
              case .literal(let text) = word.parts[0] else { return nil }
        return text
    }

    /// True when the token ends the current list.
    private func isTerminator(_ token: ShellToken, _ terminators: Set<String>) -> Bool {
        if terminators.isEmpty { return false }
        switch token {
        case .op(let op): return terminators.contains(op)
        case .word: return keyword(token).map(terminators.contains) ?? false
        default: return false
        }
    }

    /// Consumes the keyword, or records that it is missing.
    private mutating func expectKeyword(_ expected: String) {
        if keyword(peek) == expected {
            pos += 1
        } else {
            issues.append("expected '\(expected)'")
        }
    }

    /// Consumes the operator, or records that it is missing.
    private mutating func expectOp(_ expected: String) {
        if isOp(expected) {
            pos += 1
        } else {
            issues.append("expected '\(expected)'")
        }
    }

    /// Skips newlines and `;`.
    private mutating func skipSeparators() {
        while isNewline || isOp(";") { pos += 1 }
    }

    /// Skips newlines.
    private mutating func skipNewlines() {
        while isNewline { pos += 1 }
    }

    /// Returns a fresh pipeline id.
    private mutating func newPipeline() -> Int {
        defer { nextPipeline += 1 }
        return nextPipeline
    }
}

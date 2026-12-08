/// Token produced by the shell lexer.
enum ShellToken: Equatable {
    case word(ShellWord)
    /// `&&`, `||`, `;`, `;;`, `;&`, `;;&`, `&`, `|`, `|&`, `(` or `)`.
    case op(String)
    /// The heredoc body is filled in once the lexer reaches the end of the line.
    case redirection(fileDescriptor: Int?, op: RedirectionOperator, heredoc: Heredoc?)
    case newline
}

/// Splits shell source into words, operators and redirections, following bash quoting rules.
/// It never throws: anything malformed is recorded as an issue and lexing goes on.
struct ShellLexer {
    private let s: [Unicode.Scalar]
    private var i: Int = 0
    private var tokens: [ShellToken] = []
    /// Scalar index where each token starts.
    private var offsets: [Int] = []
    private var issues: [String] = []
    private var pending: [PendingHeredoc] = []
    private var awaitingDelimiter: (token: Int, strip: Bool)?

    private struct PendingHeredoc {
        let token: Int
        let delimiter: String
        let strip: Bool
        let expands: Bool
    }

    /// Collects word parts while a word is read, merging adjacent text.
    private struct WordBuilder {
        var parts: [WordPart] = []
        var hasUnquotedGlob: Bool = false
        var hasLeadingTilde: Bool = false
        var hasQuoting: Bool = false

        /// Adds one unquoted character.
        mutating func appendLiteral(_ c: Unicode.Scalar) {
            if case .literal(var text)? = parts.last {
                text.unicodeScalars.append(c)
                parts[parts.count - 1] = .literal(text)
            } else {
                parts.append(.literal(String(c)))
            }
        }

        /// Adds quoted text.
        mutating func appendQuoted(_ value: String) {
            if case .quoted(let text)? = parts.last {
                parts[parts.count - 1] = .quoted(text + value)
            } else {
                parts.append(.quoted(value))
            }
        }

        /// Adds a dynamic part.
        mutating func append(_ part: WordPart) {
            parts.append(part)
        }

        /// Finishes the word, dropping empty text parts but keeping `""` as an empty word.
        func build(raw: String) -> ShellWord {
            var kept: [WordPart] = parts.filter { part in
                switch part {
                case .literal(let text), .quoted(let text): !text.isEmpty
                default: true
                }
            }
            if kept.isEmpty, hasQuoting { kept = [.quoted("")] }
            return ShellWord(parts: kept, raw: raw, hasUnquotedGlob: hasUnquotedGlob,
                             hasLeadingTilde: hasLeadingTilde, hasQuoting: hasQuoting)
        }
    }

    /// Prepares a lexer for the given source.
    init(_ source: String) {
        s = Array(source.unicodeScalars)
    }

    /// Tokenizes the whole source and returns the tokens, the line (from 1) where each starts, and any issues found.
    mutating func tokenize() -> (tokens: [ShellToken], lines: [Int], issues: [String]) {
        while i < s.count {
            let c: Unicode.Scalar = s[i]
            let start: Int = i
            defer { while offsets.count < tokens.count { offsets.append(start) } }
            switch c {
            case " ", "\t", "\r":
                i += 1
            case "\n":
                tokens.append(.newline)
                i += 1
                readHeredocBodies()
            case "\\" where at(i + 1) == "\n":
                i += 2  // line continuation
            case "#":
                while i < s.count && s[i] != "\n" { i += 1 }
            case "&":
                lexAmpersand()
            case "|":
                lexPipe()
            case ";":
                lexSemicolon()
            case "(":
                if at(i + 1) == "(" {
                    lexArithmeticCommand()
                } else {
                    tokens.append(.op("("))
                    i += 1
                }
            case ")":
                tokens.append(.op(")"))
                i += 1
            case "<", ">":
                if at(i + 1) == "(" { lexWord() } else { lexRedirection(fileDescriptor: nil) }
            default:
                if c.isASCIIDigit, let descriptor: Int = descriptorPrefix() {
                    lexRedirection(fileDescriptor: descriptor)
                } else {
                    lexWord()
                }
            }
        }
        if awaitingDelimiter != nil {
            issues.append("heredoc without a delimiter")
            awaitingDelimiter = nil
        }
        if !pending.isEmpty {
            issues.append("heredoc without a body")
            for heredoc in pending { setHeredoc(heredoc, body: "") }
            pending.removeAll()
        }
        return (tokens, lineNumbers(), issues)
    }

    /// The line of each token's start, counting newlines once through the source.
    private func lineNumbers() -> [Int] {
        var lines: [Int] = []
        lines.reserveCapacity(offsets.count)
        var line: Int = 1
        var index: Int = 0
        for offset in offsets {
            while index < offset && index < s.count {
                if s[index] == "\n" { line += 1 }
                index += 1
            }
            lines.append(line)
        }
        return lines
    }

    /// Finds the commands run by `$(…)`, backticks and `${…}` in text that the shell expands, such as an unquoted heredoc body.
    static func substitutions(inExpandableText text: String, depth: Int = 0) -> [String] {
        guard depth < 32 else { return [] }
        return ShellLexer(text).collectSubstitutions(depth: depth)
    }


    /// Lexes `&&`, `&>`, `&>>` or `&`.
    private mutating func lexAmpersand() {
        if at(i + 1) == "&" {
            tokens.append(.op("&&"))
            i += 2
        } else if at(i + 1) == ">" {
            let append: Bool = at(i + 2) == ">"
            tokens.append(.redirection(fileDescriptor: nil, op: append ? .appendOutputAndError : .outputAndError, heredoc: nil))
            i += append ? 3 : 2
        } else {
            tokens.append(.op("&"))
            i += 1
        }
    }

    /// Lexes `||`, `|&` or `|`.
    private mutating func lexPipe() {
        if at(i + 1) == "|" {
            tokens.append(.op("||"))
            i += 2
        } else if at(i + 1) == "&" {
            tokens.append(.op("|&"))
            i += 2
        } else {
            tokens.append(.op("|"))
            i += 1
        }
    }

    /// Lexes `;;&`, `;;`, `;&` or `;`.
    private mutating func lexSemicolon() {
        if at(i + 1) == ";" {
            let fallThrough: Bool = at(i + 2) == "&"
            tokens.append(.op(fallThrough ? ";;&" : ";;"))
            i += fallThrough ? 3 : 2
        } else if at(i + 1) == "&" {
            tokens.append(.op(";&"))
            i += 2
        } else {
            tokens.append(.op(";"))
            i += 1
        }
    }

    /// Lexes `((…))` at the start of a command as one arithmetic word.
    private mutating func lexArithmeticCommand() {
        let start: Int = i
        let scan: (content: String, end: Int, closed: Bool) = scanParens(from: i)
        if !scan.closed { issues.append("unterminated (( … ))") }
        i = scan.end
        var expression: String = scan.content
        if expression.hasPrefix("(") && expression.hasSuffix(")") && expression.count >= 2 {
            expression = String(expression.dropFirst().dropLast())
        }
        tokens.append(.word(ShellWord(parts: [.arithmetic(expression)], raw: text(start..<i))))
    }

    /// Reads digits followed by `<` or `>` as a file descriptor, as in `2>`; leaves the position unchanged otherwise.
    private mutating func descriptorPrefix() -> Int? {
        var k: Int = i
        while k < s.count && s[k].isASCIIDigit { k += 1 }
        guard k < s.count, s[k] == "<" || s[k] == ">", at(k + 1) != "(",
              let descriptor: Int = Int(text(i..<k)) else { return nil }
        i = k
        return descriptor
    }

    /// Lexes a redirection operator starting at `<` or `>`.
    private mutating func lexRedirection(fileDescriptor: Int?) {
        let op: RedirectionOperator
        if s[i] == "<" {
            if at(i + 1) == "<" {
                if at(i + 2) == "<" {
                    op = .herestring
                    i += 3
                } else if at(i + 2) == "-" {
                    op = .strippedHeredoc
                    i += 3
                } else {
                    op = .heredoc
                    i += 2
                }
            } else if at(i + 1) == "&" {
                op = .duplicateInput
                i += 2
            } else if at(i + 1) == ">" {
                op = .readWrite
                i += 2
            } else {
                op = .input
                i += 1
            }
        } else {
            switch at(i + 1) {
            case ">": op = .append; i += 2
            case "|": op = .clobber; i += 2
            case "&": op = .duplicateOutput; i += 2
            default: op = .output; i += 1
            }
        }
        tokens.append(.redirection(fileDescriptor: fileDescriptor, op: op, heredoc: nil))
        if op == .heredoc || op == .strippedHeredoc {
            awaitingDelimiter = (tokens.count - 1, op == .strippedHeredoc)
        }
    }


    /// Lexes one word, with its quotes, escapes and expansions.
    private mutating func lexWord() {
        let start: Int = i
        var word: WordBuilder = WordBuilder()

        // Process substitution at the start of a word
        if s[i] == "<" || s[i] == ">", at(i + 1) == "(" {
            let scan: (content: String, end: Int, closed: Bool) = scanParens(from: i + 1)
            if !scan.closed { issues.append("unterminated process substitution") }
            word.append(.processSubstitution(scan.content))
            i = scan.end
        }

        while i < s.count {
            let c: Unicode.Scalar = s[i]
            if c.isWordBreak { break }
            switch c {
            case "\\":
                if let next: Unicode.Scalar = at(i + 1) {
                    if next != "\n" {
                        word.hasQuoting = true
                        word.appendLiteral(next)
                    }
                    i += 2
                } else {
                    word.appendLiteral(c)
                    i += 1
                }
            case "'":
                lexSingleQuoted(into: &word)
            case "\"":
                lexDoubleQuoted(into: &word)
            case "$":
                lexDollar(into: &word, inDoubleQuotes: false)
            case "`":
                lexBackticks(into: &word)
            case "*", "?", "[":
                word.hasUnquotedGlob = true
                word.appendLiteral(c)
                i += 1
            case "~" where i == start:
                word.hasLeadingTilde = true
                word.appendLiteral(c)
                i += 1
            default:
                word.appendLiteral(c)
                i += 1
            }
        }

        if i == start {
            i += 1  // never stall
            return
        }
        let built: ShellWord = word.build(raw: text(start..<i))
        tokens.append(.word(built))
        if let awaiting: (token: Int, strip: Bool) = awaitingDelimiter {
            pending.append(PendingHeredoc(token: awaiting.token, delimiter: built.text,
                                          strip: awaiting.strip, expands: !built.hasQuoting))
            awaitingDelimiter = nil
        }
    }

    /// Lexes `'…'`, where nothing is special.
    private mutating func lexSingleQuoted(into word: inout WordBuilder) {
        i += 1
        let begin: Int = i
        while i < s.count && s[i] != "'" { i += 1 }
        if i >= s.count { issues.append("unterminated single quote") }
        word.hasQuoting = true
        word.appendQuoted(text(begin..<min(i, s.count)))
        if i < s.count { i += 1 }
    }

    /// Lexes `"…"`, where `$`, backticks and a few backslash escapes stay active.
    private mutating func lexDoubleQuoted(into word: inout WordBuilder) {
        i += 1
        word.hasQuoting = true
        var buffer: String = ""
        while i < s.count {
            let c: Unicode.Scalar = s[i]
            if c == "\"" {
                i += 1
                word.appendQuoted(buffer)
                return
            }
            if c == "\\", let next: Unicode.Scalar = at(i + 1) {
                if next == "\n" {
                    i += 2
                } else if next == "$" || next == "`" || next == "\"" || next == "\\" {
                    buffer.unicodeScalars.append(next)
                    i += 2
                } else {
                    buffer.unicodeScalars.append(c)
                    i += 1
                }
                continue
            }
            if c == "$", let next: Unicode.Scalar = at(i + 1), next != "'", next != "\"" {
                word.appendQuoted(buffer)
                buffer = ""
                lexDollar(into: &word, inDoubleQuotes: true)
                continue
            }
            if c == "`" {
                word.appendQuoted(buffer)
                buffer = ""
                lexBackticks(into: &word)
                continue
            }
            buffer.unicodeScalars.append(c)
            i += 1
        }
        issues.append("unterminated double quote")
        word.appendQuoted(buffer)
    }

    /// Lexes an expansion starting with `$`.
    private mutating func lexDollar(into word: inout WordBuilder, inDoubleQuotes: Bool) {
        guard let next: Unicode.Scalar = at(i + 1) else {
            appendPlainDollar(into: &word, inDoubleQuotes: inDoubleQuotes)
            return
        }
        switch next {
        case "(":
            let scan: (content: String, end: Int, closed: Bool) = scanParens(from: i + 1)
            if !scan.closed { issues.append("unterminated $( … )") }
            let content: String = scan.content
            if at(i + 2) == "(", content.hasPrefix("("), content.hasSuffix(")"), content.count >= 2 {
                word.append(.arithmetic(String(content.dropFirst().dropLast())))
            } else {
                word.append(.commandSubstitution(content))
            }
            i = scan.end
        case "{":
            let scan: (content: String, end: Int, closed: Bool) = scanBraces(from: i + 1)
            if !scan.closed { issues.append("unterminated ${ … }") }
            word.append(.parameter(scan.content))
            i = scan.end
        case "'" where !inDoubleQuotes:
            i += 2
            lexAnsiCQuoted(into: &word)
        case "\"" where !inDoubleQuotes:
            i += 1
            lexDoubleQuoted(into: &word)
        default:
            if next.isIdentifierStart {
                var k: Int = i + 1
                while k < s.count && s[k].isIdentifierCharacter { k += 1 }
                word.append(.parameter(text(i + 1..<k)))
                i = k
            } else if next.isASCIIDigit || next.isSpecialParameter {
                word.append(.parameter(String(next)))
                i += 2
            } else {
                appendPlainDollar(into: &word, inDoubleQuotes: inDoubleQuotes)
            }
        }
    }

    /// Keeps a `$` that starts no expansion as plain text.
    private mutating func appendPlainDollar(into word: inout WordBuilder, inDoubleQuotes: Bool) {
        if inDoubleQuotes { word.appendQuoted("$") } else { word.appendLiteral("$") }
        i += 1
    }

    /// Lexes the body of `$'…'`, decoding C-style escapes.
    private mutating func lexAnsiCQuoted(into word: inout WordBuilder) {
        word.hasQuoting = true
        var buffer: String = ""
        while i < s.count {
            let c: Unicode.Scalar = s[i]
            if c == "'" {
                i += 1
                word.appendQuoted(buffer)
                return
            }
            guard c == "\\", let next: Unicode.Scalar = at(i + 1) else {
                buffer.unicodeScalars.append(c)
                i += 1
                continue
            }
            i += 2
            switch next {
            case "n": buffer += "\n"
            case "t": buffer += "\t"
            case "r": buffer += "\r"
            case "a": buffer += "\u{07}"
            case "b": buffer += "\u{08}"
            case "e", "E": buffer += "\u{1B}"
            case "f": buffer += "\u{0C}"
            case "v": buffer += "\u{0B}"
            case "\\", "'", "\"", "?": buffer.unicodeScalars.append(next)
            case "x": appendNumber(into: &buffer, digits: 2, radix: 16, fallback: "\\x")
            case "u": appendNumber(into: &buffer, digits: 4, radix: 16, fallback: "\\u")
            case "U": appendNumber(into: &buffer, digits: 8, radix: 16, fallback: "\\U")
            case "0"..."7":
                i -= 1  // the first digit belongs to the number
                appendNumber(into: &buffer, digits: 3, radix: 8, fallback: "\\")
            default:
                buffer += "\\"
                buffer.unicodeScalars.append(next)
            }
        }
        issues.append("unterminated $' quote")
        word.appendQuoted(buffer)
    }

    /// Reads up to `digits` digits in `radix` and appends the character they encode.
    private mutating func appendNumber(into buffer: inout String, digits: Int, radix: Int, fallback: String) {
        var value: UInt32 = 0
        var count: Int = 0
        while count < digits, let c: Unicode.Scalar = at(i), let digit: Int = Int(String(c), radix: radix) {
            value = value &* UInt32(radix) &+ UInt32(digit)
            count += 1
            i += 1
        }
        if count > 0, let scalar: Unicode.Scalar = Unicode.Scalar(value) {
            buffer.unicodeScalars.append(scalar)
        } else {
            buffer += fallback
        }
    }

    /// Lexes a backtick substitution.
    private mutating func lexBackticks(into word: inout WordBuilder) {
        i += 1
        var buffer: String = ""
        while i < s.count {
            let c: Unicode.Scalar = s[i]
            if c == "`" {
                i += 1
                word.append(.commandSubstitution(buffer))
                return
            }
            if c == "\\", let next: Unicode.Scalar = at(i + 1), next == "`" || next == "\\" || next == "$" {
                buffer.unicodeScalars.append(next)
                i += 2
                continue
            }
            buffer.unicodeScalars.append(c)
            i += 1
        }
        issues.append("unterminated backtick")
        word.append(.commandSubstitution(buffer))
    }


    /// Reads the bodies of the heredocs opened on the line that just ended.
    private mutating func readHeredocBodies() {
        if awaitingDelimiter != nil {
            issues.append("heredoc without a delimiter")
            awaitingDelimiter = nil
        }
        for heredoc in pending {
            var body: String = ""
            var found: Bool = false
            while i < s.count {
                let lineStart: Int = i
                while i < s.count && s[i] != "\n" { i += 1 }
                let line: String = text(lineStart..<i)
                if i < s.count { i += 1 }
                let compared: String = heredoc.strip ? String(line.drop(while: { $0 == "\t" })) : line
                if compared == heredoc.delimiter {
                    found = true
                    break
                }
                body += compared + "\n"
            }
            if !found { issues.append("unterminated heredoc '\(heredoc.delimiter)'") }
            setHeredoc(heredoc, body: body)
        }
        pending.removeAll()
    }

    /// Stores a heredoc body in its redirection token.
    private mutating func setHeredoc(_ heredoc: PendingHeredoc, body: String) {
        guard case .redirection(let descriptor, let op, _) = tokens[heredoc.token] else { return }
        tokens[heredoc.token] = .redirection(
            fileDescriptor: descriptor, op: op,
            heredoc: Heredoc(delimiter: heredoc.delimiter, body: body, expands: heredoc.expands))
    }


    /// Finds the `)` matching the `(` at `open`, skipping quotes and comments. Returns the text in between and the index after `)`.
    private func scanParens(from open: Int) -> (content: String, end: Int, closed: Bool) {
        let begin: Int = open + 1
        var k: Int = begin
        var depth: Int = 1
        while k < s.count {
            let c: Unicode.Scalar = s[k]
            switch c {
            case "\\":
                k += 2
            case "'":
                k = skipQuoted(from: k, quote: "'", escapes: false)
            case "\"":
                k = skipQuoted(from: k, quote: "\"", escapes: true)
            case "`":
                k = skipQuoted(from: k, quote: "`", escapes: true)
            case "#" where k == begin || s[k - 1].isShellBlank || s[k - 1] == "\n":
                while k < s.count && s[k] != "\n" { k += 1 }
            case "(":
                depth += 1
                k += 1
            case ")":
                depth -= 1
                if depth == 0 { return (text(begin..<k), k + 1, true) }
                k += 1
            default:
                k += 1
            }
        }
        return (text(begin..<s.count), s.count, false)
    }

    /// Finds the `}` matching the `{` at `open`, skipping quotes. Returns the text in between and the index after `}`.
    private func scanBraces(from open: Int) -> (content: String, end: Int, closed: Bool) {
        let begin: Int = open + 1
        var k: Int = begin
        var depth: Int = 1
        while k < s.count {
            let c: Unicode.Scalar = s[k]
            switch c {
            case "\\":
                k += 2
            case "'":
                k = skipQuoted(from: k, quote: "'", escapes: false)
            case "\"":
                k = skipQuoted(from: k, quote: "\"", escapes: true)
            case "`":
                k = skipQuoted(from: k, quote: "`", escapes: true)
            case "{":
                depth += 1
                k += 1
            case "}":
                depth -= 1
                if depth == 0 { return (text(begin..<k), k + 1, true) }
                k += 1
            default:
                k += 1
            }
        }
        return (text(begin..<s.count), s.count, false)
    }

    /// Returns the index just after the closing quote that matches the one at `k`.
    private func skipQuoted(from k: Int, quote: Unicode.Scalar, escapes: Bool) -> Int {
        var j: Int = k + 1
        while j < s.count && s[j] != quote {
            if escapes && s[j] == "\\" { j += 1 }
            j += 1
        }
        return min(j + 1, s.count)
    }

    /// Walks expandable text and returns the sources of its command substitutions.
    private func collectSubstitutions(depth: Int) -> [String] {
        var sources: [String] = []
        var k: Int = 0
        while k < s.count {
            let c: Unicode.Scalar = s[k]
            if c == "\\" {
                k += 2
                continue
            }
            if c == "$", let next: Unicode.Scalar = at(k + 1) {
                if next == "(" {
                    let scan: (content: String, end: Int, closed: Bool) = scanParens(from: k + 1)
                    let content: String = scan.content
                    if at(k + 2) == "(", content.hasPrefix("("), content.hasSuffix(")"), content.count >= 2 {
                        let expression: String = String(content.dropFirst().dropLast())
                        sources += ShellLexer.substitutions(inExpandableText: expression, depth: depth + 1)
                    } else {
                        sources.append(content)
                    }
                    k = scan.end
                    continue
                }
                if next == "{" {
                    let scan: (content: String, end: Int, closed: Bool) = scanBraces(from: k + 1)
                    sources += ShellLexer.substitutions(inExpandableText: scan.content, depth: depth + 1)
                    k = scan.end
                    continue
                }
            }
            if c == "`" {
                var j: Int = k + 1
                var buffer: String = ""
                while j < s.count && s[j] != "`" {
                    if s[j] == "\\", let next: Unicode.Scalar = at(j + 1), next == "`" || next == "\\" || next == "$" {
                        buffer.unicodeScalars.append(next)
                        j += 2
                        continue
                    }
                    buffer.unicodeScalars.append(s[j])
                    j += 1
                }
                sources.append(buffer)
                k = j + 1
                continue
            }
            k += 1
        }
        return sources
    }

    /// The character at `k`, or nil past the end.
    private func at(_ k: Int) -> Unicode.Scalar? {
        k >= 0 && k < s.count ? s[k] : nil
    }

    /// The source text in a range of character indices.
    private func text(_ range: Range<Int>) -> String {
        var view: String.UnicodeScalarView = String.UnicodeScalarView()
        view.append(contentsOf: s[range.clamped(to: 0..<s.count)])
        return String(view)
    }
}

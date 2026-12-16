/// A command a script runs, as found in its source.
struct ExtractedCommand: Sendable, Equatable {
    let line: Int
    /// The call that runs it (`subprocess.run`), for culprits.
    let call: String
    /// The command as shell text, runtime values written `$DYNAMIC`; nil when the command itself is only known at runtime.
    let text: String?
}

/// A file a script loads, as written in its source.
struct ImportReference: Sendable {
    let line: Int
    let name: String
    let syntax: ImportSyntax
}

/// What a script's source runs and loads.
struct Extraction: Sendable {
    var commands: [ExtractedCommand] = []
    var imports: [ImportReference] = []
    /// Calls that delete or move files with the language's own functions (`shutil.rmtree`).
    var fileOperations: [(line: Int, call: String)] = []
    /// Whether the time budget ended the extraction before the last token.
    var wasStopped: Bool = false
}

/// Finds command-running calls and imports in a token stream, following a language's call patterns.
struct CallExtractor {
    /// How runtime values appear in rebuilt commands. The shell engine sees a variable it cannot expand.
    static let dynamicWord: String = "$DYNAMIC"
    /// Words that introduce a definition, so `def system(…)` is not a call.
    private static let definitionKeywords: Set<String> = ["def", "function", "fn", "func", "sub", "proc", "fun"]
    /// Words that end the arguments of a call written without parentheses (`system "x" if ok`).
    private static let statementModifiers: Set<String> = ["if", "unless", "or", "and", "do", "then", "while", "until"]

    private let language: CompiledLanguage
    private let t: [CodeToken]
    /// For each opening bracket, the index of the bracket that closes it; computed once, so that files full of
    /// unclosed calls stay linear.
    private let closes: [Int: Int]

    /// The value of an argument.
    private indirect enum Value {
        case template([CodeString.Piece])
        case list([Value])
        case dynamic
        /// Absent or irrelevant: a null value, an options object.
        case ignored
    }

    /// An argument with its label, if named (`shell=True`, `arguments:`).
    private struct Argument {
        let label: String?
        let tokens: ArraySlice<CodeToken>
    }

    init(tokens: [CodeToken], language: CompiledLanguage) {
        self.language = language
        t = tokens
        var closes: [Int: Int] = [:]
        var open: [Int] = []
        for (index, token) in tokens.enumerated() {
            guard case .symbol(let c) = token.kind else { continue }
            if c == "(" || c == "[" || c == "{" { open.append(index) }
            if c == ")" || c == "]" || c == "}", let start = open.popLast() { closes[start] = index }
        }
        self.closes = closes
    }

    /// Every command-running call, executing string and import, in source order. `shouldStop` is asked every
    /// few thousand tokens; true ends the extraction there.
    func extract(shouldStop: (() -> Bool)? = nil) -> Extraction {
        var result: Extraction = Extraction()
        var i: Int = 0
        var nextCheck: Int = InspectionBudget.tokensBetweenClockChecks
        while i < t.count {
            if let shouldStop, i >= nextCheck {
                nextCheck = i + InspectionBudget.tokensBetweenClockChecks
                if shouldStop() {
                    result.wasStopped = true
                    break
                }
            }
            switch t[i].kind {
            case .string(let string) where string.executes:
                result.commands.append(ExtractedCommand(line: t[i].line, call: "`…`", text: shellText(string.pieces)))
                i += 1
            case .word(let word):
                if i > 0, case .word(let previous) = t[i - 1].kind, CallExtractor.definitionKeywords.contains(previous) {
                    i += 1
                    continue
                }
                if !precededBySeparator(i), let syntax = language.imports[word], let name = importName(after: i + 1, syntax: syntax) {
                    result.imports.append(ImportReference(line: t[i].line, name: name, syntax: syntax))
                }
                let (name, end): (String, Int) = readChain(i)
                if let call = matchCall(name), let command = command(call, name: name, start: i, after: end) {
                    result.commands.append(command)
                }
                if isFileOperation(name), isCalled(at: end, line: t[i].line) {
                    result.fileOperations.append((t[i].line, name.hasPrefix(".") ? String(name.dropFirst()) : name))
                }
                i = end
            default:
                i += 1
            }
        }
        return result
    }

    private func isSymbol(_ index: Int, _ c: Unicode.Scalar) -> Bool {
        guard index < t.count, case .symbol(let symbol) = t[index].kind else { return false }
        return symbol == c
    }

    private func word(at index: Int) -> String? {
        guard index < t.count, case .word(let word) = t[index].kind else { return nil }
        return word
    }

    /// Length of a member separator (`.`, `::`, `->`) at this index.
    private func separatorLength(at index: Int) -> Int? {
        if isSymbol(index, ".") { return 1 }
        if isSymbol(index, ":"), isSymbol(index + 1, ":") { return 2 }
        if isSymbol(index, "-"), isSymbol(index + 1, ">") { return 2 }
        return nil
    }

    private func precededBySeparator(_ index: Int) -> Bool {
        guard index > 0 else { return false }
        if isSymbol(index - 1, ".") { return true }
        guard index > 1 else { return false }
        return (isSymbol(index - 2, ":") && isSymbol(index - 1, ":")) || (isSymbol(index - 2, "-") && isSymbol(index - 1, ">"))
    }

    /// A dotted name such as `subprocess.run` or `Runtime.getRuntime().exec`; a leading dot marks an unknown receiver.
    private func readChain(_ start: Int) -> (String, Int) {
        var name: String = (precededBySeparator(start) ? "." : "") + (word(at: start) ?? "")
        var j: Int = start + 1
        while true {
            if let length = separatorLength(at: j), let next = word(at: j + length) {
                name += "." + next
                j += length + 1
            } else if isSymbol(j, "("), isSymbol(j + 1, ")"), let length = separatorLength(at: j + 2), let next = word(at: j + 2 + length) {
                name += "()." + next
                j += 3 + length
            } else {
                return (name, j)
            }
        }
    }

    /// Whether a name is a native file operation, written in full or with a longer prefix (`std.fs.remove_file` for `fs.remove_file`).
    private func isFileOperation(_ name: String) -> Bool {
        guard !language.fileOperations.isEmpty else { return false }
        let bare: String = name.hasPrefix(".") ? String(name.dropFirst()) : name
        if language.fileOperations.contains(bare) { return true }
        var rest: Substring = Substring(bare)
        while let dot = rest.firstIndex(of: ".") {
            rest = rest[rest.index(after: dot)...]
            if rest.contains("."), language.fileOperations.contains(String(rest)) { return true }
        }
        return false
    }

    /// Whether the name before `index` is called there: parentheses, or arguments on the same line where they may be omitted.
    private func isCalled(at index: Int, line: Int) -> Bool {
        if isSymbol(index, "(") { return true }
        guard language.syntax.callsWithoutParentheses == true, index < t.count, t[index].line == line else { return false }
        switch t[index].kind {
        case .string: return true
        case .word(let word): return !CallExtractor.statementModifiers.contains(word)
        default: return false
        }
    }

    private func matchCall(_ name: String) -> CallSyntax? {
        if let call = language.exactCalls[name] { return call }
        return language.receiverCalls[CompiledLanguage.lastSegment(name)]
    }

    /// Index of the bracket closing the one at `open`, counting all bracket kinds.
    private func matchingClose(_ open: Int, limit: Int? = nil) -> Int? {
        guard let close = closes[open] else { return nil }
        return close < (limit ?? t.count) ? close : nil
    }

    /// Splits tokens on commas outside brackets.
    private func split(_ range: Range<Int>) -> [ArraySlice<CodeToken>] {
        var parts: [ArraySlice<CodeToken>] = []
        var depth: Int = 0
        var start: Int = range.lowerBound
        for j in range {
            guard case .symbol(let c) = t[j].kind else { continue }
            if c == "(" || c == "[" || c == "{" { depth += 1 }
            if c == ")" || c == "]" || c == "}" { depth -= 1 }
            if c == ",", depth == 0 {
                parts.append(t[start..<j])
                start = j + 1
            }
        }
        if start < range.upperBound { parts.append(t[start..<range.upperBound]) }
        return parts.filter { slice in slice.contains { $0.kind != .newline } }
    }

    /// Separates a `name=` or `name:` label from an argument.
    private func argument(_ tokens: ArraySlice<CodeToken>) -> Argument {
        let indices: [Int] = tokens.indices.filter { tokens[$0].kind != .newline }
        guard indices.count > 2, case .word(let label) = tokens[indices[0]].kind,
              case .symbol(let c) = tokens[indices[1]].kind, c == "=" || c == ":" else { return Argument(label: nil, tokens: tokens) }
        // `==`, `::` and `=>` are not labels
        if case .symbol(let next) = tokens[indices[2]].kind, next == c || next == ">" || next == "=" {
            return Argument(label: nil, tokens: tokens)
        }
        return Argument(label: label, tokens: tokens[indices[2]...])
    }

    /// The command a matched name runs here, if the name is called (or assigned) at `after`.
    private func command(_ call: CallSyntax, name: String, start: Int, after: Int) -> ExtractedCommand? {
        let display: String = name.hasPrefix(".") ? String(name.dropFirst()) : name
        var arguments: [Argument]
        if call.assignment == true {
            guard isSymbol(after, "="), !isSymbol(after + 1, "=") else { return nil }
            var end: Int = after + 1
            while end < t.count, t[end].kind != .newline, !isSymbol(end, ";") {
                if case .symbol(let c) = t[end].kind, c == "(" || c == "[" || c == "{", let close = matchingClose(end) {
                    end = close + 1
                } else {
                    end += 1
                }
            }
            arguments = [Argument(label: nil, tokens: t[(after + 1)..<end])]
        } else if isSymbol(after, "(") {
            guard let close = matchingClose(after) else { return nil }
            arguments = split((after + 1)..<close).map(argument)
            var next: Int = close + 1
            let chained: Set<String> = Set(call.chained ?? [])
            while isSymbol(next, "."), let method = word(at: next + 1), chained.contains(method), isSymbol(next + 2, "("),
                  let end = matchingClose(next + 2) {
                arguments += split((next + 3)..<end).map(argument)
                next = end + 1
            }
        } else if language.syntax.callsWithoutParentheses == true, let parenless = parenlessArguments(from: after, line: t[start].line) {
            arguments = parenless
        } else {
            return nil
        }
        let labels: Set<String> = Set(call.labels ?? [])
        let positional: [Argument] = arguments.filter { $0.label == nil || labels.contains($0.label ?? "") }
        let index: Int = call.argument ?? 0
        guard index < positional.count else { return nil }
        let values: [Value] = positional[index...].map { evaluate($0.tokens) }
        guard let text = render(call.shape, values: values) else {
            return ExtractedCommand(line: t[start].line, call: display, text: nil)
        }
        return text.isEmpty ? nil : ExtractedCommand(line: t[start].line, call: display, text: text)
    }

    /// Arguments of a call without parentheses, up to the end of the statement.
    private func parenlessArguments(from start: Int, line: Int) -> [Argument]? {
        guard start < t.count, t[start].line == line else { return nil }
        switch t[start].kind {
        case .newline: return nil
        case .symbol(let c) where !(c == "[" || c == "{" || (c == "-" && language.syntax.bareWordsAreStrings == true)): return nil
        case .word(let word) where CallExtractor.statementModifiers.contains(word): return nil
        default: break
        }
        var end: Int = start
        while end < t.count, t[end].kind != .newline, !isSymbol(end, ";"), !isSymbol(end, "}"), !isSymbol(end, "|") {
            if case .word(let word) = t[end].kind, CallExtractor.statementModifiers.contains(word) { break }
            if case .symbol(let c) = t[end].kind, c == "(" || c == "[" || c == "{", let close = matchingClose(end) {
                end = close + 1
            } else {
                end += 1
            }
        }
        guard language.syntax.bareWordsAreStrings == true else { return split(start..<end).map(argument) }
        // PowerShell style: arguments are separated by spaces, and `-Name` is a parameter name
        var arguments: [Argument] = []
        var j: Int = start
        while j < end {
            if isSymbol(j, "-"), word(at: j + 1) != nil {
                j += 2
                continue
            }
            if case .symbol(let c) = t[j].kind, c == "(" || c == "@", let close = matchingClose(c == "@" ? j + 1 : j, limit: end) {
                arguments.append(Argument(label: nil, tokens: t[j...close]))
                j = close + 1
                continue
            }
            arguments.append(Argument(label: nil, tokens: t[j..<(j + 1)]))
            j += 1
        }
        return arguments
    }

    /// The name an import statement loads, when it is written literally.
    private func importName(after start: Int, syntax: ImportSyntax) -> String? {
        var j: Int = start
        if isSymbol(j, "(") { j += 1 }
        if j < t.count, case .string(let string) = t[j].kind {
            guard string.pieces.count == 1, case .text(let text) = string.pieces[0] else { return nil }
            return text
        }
        guard syntax.kind == .module else { return nil }
        var name: String = ""
        while j < t.count {
            if isSymbol(j, ".") {
                name += "."
            } else if let part = word(at: j), name.isEmpty || name.hasSuffix(".") {
                name += part
            } else {
                break
            }
            j += 1
        }
        return name.isEmpty ? nil : name
    }

    /// The value of an argument's tokens: a string template, a list, or something only known at runtime.
    private func evaluate(_ tokens: ArraySlice<CodeToken>) -> Value {
        let items: [CodeToken] = tokens.filter { $0.kind != .newline }
        guard let first = items.first else { return .ignored }
        if items.count == 1, case .word(let word) = first.kind {
            if language.nullValues.contains(word) { return .ignored }
            // In PowerShell a bare word is text, but `$name` is a variable
            if language.syntax.bareWordsAreStrings == true, !word.hasPrefix("$") { return .template([.text(word)]) }
            return .dynamic
        }
        if let list = listElements(items) { return .list(list.map(evaluate)) }
        if let inner = wrapped(items) { return evaluate(inner) }
        if case .symbol("{") = first.kind, CallExtractor.closes(items, from: 0) { return .ignored }
        return template(items)
    }

    /// Whether the bracket at `open` closes on the last item.
    private static func closes(_ items: [CodeToken], from open: Int) -> Bool {
        var depth: Int = 0
        for (index, item) in items.enumerated() where index >= open {
            guard case .symbol(let c) = item.kind else { continue }
            if c == "(" || c == "[" || c == "{" { depth += 1 }
            if c == ")" || c == "]" || c == "}" {
                depth -= 1
                if depth == 0 { return index == items.count - 1 }
            }
        }
        return false
    }

    /// Elements of a list literal spanning all the items.
    private func listElements(_ items: [CodeToken]) -> [ArraySlice<CodeToken>]? {
        for opener in language.lists where items.count > opener.tokens.count {
            guard zip(items, opener.tokens).allSatisfy({ $0.kind == $1 }) else { continue }
            let bracket: Int = opener.tokens.count - 1
            guard CallExtractor.closes(items, from: bracket), case .symbol(opener.close) = items[items.count - 1].kind else { continue }
            let inner: [CodeToken] = Array(items[(bracket + 1)..<(items.count - 1)])
            let elements: [ArraySlice<CodeToken>] = CallExtractor(tokens: inner, language: language).split(0..<inner.count)
            // A bare parenthesis is a grouping unless it holds a comma
            if opener.tokens == [.symbol("(")], !inner.contains(where: { $0.kind == .symbol(",") }) { continue }
            return elements
        }
        return nil
    }

    /// The first argument of a wrapper call (`Path("…")`, `URL(fileURLWithPath: "…")`) spanning all the items.
    private func wrapped(_ items: [CodeToken]) -> ArraySlice<CodeToken>? {
        guard !language.wrappers.isEmpty else { return nil }
        let extractor: CallExtractor = CallExtractor(tokens: items, language: language)
        guard extractor.word(at: 0) != nil else { return nil }
        let (name, end): (String, Int) = extractor.readChain(0)
        guard language.wrappers.contains(name), end < items.count, case .symbol("(") = items[end].kind,
              CallExtractor.closes(items, from: end) else { return nil }
        let inner: [ArraySlice<CodeToken>] = extractor.split((end + 1)..<(items.count - 1))
        guard let first = inner.first else { return nil }
        let argument: Argument = extractor.argument(first)
        return ArraySlice(Array(argument.tokens))
    }

    /// Strings joined by concatenation or adjacency, with every other part turned into a runtime value.
    private func template(_ items: [CodeToken]) -> Value {
        var pieces: [CodeString.Piece] = []
        var sawString: Bool = false
        func addDynamic() {
            if pieces.last != .dynamic { pieces.append(.dynamic) }
        }
        var j: Int = 0
        while j < items.count {
            switch items[j].kind {
            case .string(let string):
                sawString = true
                if string.executes {
                    addDynamic()
                } else {
                    for piece in string.pieces {
                        if case .text(let text) = piece, case .text(let previous)? = pieces.last {
                            pieces[pieces.count - 1] = .text(previous + text)
                        } else if piece == .dynamic {
                            addDynamic()
                        } else {
                            pieces.append(piece)
                        }
                    }
                }
                j += 1
            case .symbol(let c) where c == "+" || c == "." || c == "~":
                j += 1
            case .symbol(let c) where c == "(" || c == "[" || c == "{":
                addDynamic()
                var depth: Int = 0
                while j < items.count {
                    if case .symbol(let s) = items[j].kind {
                        if s == "(" || s == "[" || s == "{" { depth += 1 }
                        if s == ")" || s == "]" || s == "}" { depth -= 1 }
                    }
                    j += 1
                    if depth == 0 { break }
                }
            default:
                addDynamic()
                j += 1
            }
        }
        return sawString ? .template(pieces) : .dynamic
    }

    /// The shell text of a command given in a call's arguments: nil when only known at runtime, empty when there is none.
    private func render(_ shape: CallSyntax.Shape, values: [Value]) -> String? {
        guard let first = values.first else { return "" }
        switch shape {
        case .command:
            switch first {
            case .template(let pieces): return shellText(pieces)
            case .list(let items): return argvText(items)
            case .dynamic: return nil
            case .ignored: return ""
            }
        case .argv:
            switch first {
            case .list(let items): return argvText(items)
            case .template(let pieces): return values.count > 1 ? argvText(values) : shellText(pieces)
            case .dynamic: return values.count > 1 ? argvText(values) : nil
            case .ignored: return ""
            }
        case .programArgs:
            return argvText(values)
        case .program:
            return argvText([first])
        case .shellArguments:
            guard case .list(let items) = first else { return "" }
            for (index, item) in items.enumerated() {
                guard case .template(let pieces) = item, pieces.count == 1, case .text(let option) = pieces[0],
                      option.hasPrefix("-"), option.hasSuffix("c"), index + 1 < items.count else { continue }
                switch items[index + 1] {
                case .template(let code): return shellText(code)
                case .dynamic: return nil
                default: return ""
                }
            }
            return ""
        }
    }

    /// A command line from a template; nil when the command name itself is a runtime value.
    private func shellText(_ pieces: [CodeString.Piece]) -> String? {
        var text: String = ""
        for piece in pieces {
            switch piece {
            case .text(let value):
                text += value
            case .dynamic:
                if text.allSatisfy(\.isWhitespace) { return nil }
                text += CallExtractor.dynamicWord
            }
        }
        return text
    }

    /// A command line from separate arguments, each quoted as one word; nil when the program is a runtime value.
    private func argvText(_ values: [Value]) -> String? {
        var words: [Value] = []
        for value in values {
            switch value {
            case .list(let items): words += items.filter { if case .ignored = $0 { return false } else { return true } }
            case .ignored: continue
            default: words.append(value)
            }
        }
        guard let program = words.first else { return "" }
        guard case .template(let pieces) = program, case .text? = pieces.first else { return nil }
        // A single string with spaces is a command line run through a shell (`spawn("rm -rf x", {shell: true})`)
        if words.count == 1, pieces.count == 1, case .text(let only) = pieces[0], only.contains(where: \.isWhitespace) {
            return shellText(pieces)
        }
        return words.map { value in
            switch value {
            case .template(let parts):
                return parts.map { part in
                    switch part {
                    case .text(let text): return CallExtractor.quote(text)
                    case .dynamic: return "\"" + CallExtractor.dynamicWord + "\""
                    }
                }.joined()
            default:
                return "\"" + CallExtractor.dynamicWord + "\""
            }
        }.joined(separator: " ")
    }

    /// One shell word: bare when it is plain, else single-quoted.
    static func quote(_ text: String) -> String {
        let plain: Bool = !text.isEmpty && text.unicodeScalars.allSatisfy { c in
            c.isIdentifierCharacter || "./=:@%+,-".unicodeScalars.contains(c)
        }
        return plain ? text : "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// A language's syntax, prepared for scanning and call extraction.
struct CompiledLanguage: Sendable {
    let syntax: LanguageSyntax
    let extensions: Set<String>
    let shebangs: [Glob]
    let lineComments: [[Unicode.Scalar]]
    let blockComments: [MarkerPair]
    /// String openers by their first character, longest first.
    let strings: [Unicode.Scalar: [StringOpener]]
    let identifierExtras: Set<Unicode.Scalar>
    let lists: [ListOpener]
    let exactCalls: [String: CallSyntax]
    /// Calls matched on the last part of the name, whatever the receiver.
    let receiverCalls: [String: CallSyntax]
    let imports: [String: ImportSyntax]
    let wrappers: Set<String>
    let nullValues: Set<String>
    let fileOperations: Set<String>

    struct MarkerPair: Sendable {
        let open: [Unicode.Scalar]
        let close: [Unicode.Scalar]
    }

    /// One way a string can start: a prefix and an opening marker.
    struct StringOpener: Sendable {
        let marker: [Unicode.Scalar]
        let close: [Unicode.Scalar]
        let escape: Unicode.Scalar?
        /// Interpolation markers active for this prefix, longest first.
        let interpolation: [[Unicode.Scalar]]
        let multiline: Bool
        let executes: Bool
    }

    /// A list literal: the tokens that open it and the closing character.
    struct ListOpener: Sendable {
        let tokens: [CodeToken.Kind]
        let close: Unicode.Scalar
    }

    init(_ syntax: LanguageSyntax) {
        self.syntax = syntax
        extensions = Set(syntax.extensions.map { $0.lowercased() })
        shebangs = syntax.shebangs.map(Glob.init)
        // Empty markers would match everywhere; validation refuses them, and they are dropped here too
        lineComments = (syntax.lineComments ?? []).filter { !$0.isEmpty }.map { Array($0.unicodeScalars) }
        blockComments = (syntax.blockComments ?? []).filter { $0.count == 2 && !$0[0].isEmpty && !$0[1].isEmpty }.map {
            MarkerPair(open: Array($0[0].unicodeScalars), close: Array($0[1].unicodeScalars))
        }
        var openers: [StringOpener] = []
        for string in syntax.strings ?? [] {
            var prefixes: [String] = []
            for prefix in string.prefixes ?? [""] {
                for variant in [prefix, prefix.lowercased(), prefix.uppercased()] where !prefixes.contains(variant) {
                    prefixes.append(variant)
                }
            }
            let markers: [[Unicode.Scalar]] = (string.interpolation ?? []).filter { !$0.isEmpty }.map { Array($0.unicodeScalars) }
                .sorted { $0.count > $1.count }
            for prefix in prefixes {
                let interpolates: Bool = string.interpolatingPrefixes.map { $0.contains(prefix.lowercased()) } ?? true
                openers.append(StringOpener(marker: Array((prefix + string.open).unicodeScalars),
                                            close: Array((string.close.flatMap { $0.isEmpty ? nil : $0 } ?? string.open).unicodeScalars),
                                            escape: string.escape?.unicodeScalars.first,
                                            interpolation: interpolates ? markers : [],
                                            multiline: string.multiline ?? false, executes: string.executes ?? false))
            }
        }
        strings = Dictionary(grouping: openers.filter { !$0.marker.isEmpty }) { $0.marker[0] }
            .mapValues { $0.sorted { $0.marker.count > $1.marker.count } }
        identifierExtras = Set((syntax.identifierCharacters ?? "").unicodeScalars)
        lists = (syntax.lists ?? []).compactMap { pair in
            guard pair.count == 2, let close = pair[1].unicodeScalars.first else { return nil }
            return ListOpener(tokens: CompiledLanguage.markerTokens(pair[0]), close: close)
        }
        var exact: [String: CallSyntax] = [:]
        var receiver: [String: CallSyntax] = [:]
        for call in syntax.calls ?? [] {
            for name in call.names.map(CompiledLanguage.normalizedName) {
                exact[name] = exact[name] ?? call
                if call.anyReceiver == true {
                    let last: String = CompiledLanguage.lastSegment(name)
                    receiver[last] = receiver[last] ?? call
                }
            }
        }
        exactCalls = exact
        receiverCalls = receiver
        var imports: [String: ImportSyntax] = [:]
        for entry in syntax.imports ?? [] { imports[entry.keyword] = imports[entry.keyword] ?? entry }
        self.imports = imports
        wrappers = Set((syntax.wrappers ?? []).map(CompiledLanguage.normalizedName))
        nullValues = Set(syntax.nullValues ?? [])
        fileOperations = Set((syntax.nativeFileOperations ?? []).map(CompiledLanguage.normalizedName))
    }

    /// A call name with `::` and `->` written as `.`.
    static func normalizedName(_ name: String) -> String {
        name.replacingOccurrences(of: "::", with: ".").replacingOccurrences(of: "->", with: ".")
    }

    /// The part after the last dot.
    static func lastSegment(_ name: String) -> String {
        name.split(separator: ".").last.map(String.init) ?? name
    }

    /// Splits a marker such as `c(` or `new String[] {` into word and symbol tokens.
    static func markerTokens(_ marker: String) -> [CodeToken.Kind] {
        var result: [CodeToken.Kind] = []
        var word: String.UnicodeScalarView = String.UnicodeScalarView()
        for c in marker.unicodeScalars {
            if c.isIdentifierCharacter {
                word.append(c)
                continue
            }
            if !word.isEmpty { result.append(.word(String(word))) }
            word = String.UnicodeScalarView()
            if c != " " { result.append(.symbol(c)) }
        }
        if !word.isEmpty { result.append(.word(String(word))) }
        return result
    }

    func isIdentifierStart(_ c: Unicode.Scalar) -> Bool {
        c.isIdentifierStart || c == "$" || c.isASCIIDigit || (c.value > 127 && c.properties.isAlphabetic)
    }

    func isIdentifierCharacter(_ c: Unicode.Scalar) -> Bool {
        isIdentifierStart(c) || identifierExtras.contains(c)
    }
}

/// A token of source code.
struct CodeToken: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// An identifier, keyword or number.
        case word(String)
        case string(CodeString)
        case symbol(Unicode.Scalar)
        case newline
    }

    let kind: Kind
    /// Line where the token starts, from 1.
    let line: Int
}

/// A string literal: literal text and runtime parts.
struct CodeString: Sendable, Equatable {
    enum Piece: Sendable, Equatable {
        case text(String)
        /// An interpolated value, unknown before the program runs.
        case dynamic
    }

    var pieces: [Piece]
    /// Backticks and the like: the string is a command that runs.
    var executes: Bool
}

/// Splits source code into tokens following one language's comment and string syntax.
/// It never fails: unterminated strings and comments end at the end of the file.
struct CodeScanner {
    private let language: CompiledLanguage
    private let s: [Unicode.Scalar]
    private var i: Int = 0
    private var line: Int = 1
    private var tokens: [CodeToken] = []
    /// Asked every few thousand tokens; true ends the scan early.
    private let shouldStop: (() -> Bool)?
    /// Whether `shouldStop` ended the scan before the end of the text.
    private(set) var wasStopped: Bool = false

    init(_ text: Substring, language: CompiledLanguage, shouldStop: (() -> Bool)? = nil) {
        self.language = language
        s = Array(text.unicodeScalars)
        self.shouldStop = shouldStop
    }

    /// Every token, comments left out.
    mutating func scan() -> [CodeToken] {
        var nextCheck: Int = InspectionBudget.tokensBetweenClockChecks
        while i < s.count {
            if let shouldStop, tokens.count >= nextCheck {
                nextCheck = tokens.count + InspectionBudget.tokensBetweenClockChecks
                if shouldStop() {
                    wasStopped = true
                    break
                }
            }
            let c: Unicode.Scalar = s[i]
            if c == "\n" {
                tokens.append(CodeToken(kind: .newline, line: line))
                line += 1
                i += 1
            } else if c == " " || c == "\t" || c == "\r" {
                i += 1
            } else if skipComment() {
                continue
            } else if let string = readString() {
                tokens.append(string)
            } else if language.isIdentifierStart(c) {
                let start: Int = i
                while i < s.count, language.isIdentifierCharacter(s[i]) { i += 1 }
                tokens.append(CodeToken(kind: .word(text(start..<i)), line: line))
            } else {
                tokens.append(CodeToken(kind: .symbol(c), line: line))
                i += 1
            }
        }
        return tokens
    }

    private func starts(_ marker: [Unicode.Scalar], at index: Int) -> Bool {
        guard index + marker.count <= s.count else { return false }
        for (offset, c) in marker.enumerated() where s[index + offset] != c { return false }
        return true
    }

    private func text(_ range: Range<Int>) -> String {
        var view: String.UnicodeScalarView = String.UnicodeScalarView()
        view.append(contentsOf: s[range])
        return String(view)
    }

    /// Skips a block or line comment at the current position.
    private mutating func skipComment() -> Bool {
        for pair in language.blockComments where starts(pair.open, at: i) {
            i += pair.open.count
            while i < s.count, !starts(pair.close, at: i) {
                if s[i] == "\n" { line += 1 }
                i += 1
            }
            i = min(i + pair.close.count, s.count)
            return true
        }
        for marker in language.lineComments where starts(marker, at: i) {
            while i < s.count, s[i] != "\n" { i += 1 }
            return true
        }
        return false
    }

    /// Reads a string literal starting here, if one does.
    private mutating func readString() -> CodeToken? {
        guard let candidates = language.strings[s[i]] else { return nil }
        let opener: CompiledLanguage.StringOpener? = candidates.first { candidate in
            guard starts(candidate.marker, at: i) else { return false }
            // A prefix glued to an identifier (`elif"`) is not a prefix
            return !(language.isIdentifierCharacter(candidate.marker[0]) && i > 0 && language.isIdentifierCharacter(s[i - 1]))
        }
        guard let opener else { return nil }
        let startLine: Int = line
        i += opener.marker.count
        var pieces: [CodeString.Piece] = []
        var current: String.UnicodeScalarView = String.UnicodeScalarView()
        func flush() {
            if !current.isEmpty { pieces.append(.text(String(current))) }
            current = String.UnicodeScalarView()
        }
        scanning: while i < s.count {
            if starts(opener.close, at: i) {
                i += opener.close.count
                break
            }
            let c: Unicode.Scalar = s[i]
            if c == "\n" {
                guard opener.multiline else { break }
                line += 1
            }
            for marker in opener.interpolation where starts(marker, at: i) {
                if marker == ["{"], i + 1 < s.count, s[i + 1] == "{" {
                    current.append("{")
                    i += 2
                    continue scanning
                }
                if skipInterpolation(marker) {
                    flush()
                    if pieces.last != .dynamic { pieces.append(.dynamic) }
                    continue scanning
                }
            }
            if opener.interpolation.contains(["{"]), c == "}", i + 1 < s.count, s[i + 1] == "}" {
                current.append("}")
                i += 2
                continue
            }
            if let escape = opener.escape, c == escape, i + 1 < s.count {
                let next: Unicode.Scalar = s[i + 1]
                switch next {
                case "n": current.append("\n")
                case "t": current.append("\t")
                case "r": current.append("\r")
                case "\n": line += 1
                default: current.append(next)
                }
                i += 2
                continue
            }
            current.append(c)
            i += 1
        }
        flush()
        return CodeToken(kind: .string(CodeString(pieces: pieces, executes: opener.executes)), line: startLine)
    }

    /// Skips an interpolated value: up to the matching bracket, or a sigil and its name. False when it is not one.
    private mutating func skipInterpolation(_ marker: [Unicode.Scalar]) -> Bool {
        var after: Int = i + marker.count
        var bracket: Unicode.Scalar? = marker.last.flatMap { $0 == "{" || $0 == "(" ? $0 : nil }
        if bracket == nil {
            // A sigil such as `$`: a name, or a bracket right after it
            guard after < s.count else { return false }
            if s[after] == "{" || s[after] == "(" {
                bracket = s[after]
                after += 1
            } else if language.isIdentifierStart(s[after]) {
                while after < s.count, language.isIdentifierCharacter(s[after]) { after += 1 }
                i = after
                return true
            } else {
                return false
            }
        }
        guard let open = bracket else { return false }
        let close: Unicode.Scalar = open == "{" ? "}" : ")"
        var depth: Int = 1
        while after < s.count, depth > 0 {
            if s[after] == open { depth += 1 }
            if s[after] == close { depth -= 1 }
            if s[after] == "\n" { line += 1 }
            after += 1
        }
        i = after
        return true
    }
}

/// One piece of a shell word, after quote removal.
public enum WordPart: Equatable, Sendable {
    /// Unquoted text, with backslash escapes removed.
    case literal(String)
    /// Text from `'…'`, `"…"` or `$'…'`, with the quotes removed.
    case quoted(String)
    /// `$NAME`, `${…}` or a special parameter such as `$1`: the name, or the content of the braces.
    case parameter(String)
    /// `$(…)` or a backtick substitution: the inner source.
    case commandSubstitution(String)
    /// `$((…))`: the expression.
    case arithmetic(String)
    /// `<(…)` or `>(…)`: the inner source.
    case processSubstitution(String)
}

/// A shell word split into its literal and dynamic parts.
public struct ShellWord: Equatable, Sendable {
    public var parts: [WordPart]
    /// The word exactly as written in the command line.
    public var raw: String
    /// An unquoted `*`, `?` or `[` that the shell would expand.
    public var hasUnquotedGlob: Bool
    /// An unquoted `~` at the start, which the shell expands to the home folder.
    public var hasLeadingTilde: Bool
    /// Some part was quoted or escaped (so `\if` or `"if"` is not a keyword).
    public var hasQuoting: Bool

    /// Creates a word from its parts.
    public init(parts: [WordPart], raw: String, hasUnquotedGlob: Bool = false,
                hasLeadingTilde: Bool = false, hasQuoting: Bool = false) {
        self.parts = parts
        self.raw = raw
        self.hasUnquotedGlob = hasUnquotedGlob
        self.hasLeadingTilde = hasLeadingTilde
        self.hasQuoting = hasQuoting
    }

    /// Value after quote removal, with dynamic parts written back as `$NAME`, `$(…)` and so on.
    public var text: String {
        var result: String = ""
        for part in parts {
            switch part {
            case .literal(let value), .quoted(let value):
                result += value
            case .parameter(let name):
                result += ShellWord.isSimpleParameter(name) ? "$" + name : "${" + name + "}"
            case .commandSubstitution(let source):
                result += "$(" + source + ")"
            case .arithmetic(let expression):
                result += "$((" + expression + "))"
            case .processSubstitution(let source):
                result += "<(" + source + ")"
            }
        }
        return result
    }

    /// True when the word has no expansion, so its value is known before the command runs.
    public var isLiteral: Bool {
        parts.allSatisfy { part in
            switch part {
            case .literal, .quoted: true
            default: false
            }
        }
    }

    /// Sources of the commands this word runs: command and process substitutions, including those nested in `${…}` and `$((…))`.
    public var substitutions: [String] {
        var sources: [String] = []
        for part in parts {
            switch part {
            case .commandSubstitution(let source), .processSubstitution(let source):
                sources.append(source)
            case .parameter(let content), .arithmetic(let content):
                sources += ShellLexer.substitutions(inExpandableText: content)
            case .literal, .quoted:
                break
            }
        }
        return sources
    }

    /// True for names written without braces: identifiers and one-character special parameters.
    static func isSimpleParameter(_ name: String) -> Bool {
        let scalars: [Unicode.Scalar] = Array(name.unicodeScalars)
        guard let first: Unicode.Scalar = scalars.first else { return false }
        if scalars.count == 1, first.isSpecialParameter || first.isASCIIDigit { return true }
        return first.isIdentifierStart && scalars.allSatisfy(\.isIdentifierCharacter)
    }
}

/// Redirection operators, as written.
public enum RedirectionOperator: String, Sendable {
    case input = "<"
    case output = ">"
    case append = ">>"
    case clobber = ">|"
    case outputAndError = "&>"
    case appendOutputAndError = "&>>"
    case duplicateOutput = ">&"
    case duplicateInput = "<&"
    case readWrite = "<>"
    case heredoc = "<<"
    case strippedHeredoc = "<<-"
    case herestring = "<<<"
}

/// Body of a `<<` redirection.
public struct Heredoc: Equatable, Sendable {
    public var delimiter: String
    public var body: String
    /// False when the delimiter was quoted, so `$…` and backticks in the body stay literal.
    public var expands: Bool

    /// Creates a heredoc.
    public init(delimiter: String, body: String, expands: Bool) {
        self.delimiter = delimiter
        self.body = body
        self.expands = expands
    }
}

/// One redirection of a command, such as `> out.txt` or `2>&1`.
public struct ShellRedirection: Equatable, Sendable {
    public var fileDescriptor: Int?
    public var op: RedirectionOperator
    /// The file, descriptor or here-string; for a heredoc, its delimiter.
    public var target: ShellWord?
    public var heredoc: Heredoc?

    /// Creates a redirection.
    public init(fileDescriptor: Int? = nil, op: RedirectionOperator, target: ShellWord?, heredoc: Heredoc? = nil) {
        self.fileDescriptor = fileDescriptor
        self.op = op
        self.target = target
        self.heredoc = heredoc
    }

    /// True when the redirection opens a file for writing, as opposed to copying a descriptor (`2>&1`).
    public var writesFile: Bool {
        switch op {
        case .output, .append, .clobber, .outputAndError, .appendOutputAndError, .readWrite:
            return true
        case .duplicateOutput:
            return !(target.map(ShellRedirection.isDescriptor) ?? true)
        default:
            return false
        }
    }

    /// True when an existing target is emptied before writing (`>`, `>|`, `&>`, `>& file`).
    public var truncates: Bool {
        switch op {
        case .output, .clobber, .outputAndError: true
        case .duplicateOutput: writesFile
        default: false
        }
    }

    /// True when the redirection reads a file (`<` or `<>`).
    public var readsFile: Bool {
        op == .input || op == .readWrite
    }

    /// True for a descriptor number or `-` (close), the targets of `>&` that are not files.
    static func isDescriptor(_ word: ShellWord) -> Bool {
        let text: String = word.text
        return text == "-" || (!text.isEmpty && text.unicodeScalars.allSatisfy(\.isASCIIDigit))
    }
}

/// A command with its words, after splitting the command line on operators.
public struct SimpleCommand: Equatable, Sendable {
    /// Leading `NAME=value` words.
    public var assignments: [ShellWord]
    /// Command name and arguments. Empty for a bare redirection such as `> file`.
    public var words: [ShellWord]
    public var redirections: [ShellRedirection]
    /// Started with `&`, directly or through an enclosing group.
    public var isBackground: Bool
    /// Comes from `$(…)`, backticks, `<(…)` or `>(…)` inside another command.
    public var isSubstitution: Bool
    /// Commands joined with `|` share a pipeline id.
    public var pipeline: Int
    public var pipelineIndex: Int
    public var pipelineCount: Int
    /// Line of the source (from 1) where the command starts; a substitution gets the line of its container.
    public var line: Int

    /// Creates a command, alone in its own pipeline.
    public init(assignments: [ShellWord] = [], words: [ShellWord] = [], redirections: [ShellRedirection] = [],
                isBackground: Bool = false, isSubstitution: Bool = false,
                pipeline: Int = 0, pipelineIndex: Int = 0, pipelineCount: Int = 1, line: Int = 1) {
        self.assignments = assignments
        self.words = words
        self.redirections = redirections
        self.isBackground = isBackground
        self.isSubstitution = isSubstitution
        self.pipeline = pipeline
        self.pipelineIndex = pipelineIndex
        self.pipelineCount = pipelineCount
        self.line = line
    }

    /// True when the command reads the output of the previous one through `|`.
    public var readsPipe: Bool { pipelineIndex > 0 }

    /// True when the command's output goes to the next one through `|`.
    public var writesPipe: Bool { pipelineIndex < pipelineCount - 1 }
}

/// Result of parsing a command line.
public struct ParsedCommandLine: Equatable, Sendable {
    /// Every command found, substitutions included, in execution order as far as it can be known.
    public var commands: [SimpleCommand]
    /// What could not be parsed cleanly. Empty for a well-formed command line.
    public var issues: [String]

    /// Creates a parse result.
    public init(commands: [SimpleCommand], issues: [String]) {
        self.commands = commands
        self.issues = issues
    }

    /// True when the parser had to guess; the classifier then also scans raw tokens and leans higher.
    public var isLowConfidence: Bool { !issues.isEmpty }
}

/// Shell code passed as a string, as in `bash -c '…'` or `eval "…"`.
public struct EmbeddedScript: Equatable, Sendable {
    public var source: String
    /// False when the code contains expansions, so what really runs is only known at runtime.
    public var isLiteral: Bool

    /// Creates an embedded script.
    public init(source: String, isLiteral: Bool) {
        self.source = source
        self.isLiteral = isLiteral
    }
}

extension Unicode.Scalar {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
    var isASCIILetter: Bool { ("a"..."z").contains(self) || ("A"..."Z").contains(self) }
    var isIdentifierStart: Bool { isASCIILetter || self == "_" }
    var isIdentifierCharacter: Bool { isIdentifierStart || isASCIIDigit }
    var isShellBlank: Bool { self == " " || self == "\t" || self == "\r" }
    var isSpecialParameter: Bool { "@*#?-$!".unicodeScalars.contains(self) }

    /// Characters that end an unquoted word.
    var isWordBreak: Bool {
        switch self {
        case " ", "\t", "\r", "\n", ";", "&", "|", "(", ")", "<", ">": true
        default: false
        }
    }
}

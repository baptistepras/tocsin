import Foundation

/// A parsed simple-rule pattern such as `git push`, `git branch -D` or `pip|pip3 install|uninstall`.
///
/// The first element names the command. Elements whose alternatives all start with `-` are options,
/// found anywhere after the command; the others match the positional arguments in order, from the first.
public struct CommandPattern: Sendable {
    public let source: String
    let names: [Glob]
    let positionals: [[Glob]]
    let options: [[Glob]]

    /// Parses a pattern, or throws when it is empty or malformed.
    public init(_ source: String) throws(RuleFormatError) {
        self.source = source
        let elements: [Substring] = source.split(separator: " ", omittingEmptySubsequences: true)
        guard let first = elements.first else { throw RuleFormatError("empty pattern") }
        var positionals: [[Glob]] = []
        var options: [[Glob]] = []
        let names: [Glob] = try CommandPattern.alternatives(first)
        if names.contains(where: { $0.pattern.hasPrefix("-") }) {
            throw RuleFormatError("the command name cannot start with -")
        }
        for element in elements.dropFirst() {
            let alternatives: [Glob] = try CommandPattern.alternatives(element)
            let optionCount: Int = alternatives.filter { CommandPattern.isOption($0.pattern) }.count
            if optionCount == alternatives.count {
                options.append(alternatives)
            } else if optionCount == 0 {
                positionals.append(alternatives)
            } else {
                throw RuleFormatError("\(String(element).debugDescription) mixes options and arguments")
            }
        }
        self.names = names
        self.positionals = positionals
        self.options = options
    }

    /// Splits one element on `|`, refusing empty alternatives.
    private static func alternatives(_ element: Substring) throws(RuleFormatError) -> [Glob] {
        let parts: [Substring] = element.split(separator: "|", omittingEmptySubsequences: false)
        if parts.contains(where: \.isEmpty) {
            throw RuleFormatError("\(String(element).debugDescription) has an empty alternative")
        }
        return parts.map { Glob(String($0)) }
    }

    /// Whether a word is an option rather than a positional argument (`-` alone means stdin).
    static func isOption(_ word: String) -> Bool {
        word.utf8.first == UInt8(ascii: "-") && word.utf8.count > 1
    }

    /// Number of positional arguments the pattern names after the command.
    public var positionalCount: Int { positionals.count }

    /// Whether a command word names this command: a glob with a slash matches the whole word, others its last component.
    func matchesName(_ word: String) -> Bool {
        let base: String = CommandPattern.baseName(word)
        return names.contains { glob in
            glob.pattern.utf8.contains(UInt8(ascii: "/")) ? glob.matches(word) : glob.matches(base)
        }
    }

    /// The last path component of a command word (`/bin/rm` gives `rm`).
    static func baseName(_ word: String) -> String {
        // Byte search: a slash is ASCII, so the index after it is a valid character boundary.
        guard let slash = word.utf8.lastIndex(of: UInt8(ascii: "/")) else { return word }
        let start: String.Index = word.utf8.index(after: slash)
        return start < word.endIndex ? String(word[start...]) : word
    }

    /// The command names this pattern can only match by exact base name, or nil when it has a wildcard or a slash.
    var literalNames: [String]? {
        guard names.allSatisfy({ $0.isLiteral && !$0.pattern.contains("/") }) else { return nil }
        return names.map(\.pattern)
    }

    /// Matches the arguments; returns the indices (into `arguments`) of the words that matched, or nil.
    func match(_ arguments: CommandArguments) -> [Int]? {
        guard arguments.positionals.count >= positionals.count else { return nil }
        var matched: [Int] = []
        for (position, alternatives) in positionals.enumerated() {
            let (index, word): (Int, String) = arguments.positionals[position]
            guard alternatives.contains(where: { $0.matches(word) }) else { return nil }
            matched.append(index)
        }
        for alternatives in options {
            guard let found = arguments.options.first(where: { CommandPattern.option($0.word, matchesAny: alternatives) }) else {
                return nil
            }
            matched.append(found.index)
        }
        return matched
    }

    /// Whether an option word matches one alternative, including a single letter inside a cluster such as `-rf`.
    static func option(_ word: String, matchesAny alternatives: [Glob]) -> Bool {
        alternatives.contains { glob in
            if glob.matches(word) { return true }
            let letters: [Character] = Array(glob.pattern)
            guard letters.count == 2, letters[0] == "-", letters[1].isLetter else { return false }
            return isShortCluster(word) && word.dropFirst().contains(letters[1])
        }
    }

    /// Whether a word looks like grouped short options (`-rf`), letters only.
    static func isShortCluster(_ word: String) -> Bool {
        word.count > 2 && word.hasPrefix("-") && !word.hasPrefix("--") && word.dropFirst().allSatisfy(\.isLetter)
    }
}

/// A command's arguments split into options and positionals, each with its index in the argument list.
struct CommandArguments {
    let all: [String]
    let positionals: [(index: Int, word: String)]
    let options: [(index: Int, word: String)]

    /// Splits arguments: `--` ends the options, and listed options take the next word as their value,
    /// also when they end a group of short options (`-xzf archive`, `-dmS name`).
    init(_ arguments: [String], optionsWithValue: Set<String>) {
        var positionals: [(index: Int, word: String)] = []
        var options: [(index: Int, word: String)] = []
        var endOfOptions: Bool = false
        var index: Int = 0
        while index < arguments.count {
            let word: String = arguments[index]
            if endOfOptions || !CommandPattern.isOption(word) {
                positionals.append((index, word))
            } else {
                options.append((index, word))
                if word == "--" {
                    endOfOptions = true
                } else if optionsWithValue.contains(word) {
                    index += 1
                } else if CommandPattern.isShortCluster(word), let last = word.last, optionsWithValue.contains("-" + String(last)) {
                    index += 1
                }
            }
            index += 1
        }
        self.all = arguments
        self.positionals = positionals
        self.options = options
    }
}

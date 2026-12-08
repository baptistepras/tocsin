import Foundation

/// A shell-style wildcard: `*` matches any run of characters, `?` exactly one, everything else itself.
public struct Glob: Sendable, Hashable {
    public let pattern: String
    /// Whether the pattern has no wildcard at all.
    public let isLiteral: Bool
    private let scalars: [Unicode.Scalar]
    /// The pattern's bytes when it is ASCII, for matching ASCII text without decoding it.
    private let bytes: [UInt8]?

    public init(_ pattern: String) {
        self.pattern = pattern
        self.scalars = Array(pattern.unicodeScalars)
        self.isLiteral = !scalars.contains("*") && !scalars.contains("?")
        self.bytes = scalars.allSatisfy(\.isASCII) ? Array(pattern.utf8) : nil
    }

    /// Whether the whole text matches the pattern.
    public func matches(_ text: String) -> Bool {
        if isLiteral { return text == pattern }
        if let bytes, let result = text.utf8.withContiguousStorageIfAvailable({ text -> Bool? in
            text.allSatisfy { $0 < 0x80 } ? Glob.match(bytes, text, star: UInt8(ascii: "*"), any: UInt8(ascii: "?")) : nil
        }) ?? nil {
            return result
        }
        return Glob.match(scalars, Array(text.unicodeScalars), star: "*", any: "?")
    }

    /// Wildcard matching with a single backtracking point, over bytes or scalars.
    private static func match<P: RandomAccessCollection, T: RandomAccessCollection>(_ pattern: P, _ text: T, star: P.Element,
                                                                                    any: P.Element) -> Bool
    where P.Element: Equatable, T.Element == P.Element, P.Index == Int, T.Index == Int {
        var p: Int = pattern.startIndex
        var t: Int = text.startIndex
        var starAt: Int = -1
        var starText: Int = 0
        while t < text.endIndex {
            if p < pattern.endIndex, pattern[p] == any || (pattern[p] != star && pattern[p] == text[t]) {
                p += 1
                t += 1
            } else if p < pattern.endIndex, pattern[p] == star {
                starAt = p
                starText = t
                p += 1
            } else if starAt >= 0 {
                // Let the last star absorb one more character and retry.
                p = starAt + 1
                starText += 1
                t = starText
            } else {
                return false
            }
        }
        while p < pattern.endIndex, pattern[p] == star { p += 1 }
        return p == pattern.endIndex
    }
}

/// A condition on one argument: a glob, or a regular expression when written `re:…`.
///
/// Regular expressions are compiled only when an argument is tested: the first one costs about 2 ms
/// (ICU loading), which the hook should not pay for commands that never reach such a condition.
public enum ArgumentMatcher: Sendable {
    case glob(Glob)
    case regex(String)

    public static let regexPrefix: String = "re:"

    /// Parses one condition; with `checkingSyntax`, an invalid regular expression throws.
    public static func parse(_ text: String, checkingSyntax: Bool = true) throws(RuleFormatError) -> ArgumentMatcher {
        guard text.hasPrefix(regexPrefix) else { return .glob(Glob(text)) }
        let source: String = String(text.dropFirst(regexPrefix.count))
        guard !source.isEmpty else { throw RuleFormatError("empty regular expression") }
        if checkingSyntax, compile(source) == nil {
            throw RuleFormatError("invalid regular expression \(source.debugDescription)")
        }
        return .regex(source)
    }

    /// Compiles a regular expression anchored to match the whole argument.
    private static func compile(_ source: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: "^(?:" + source + ")$")
    }

    /// Whether the argument satisfies the condition; an invalid regular expression matches nothing.
    public func matches(_ argument: String) -> Bool {
        switch self {
        case .glob(let glob):
            return glob.matches(argument)
        case .regex(let source):
            guard let compiled = ArgumentMatcher.compile(source) else { return false }
            let range: NSRange = NSRange(argument.startIndex..., in: argument)
            return compiled.firstMatch(in: argument, range: range) != nil
        }
    }
}

/// A problem in one value of a rules file.
public struct RuleFormatError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

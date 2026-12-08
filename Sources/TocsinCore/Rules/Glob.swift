import Foundation

/// A shell-style wildcard: `*` matches any run of characters, `?` exactly one, everything else itself.
public struct Glob: Sendable, Hashable {
    public let pattern: String
    /// Whether the pattern has no wildcard at all.
    public let isLiteral: Bool
    private let scalars: [Unicode.Scalar]

    public init(_ pattern: String) {
        self.pattern = pattern
        self.scalars = Array(pattern.unicodeScalars)
        self.isLiteral = !scalars.contains("*") && !scalars.contains("?")
    }

    /// Whether the whole text matches the pattern.
    public func matches(_ text: String) -> Bool {
        if isLiteral { return text == pattern }
        let text: [Unicode.Scalar] = Array(text.unicodeScalars)
        var p: Int = 0
        var t: Int = 0
        var star: Int = -1
        var starText: Int = 0
        while t < text.count {
            if p < scalars.count, scalars[p] == "?" || (scalars[p] != "*" && scalars[p] == text[t]) {
                p += 1
                t += 1
            } else if p < scalars.count, scalars[p] == "*" {
                star = p
                starText = t
                p += 1
            } else if star >= 0 {
                // Let the last star absorb one more character and retry.
                p = star + 1
                starText += 1
                t = starText
            } else {
                return false
            }
        }
        while p < scalars.count, scalars[p] == "*" { p += 1 }
        return p == scalars.count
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

import Foundation

/// An entry of a path list: a location (`/tmp`, `~/.ssh`, `$TMPDIR`) covering itself and everything
/// below it, or a name (`.env`, `*.pem`, `.claude/settings*.json`) matched against the end of any path.
public struct PathPattern: Sendable, Equatable {
    public enum Anchor: String, Sendable, Equatable {
        case root = "/"
        case home = "~"
        case temporary = "$TMPDIR"
    }

    public let source: String
    /// Nil for a name entry.
    public let anchor: Anchor?
    /// One glob per path component; `*` never crosses a `/`.
    public let components: [Glob]

    /// Parses an entry, or throws when it is empty, uses `.`/`..`, `**` or an unknown variable.
    public init(_ source: String) throws(RuleFormatError) {
        self.source = source
        var rest: Substring = Substring(source)
        if rest.hasPrefix("/") {
            anchor = .root
        } else if rest == "~" || rest.hasPrefix("~/") {
            anchor = .home
            rest = rest.dropFirst()
        } else if rest.hasPrefix("$") {
            let variable: Substring = rest.prefix { $0 != "/" }
            switch variable {
            case "$HOME": anchor = .home
            case "$TMPDIR": anchor = .temporary
            default: throw RuleFormatError("unknown variable \(String(variable)) (only $HOME and $TMPDIR)")
            }
            rest = rest.dropFirst(variable.count)
        } else {
            guard !rest.isEmpty else { throw RuleFormatError("empty path") }
            anchor = nil
        }
        if rest.hasSuffix("/") { rest = rest.dropLast() }
        let parts: [Substring] = rest.split(separator: "/", omittingEmptySubsequences: false)
        let components: [Substring] = anchor == nil ? parts : Array(parts.dropFirst())
        for component in components {
            switch component {
            case "": throw RuleFormatError("\(source.debugDescription) has an empty component")
            case ".", "..": throw RuleFormatError("\(source.debugDescription) cannot use . or ..")
            default: if component.contains("**") { throw RuleFormatError("\(source.debugDescription): ** is not supported, * covers one component") }
            }
        }
        self.components = components.map { Glob(String($0)) }
    }

    /// Whether this is a name entry, matched anywhere.
    public var isName: Bool { anchor == nil }
}

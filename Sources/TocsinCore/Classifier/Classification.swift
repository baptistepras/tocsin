import Foundation

/// The result of classifying one tool call.
public struct Classification: Sendable, Equatable {
    /// The highest level among the matches (orange is decided later, by the always-allow list).
    public var level: Level
    public var matches: [RuleMatch]
    public var journal: Journal
    public var project: Project
    /// A command ran through `sudo` or `doas` (recorded in the log, not a level by itself).
    public var usesSudo: Bool
    public var runsInBackground: Bool
    /// The "always allow" entries that made this call orange (empty otherwise).
    public var allowedBy: [String] = []

    /// Matches at the given level.
    public func matches(at level: Level) -> [RuleMatch] {
        matches.filter { $0.level == level }
    }

    /// Whether a rule matched.
    public func matched(_ ruleID: String) -> Bool {
        matches.contains { $0.ruleID == ruleID }
    }
}

/// One reason for a level: which rule, which token, and an optional note for the banner.
public struct RuleMatch: Sendable, Equatable, Hashable {
    public var ruleID: String
    public var level: Level
    /// The words to highlight, for example `rm`, `git push` or `~/.zshrc`.
    public var culprit: String
    /// For example "may read secrets" or "dynamic command, not analyzable".
    public var note: String?
    /// Locked rules (tool protection) can never be always-allowed.
    public var isLocked: Bool

    public init(ruleID: String, level: Level, culprit: String, note: String? = nil, isLocked: Bool = false) {
        self.ruleID = ruleID
        self.level = level
        self.culprit = culprit
        self.note = note
        self.isLocked = isLocked
    }
}

/// Which journal an event belongs to.
public enum Journal: String, Sendable, Equatable {
    /// Shell commands.
    case commands
    /// File edits and web access.
    case filesAndWeb = "files-and-web"
    /// Ordinary reads and other tools are not journaled (too noisy), unless something matched.
    case none
}

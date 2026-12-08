/// Alert level of an event, from least to most serious.
public enum Level: String, Codable, Sendable, CaseIterable, Comparable {
    case normal
    case yellow
    case orange
    case red

    /// Position in the precedence order red > orange > yellow > normal.
    public var rank: Int {
        switch self {
        case .normal: 0
        case .yellow: 1
        case .orange: 2
        case .red: 3
        }
    }

    /// Orders levels by precedence, so `max()` gives the level that wins.
    public static func < (lhs: Level, rhs: Level) -> Bool {
        lhs.rank < rhs.rank
    }
}

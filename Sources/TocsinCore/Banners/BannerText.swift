import Foundation

/// The one-line text of a banner, with its culprit (SPEC 7.1).
public enum BannerText {
    /// What a call ran or touched: the command, else the file, URL or search, after the tool's name.
    public static func subject(of entry: JournalEntry) -> String {
        if let command = entry.command { return command }
        let target: String? = entry.filePath ?? entry.url ?? entry.query
        return target.map { entry.toolName + " " + $0 } ?? entry.toolName
    }

    /// The words to highlight: those of the first rule at the call's level, else of the first rule. For an orange
    /// call, the red rules that "always allow" covered.
    public static func culprit(of entry: JournalEntry) -> String? {
        let rules: [LoggedRule] = entry.rules ?? []
        let level: Level = entry.level == .orange ? .red : entry.level
        return (rules.first { $0.level == level } ?? rules.first).map(\.culprit)
    }

    /// The text on one line, with line breaks shown as ⏎. When the culprit lies more than `maxStart` characters in,
    /// the text starts `lead` characters before it, after "…", so cutting the end keeps it in sight. Returns where
    /// the culprit is, or nil when it is not in the text (a script finding such as `train.py:42 rm`).
    public static func excerpt(_ text: String, culprit: String?, lead: Int = 24,
                               maxStart: Int = 40) -> (text: String, culprit: Range<String.Index>?) {
        var line: String = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .replacingOccurrences(of: "\t", with: " ")
        guard let culprit, !culprit.isEmpty, var range = line.range(of: culprit) else { return (line, nil) }
        let offset: Int = line.distance(from: line.startIndex, to: range.lowerBound)
        if offset > maxStart {
            let start: String.Index = line.index(range.lowerBound, offsetBy: -lead)
            let length: Int = culprit.count
            line = "…" + line[start...]
            let lower: String.Index = line.index(line.startIndex, offsetBy: lead + 1)
            range = lower..<line.index(lower, offsetBy: length)
        }
        return (line, range)
    }
}

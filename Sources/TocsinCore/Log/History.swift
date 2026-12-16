import Foundation

extension CallRecord {
    /// What the call ran or touched: the command, file, URL or query, else the tool's name.
    public var target: String {
        let entry: JournalEntry = entry
        return entry.command ?? entry.filePath ?? entry.url ?? entry.query ?? entry.toolName
    }
}

/// The history's filters (SPEC 9): levels, project, session, a date range and a text search.
public struct HistoryFilter: Sendable, Equatable {
    public var levels: Set<Level> = Set(Level.allCases)
    /// Only calls in this project root; nil for every project.
    public var projectRoot: String?
    /// Only calls of this Claude Code session; nil for every session.
    public var sessionID: String?
    /// Calls at or after this date.
    public var from: Date?
    /// Calls before this date.
    public var until: Date?
    /// Words that must all appear, in any case and with or without accents.
    public var text: String = ""

    public init() {}

    /// Whether no filter is set.
    public var isEmpty: Bool { self == HistoryFilter() }

    public func matches(_ record: CallRecord) -> Bool {
        let entry: JournalEntry = record.entry
        guard levels.contains(record.level) else { return false }
        if let projectRoot, entry.projectRoot != projectRoot { return false }
        if let sessionID, entry.sessionID != sessionID { return false }
        if let from, record.timestamp < from { return false }
        if let until, record.timestamp >= until { return false }
        let words: [Substring] = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let haystack: String = HistoryFilter.searchText(record)
        return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// Everything the text search looks in.
    static func searchText(_ record: CallRecord) -> String {
        let entry: JournalEntry = record.entry
        var parts: [String] = [record.target, entry.toolName]
        parts += [entry.description, entry.projectName, entry.cwd].compactMap { $0 }
        for rule in entry.rules ?? [] { parts += [rule.ruleID, rule.culprit] }
        return parts.joined(separator: "\n")
    }
}

/// The history as CSV or Markdown, for the calls the filters keep (SPEC 9).
public enum HistoryExport {
    public static let columns: [String] = ["time", "level", "project", "session", "tool", "target", "rules", "decision",
                                           "exit_code", "description"]

    /// One line per call, quoted as RFC 4180 says. A cell that a spreadsheet would run as a formula starts with `'`.
    public static func csv(_ records: [CallRecord], headers: [String] = columns, timeZone: TimeZone = .current) -> String {
        var lines: [String] = [headers.map(csvCell).joined(separator: ",")]
        for record in records {
            lines.append(fields(record, timeZone: timeZone).map(csvCell).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A title and one table row per call.
    public static func markdown(_ records: [CallRecord], title: String, headers: [String] = columns,
                                timeZone: TimeZone = .current) -> String {
        var lines: [String] = ["# " + title, ""]
        lines.append("| " + headers.map(markdownCell).joined(separator: " | ") + " |")
        lines.append("|" + String(repeating: " --- |", count: headers.count))
        for record in records {
            let values: [String] = fields(record, timeZone: timeZone)
            var cells: [String] = values.map(markdownCell)
            // The target reads best as code, unless it spans lines, which a code span cannot hold
            let target: String = values[5]
            if !target.isEmpty, !target.contains(where: \.isNewline) { cells[5] = codeSpan(markdownCell(target)) }
            lines.append("| " + cells.joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The values of the columns, in order.
    static func fields(_ record: CallRecord, timeZone: TimeZone) -> [String] {
        let entry: JournalEntry = record.entry
        let formatter: ISO8601DateFormatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        let rules: String = (entry.rules ?? []).map { "\($0.ruleID): \($0.culprit)" }.joined(separator: "; ")
        var decision: String = record.decision?.decision?.rawValue ?? ""
        if let source = record.decision?.decisionSource, source == .protectionsOff { decision += " (\(source.rawValue))" }
        return [formatter.string(from: record.timestamp), record.level.rawValue, entry.projectName ?? "", entry.sessionID ?? "",
                entry.toolName, record.target, rules, decision, record.post?.exitCode.map(String.init) ?? "", entry.description ?? ""]
    }

    static func csvCell(_ value: String) -> String {
        var text: String = value
        if let first = text.first, "=+-@\t\r".contains(first) { text = "'" + text }
        guard text.contains(where: { ",\"\n\r".contains($0) }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func markdownCell(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    /// A code span that survives backticks inside the text.
    static func codeSpan(_ text: String) -> String {
        guard text.contains("`") else { return "`" + text + "`" }
        return "`` " + text + " ``"
    }
}

import AppKit
import SwiftUI
import TocsinCore

/// Claude's last message before a call, read from the transcript when the details open (SPEC 3.4).
enum ClaudeMessage: Equatable {
    case loading
    case found(String)
    case notFound
}

/// Everything about a call (SPEC 7.2): the full command, the rules and their culprits (with file and line for a
/// script finding), Claude's description and last message, and where and when it ran.
struct CallDetails: View {
    let entry: JournalEntry
    let message: ClaudeMessage?
    let colors: LevelColors
    let localizer: Localizer
    /// In a banner, the details scroll inside a fixed height; in a history row, they take the room they need.
    let scrolls: Bool

    var body: some View {
        if scrolls {
            ScrollView { content }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
        } else {
            content
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            section(localizer.tr("details.command")) {
                HStack(alignment: .top) {
                    SelectableText(text: BannerText.subject(of: entry), font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                    Spacer(minLength: 4)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(BannerText.subject(of: entry), forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc").font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(localizer.tr("details.copy"))
                }
            }
            if let rules = entry.rules, !rules.isEmpty {
                section(localizer.tr("details.rules")) {
                    ForEach(Array(rules.enumerated()), id: \.offset) { _, rule in
                        RuleRow(rule: rule, colors: colors, localizer: localizer)
                    }
                }
            }
            if let description = entry.description, !description.isEmpty {
                section(localizer.tr("details.description")) {
                    SelectableText(text: description)
                }
            }
            if let message {
                section(localizer.tr("details.message")) {
                    switch message {
                    case .loading:
                        ProgressView().controlSize(.small)
                    case .found(let text):
                        SelectableText(text: text)
                    case .notFound:
                        Text(localizer.tr("details.message.none")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 3) {
                if let project = entry.projectName { field(localizer.tr("details.project"), project) }
                if let cwd = entry.cwd { field(localizer.tr("details.folder"), cwd, monospaced: true) }
                if let session = entry.sessionID { field(localizer.tr("details.session"), String(session.prefix(8)), monospaced: true) }
                if let agent = entry.agentType ?? entry.agentID { field(localizer.tr("details.subagent"), agent) }
                field(localizer.tr("details.time"), entry.timestamp.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: localizer.locale)))
                if entry.runInBackground == true { field(localizer.tr("details.background"), localizer.tr("details.yes")) }
                if entry.sudo == true { field(localizer.tr("details.sudo"), localizer.tr("details.yes")) }
                if let mode = entry.permissionMode { field(localizer.tr("details.mode"), mode, monospaced: true) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .textSelection(.enabled)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func field(_ name: String, _ value: String, monospaced: Bool = false) -> some View {
        GridRow {
            Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.system(size: 11, design: monospaced ? .monospaced : .default))
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }
}

/// One rule matched: its level as a dot, id, the words it caught, its note, and whether tool protection locks it.
private struct RuleRow: View {
    let rule: LoggedRule
    let colors: LevelColors
    let localizer: Localizer

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Circle().fill(Color(level: rule.level, colors: colors)).frame(width: 7, height: 7)
                Text(verbatim: rule.ruleID).font(.system(size: 11, design: .monospaced))
                Text(verbatim: rule.culprit).font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
            if let note = rule.note {
                Text(verbatim: note).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if rule.locked == true {
                Text(localizer.tr("details.locked")).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }
}

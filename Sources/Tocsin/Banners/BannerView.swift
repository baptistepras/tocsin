import AppKit
import SwiftUI
import TocsinCore

/// One banner (SPEC 7.1): a strip of the level's color, the project and tool, the command on one line with its
/// culprit highlighted, and the buttons. Grey once a red call no longer waits.
struct BannerView: View {
    let id: String
    let center: BannerCenter

    var body: some View {
        if let banner = center.queue.banner(id), let content = center.contents[id] {
            Card(banner: banner, entry: content.entry, isExpanded: center.expanded.contains(id), center: center)
        }
    }
}

private struct Card: View {
    let banner: BannerQueue.Banner
    let entry: JournalEntry
    let isExpanded: Bool
    let center: BannerCenter

    private var localizer: Localizer { center.model.localizer }

    private var isGrey: Bool {
        if case .grey = banner.state { return true }
        return false
    }

    private var color: Color {
        if isGrey { return .gray }
        let colors: LevelColors = center.model.settings.banners.colors
        switch banner.level {
        case .red: return Color(hex: colors.red)
        case .orange: return Color(hex: colors.orange)
        case .yellow: return Color(hex: colors.yellow)
        case .normal: return .gray
        }
    }

    var body: some View {
        let culprit: String? = BannerText.culprit(of: entry)
        let line = BannerText.excerpt(BannerText.subject(of: entry), culprit: culprit)
        HStack(spacing: 0) {
            Rectangle().fill(color).frame(width: 6)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: title).font(.headline).lineLimit(1)
                    if line.culprit == nil, let culprit {
                        Text(highlighted(culprit, range: culprit.startIndex..<culprit.endIndex))
                            .font(.system(.callout, design: .monospaced))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    status
                    Button {
                        center.close(banner.id)
                    } label: {
                        Image(systemName: "xmark").font(.caption.bold())
                    }
                    .buttonStyle(.borderless)
                    .help(localizer.tr("banner.close"))
                }
                Text(highlighted(line.text, range: line.culprit))
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if isExpanded {
                    Details(entry: entry, localizer: localizer)
                }
                Spacer(minLength: 0)
                HStack {
                    Button(isExpanded ? localizer.tr("banner.less") : localizer.tr("banner.details")) {
                        center.toggleDetails(banner.id)
                    }
                    Spacer()
                    if banner.isWaiting {
                        Button(localizer.tr("banner.deny")) { center.answer(banner.id, allow: false) }
                        Button(localizer.tr("banner.allow")) { center.answer(banner.id, allow: true) }
                            .buttonStyle(.borderedProminent)
                            .tint(color)
                    }
                }
                .controlSize(.small)
            }
            .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(color.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.5)))
        .environment(\.locale, Locale(identifier: center.model.language.rawValue))
    }

    private var title: String {
        let source: String = entry.agentType.map { "\(entry.toolName) (\($0))" } ?? entry.toolName
        return [entry.projectName, source].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var status: some View {
        switch banner.state {
        case .waiting(let deadline):
            if deadline > Date() {
                Text(timerInterval: Date()...deadline, countsDown: true)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        case .grey(.timedOut):
            Text(localizer.tr("banner.terminal")).foregroundStyle(.secondary)
        case .grey(.hookGone):
            Text(localizer.tr("banner.gone")).foregroundStyle(.secondary)
        case .informing:
            EmptyView()
        }
    }

    private func highlighted(_ text: String, range: Range<String.Index>?) -> AttributedString {
        guard let range else { return AttributedString(text) }
        var hit: AttributedString = AttributedString(String(text[range]))
        hit.backgroundColor = color.opacity(0.35)
        hit.inlinePresentationIntent = .stronglyEmphasized
        return AttributedString(String(text[..<range.lowerBound])) + hit + AttributedString(String(text[range.upperBound...]))
    }
}

/// The full call, until step 6.4 brings the details view: command, rules, Claude's description, folder.
private struct Details: View {
    let entry: JournalEntry
    let localizer: Localizer

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: BannerText.subject(of: entry))
                    .font(.system(.callout, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
                if let rules = entry.rules, !rules.isEmpty {
                    Text(localizer.tr("banner.rules")).font(.caption.bold())
                    ForEach(Array(rules.enumerated()), id: \.offset) { _, rule in
                        Text(verbatim: "\(rule.ruleID): \(rule.culprit)" + (rule.note.map { " (\($0))" } ?? ""))
                            .font(.system(.caption, design: .monospaced))
                    }
                }
                if let description = entry.description {
                    Text(localizer.tr("banner.description")).font(.caption.bold())
                    Text(verbatim: description).font(.caption)
                }
                if let cwd = entry.cwd {
                    Text(localizer.tr("banner.folder")).font(.caption.bold())
                    Text(verbatim: cwd).font(.system(.caption, design: .monospaced))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: BannerCenter.detailsHeight - 8)
    }
}

/// The "+3 pending" line under the stack.
struct PendingView: View {
    let center: BannerCenter

    var body: some View {
        Text(center.model.localizer.tr("banner.pending", center.queue.hiddenCount))
            .font(.callout)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(Capsule())
    }
}

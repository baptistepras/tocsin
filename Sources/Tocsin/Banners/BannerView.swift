import AppKit
import SwiftUI
import TocsinCore

/// One banner (SPEC 7.1), in the manner of a macOS notification: a rounded card ringed inside by a thin line of the
/// level's color, with an icon tile in that color, the project and tool above the command, the culprit highlighted in it, and the buttons below. Grey once a
/// red call no longer waits. The close button shows under the pointer.
struct BannerView: View {
    let id: String
    let center: BannerCenter

    var body: some View {
        if let banner = center.queue.banner(id), let content = center.contents[id] {
            Card(banner: banner, entry: content.entry, isExpanded: center.expanded.contains(id),
                 isHovered: center.hovered.contains(id), center: center)
        }
    }
}

private struct Card: View {
    let banner: BannerQueue.Banner
    let entry: JournalEntry
    let isExpanded: Bool
    let isHovered: Bool
    let center: BannerCenter

    private var localizer: Localizer { center.model.localizer }

    private var greyReason: BannerQueue.GreyReason? {
        if case .grey(let reason) = banner.state { return reason }
        return nil
    }

    private var color: Color {
        if greyReason != nil { return Color(nsColor: .systemGray) }
        let colors: LevelColors = center.model.settings.banners.colors
        switch banner.level {
        case .red: return Color(hex: colors.red)
        case .orange: return Color(hex: colors.orange)
        case .yellow: return Color(hex: colors.yellow)
        case .normal: return Color(nsColor: .systemGray)
        }
    }

    /// Dark text on yellow, white on the others.
    private var onColor: Color {
        banner.level == .yellow && greyReason == nil ? Color.black.opacity(0.75) : .white
    }

    private var symbol: String {
        switch greyReason {
        case .timedOut: return "terminal.fill"
        case .hookGone: return "minus"
        case nil: break
        }
        switch banner.level {
        case .red: return "hand.raised.fill"
        case .orange: return "checkmark.shield.fill"
        case .yellow: return "eye.fill"
        case .normal: return "info"
        }
    }

    /// What allowing can do, for each kind of locked rule.
    private func warningText(_ warning: ProtectionWarning) -> String {
        switch warning {
        case .toolProtection: localizer.tr("allow.warning.tool-protection")
        case .stopsTocsin: localizer.tr("allow.warning.stops-tocsin")
        case .permanent: localizer.tr("allow.warning.permanent")
        case .persistence: localizer.tr("allow.warning.persistence")
        }
    }

    var body: some View {
        let culprit: String? = BannerText.culprit(of: entry)
        let line = BannerText.excerpt(BannerText.subject(of: entry), culprit: culprit)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(color.gradient)
                    .frame(width: 32, height: 32)
                    .overlay(Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(onColor))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if line.culprit == nil, let culprit {
                            Text(highlighted(culprit, range: culprit.startIndex..<culprit.endIndex))
                                .font(.system(size: 11, design: .monospaced))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        status
                        if isHovered {
                            Button {
                                center.close(banner.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                                    .background(Circle().fill(Color.primary.opacity(0.08)))
                            }
                            .buttonStyle(.plain)
                            .help(localizer.tr("banner.close"))
                        }
                    }
                    .frame(height: 16)
                    SelectableText(text: line.text, font: .monospacedSystemFont(ofSize: 13, weight: .regular),
                                   highlight: line.culprit, highlightColor: NSColor(highlightTint), singleLine: true)
                }
            }
            if isExpanded {
                CallDetails(entry: entry, message: center.model.messages[banner.id], colors: center.model.settings.banners.colors,
                            localizer: localizer, scrolls: true)
                    .frame(height: BannerCenter.detailsHeight - 12)
                    .padding(.top, 10)
            }
            if banner.isWaiting, center.confirming.contains(banner.id) {
                ForEach(entry.protectionWarnings, id: \.self) { warning in
                    Label {
                        Text(warningText(warning))
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color)
                    }
                    .font(.system(size: 11))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.opacity(0.12)))
                    .padding(.top, 8)
                    .padding(.leading, 42)
                }
            }
            if banner.isWaiting, let scope = center.choosing[banner.id] {
                AllowScopeChooser(entry: entry, selection: scope, color: color, localizer: localizer) { chosen in
                    center.chooseScope(banner.id, chosen)
                }
                .padding(.top, 10)
                .padding(.leading, 42)
            }
            Spacer(minLength: 6)
            if let state = center.model.processes.states[banner.id] {
                StopResult(state: state, color: color, localizer: localizer,
                           choose: { center.model.processes.choose(banner.id, $0) },
                           force: { center.model.processes.force(banner.id) })
                    .padding(.leading, 42)
                    .padding(.bottom, 4)
            }
            if let note = center.notes[banner.id] {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 42)
                    .padding(.bottom, 4)
            }
            buttons
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        // A thin line of the level's color, set a little inside the edge
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color.opacity(0.75), lineWidth: 1.5).padding(4))
        .environment(\.locale, Locale(identifier: center.model.language.rawValue))
    }

    /// Details on the left; on the right, what the banner can do: answer a red call, confirm its "Always allow"
    /// scope, or revoke an orange call's entries.
    private var buttons: some View {
        HStack(spacing: 8) {
            link(isExpanded ? localizer.tr("banner.less") : localizer.tr("banner.details"),
                 symbol: isExpanded ? "chevron.up" : "chevron.down") {
                center.toggleDetails(banner.id)
            }
            if banner.isWaiting, center.choosing[banner.id] == nil, entry.canAlwaysAllow {
                link(localizer.tr("banner.always"), symbol: nil) { center.beginAlwaysAllow(banner.id) }
            }
            Spacer(minLength: 4)
            if !banner.isWaiting, greyReason == nil, center.model.processes.states[banner.id] == nil,
               center.model.tracker.canStop(center.model.events.log.record(id: entry.id), entry: entry) {
                Button(localizer.tr("process.stop")) { center.stopProcess(banner.id) }
                    .buttonStyle(PillButtonStyle(fill: Color.primary.opacity(0.08), text: .primary))
            }
            if banner.isWaiting {
                if center.confirming.contains(banner.id) {
                    Button(localizer.tr("banner.cancel")) { center.cancelAllow(banner.id) }
                        .buttonStyle(PillButtonStyle(fill: Color.primary.opacity(0.08), text: .primary))
                    Button(localizer.tr("banner.allow-anyway")) { center.confirmAllow(banner.id) }
                        .buttonStyle(PillButtonStyle(fill: color, text: onColor))
                } else if center.choosing[banner.id] != nil {
                    Button(localizer.tr("banner.cancel")) { center.cancelAlwaysAllow(banner.id) }
                        .buttonStyle(PillButtonStyle(fill: Color.primary.opacity(0.08), text: .primary))
                    Button(localizer.tr("banner.always.confirm")) { center.confirmAlwaysAllow(banner.id) }
                        .buttonStyle(PillButtonStyle(fill: color, text: onColor))
                } else {
                    Button(localizer.tr("banner.deny")) { center.answer(banner.id, allow: false) }
                        .buttonStyle(PillButtonStyle(fill: Color.primary.opacity(0.08), text: .primary))
                    Button(localizer.tr("banner.allow")) { center.answer(banner.id, allow: true) }
                        .buttonStyle(PillButtonStyle(fill: color, text: onColor))
                }
            } else if banner.level == .orange, greyReason == nil, !(entry.allowedBy ?? []).isEmpty {
                if center.revoked.contains(banner.id) {
                    Label(localizer.tr("banner.revoked"), systemImage: "checkmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Button(localizer.tr("banner.revoke")) { center.revoke(banner.id) }
                        .buttonStyle(PillButtonStyle(fill: Color.primary.opacity(0.08), text: .primary))
                }
            }
        }
    }

    private func link(_ title: String, symbol: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                if let symbol { Image(systemName: symbol).font(.system(size: 8, weight: .bold)) }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var title: String {
        let source: String = entry.agentType.map { "\(entry.toolName) · \($0)" } ?? entry.toolName
        return ([entry.projectName, source].compactMap { $0 }).joined(separator: " · ")
    }

    @ViewBuilder private var status: some View {
        Group {
            switch banner.state {
            case .waiting(let deadline):
                if deadline > Date() {
                    Text(timerInterval: Date()...deadline, countsDown: true).monospacedDigit()
                }
            case .grey(.timedOut):
                Text(localizer.tr("banner.terminal"))
            case .grey(.hookGone):
                Text(localizer.tr("banner.gone"))
            case .informing:
                if banner.level == .red { Text(localizer.tr("banner.not-blocked")) }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    /// The soft tint of the level's color behind a culprit.
    private var highlightTint: Color {
        color.opacity(banner.level == .yellow ? 0.35 : 0.2)
    }

    /// The culprit in bold, on a soft tint of the level's color.
    private func highlighted(_ text: String, range: Range<String.Index>?) -> AttributedString {
        guard let range else { return AttributedString(text) }
        var hit: AttributedString = AttributedString(String(text[range]))
        hit.backgroundColor = highlightTint
        hit.inlinePresentationIntent = .stronglyEmphasized
        return AttributedString(String(text[..<range.lowerBound])) + hit + AttributedString(String(text[range.upperBound...]))
    }
}

/// A small capsule button, as in notifications.
struct PillButtonStyle: ButtonStyle {
    let fill: Color
    let text: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(text)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .fixedSize()
            .background(Capsule().fill(fill))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// The "+3 pending" pill under the stack.
struct PendingView: View {
    let center: BannerCenter

    var body: some View {
        Text(center.model.localizer.tr("banner.pending", center.queue.hiddenCount))
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

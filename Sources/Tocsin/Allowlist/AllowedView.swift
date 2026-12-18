import SwiftUI
import TocsinCore

/// Every "Always allow" entry (SPEC 6): what it covers, where, since when, how often it was used, and Revoke.
struct AllowedView: View {
    let model: AppModel
    @State private var loaded: Loaded<Allowlist>?
    @State private var problem: String?

    var body: some View {
        let localizer: Localizer = model.localizer
        let entries: [AllowEntry] = (loaded?.value.entries ?? []).sorted { $0.createdAt > $1.createdAt }
        List {
            if let issue = loaded?.issue {
                Label(localizer.tr("allow.damaged", issue), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            if loaded != nil, entries.isEmpty {
                Text(localizer.tr("allowed.empty")).foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                AllowedRow(entry: entry, localizer: localizer) { revoke(entry, localizer: localizer) }
            }
        }
        .task(id: model.allowlist.revision) { loaded = model.allowlist.load() }
    }

    private func revoke(_ entry: AllowEntry, localizer: Localizer) {
        switch model.allowlist.revoke([entry.id]) {
        case .success:
            problem = nil
        case .failure(.damaged(let reason)):
            problem = localizer.tr("allow.damaged", reason)
        case .failure(.notSaved(let reason)):
            problem = localizer.tr("allow.not-saved", reason)
        case .failure(.refused):
            problem = localizer.tr("allow.refused")
        }
        loaded = model.allowlist.load()
    }
}

private struct AllowedRow: View {
    let entry: AllowEntry
    let localizer: Localizer
    let revoke: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if entry.scope == .exactCommand, let command = entry.command {
                    Text(verbatim: command)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Text(scope).foregroundStyle(entry.scope == .exactCommand ? .secondary : .primary)
                if let reasons = entry.reasons, !reasons.isEmpty {
                    Text(verbatim: reasons.map { "\($0.ruleID) \($0.culprit)" }.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(usage).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(localizer.tr("banner.revoke"), action: revoke)
        }
        .padding(.vertical, 3)
    }

    private var project: String {
        entry.projectRoot.map(PathTools.lastComponent) ?? ""
    }

    private var scope: String {
        let rule: String = entry.ruleID ?? ""
        switch entry.scope {
        case .exactCommand: return localizer.tr("allow.scope.exact", project)
        case .ruleInProject: return localizer.tr("allow.scope.rule-project", rule, project)
        case .ruleEverywhere: return localizer.tr("allow.scope.rule-everywhere", rule)
        }
    }

    private var usage: String {
        let created: String = entry.createdAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: localizer.locale))
        guard let last = entry.lastUsedAt else { return localizer.tr("allowed.usage.never", created) }
        return localizer.tr("allowed.usage", count: entry.useCount, created, entry.useCount, last.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: localizer.locale)))
    }
}

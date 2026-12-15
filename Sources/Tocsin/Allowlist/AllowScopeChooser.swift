import SwiftUI
import TocsinCore

/// The scope of "Always allow…" (SPEC 6), shown inside the red banner: this exact command in this project, selected
/// first as the most prudent, this rule in this project, or this rule everywhere.
struct AllowScopeChooser: View {
    let entry: JournalEntry
    let selection: AllowScope
    let color: Color
    let localizer: Localizer
    let choose: (AllowScope) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(localizer.tr("allow.title")).font(.system(size: 11, weight: .semibold))
            ForEach(AllowScope.allCases, id: \.self) { scope in
                Button {
                    choose(scope)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: scope == selection ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(scope == selection ? color : .secondary)
                        Text(label(scope)).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func label(_ scope: AllowScope) -> String {
        let project: String = entry.projectName ?? "?"
        let rules: [RuleMatch] = entry.redMatches
        let ids: [String] = rules.map(\.ruleID).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        let single: Bool = ids.count == 1
        let named: String = single ? "\(ids[0]) (\(rules[0].culprit))" : ids.joined(separator: ", ")
        switch scope {
        case .exactCommand:
            return localizer.tr("allow.scope.exact", project)
        case .ruleInProject:
            return single ? localizer.tr("allow.scope.rule-project", named, project) : localizer.tr("allow.scope.rules-project", named, project)
        case .ruleEverywhere:
            return single ? localizer.tr("allow.scope.rule-everywhere", named) : localizer.tr("allow.scope.rules-everywhere", named)
        }
    }
}

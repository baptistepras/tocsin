import SwiftUI
import TocsinCore

/// The rules editor (SPEC 10.3): test a command, simple rules in Red, Yellow and Normal columns, smart rules, how
/// much of the scripts is read, and the safe and secret paths. Changes stay in a draft until saved.
struct RulesView: View {
    let model: AppModel
    /// A command tested on appearance, for the debug snapshot.
    var sampleCommand: String?
    @State private var search: String = ""
    @State private var confirmReset: Bool = false

    var body: some View {
        let localizer: Localizer = model.localizer
        let store: RulesStore = model.rules
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header(store: store, localizer: localizer)
                    CommandTestView(model: model, sampleCommand: sampleCommand)
                    simpleRules(store: store, localizer: localizer)
                    SmartRulesList(model: model)
                    ScriptLimitsView(model: model)
                    paths(localizer: localizer)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if store.hasChanges || !store.issues.isEmpty {
                Divider()
                saveBar(store: store, localizer: localizer)
            }
        }
        .task { store.load() }
        .confirmationDialog(localizer.tr("rules.reset.confirm"), isPresented: $confirmReset) {
            Button(localizer.tr("rules.reset.action"), role: .destructive) { store.resetToDefaults() }
        } message: {
            Text(localizer.tr("rules.reset.message"))
        }
    }

    @ViewBuilder
    private func header(store: RulesStore, localizer: Localizer) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(store.hasFile ? localizer.tr("rules.source.file") : localizer.tr("rules.source.defaults"))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(localizer.tr("rules.reset")) { confirmReset = true }
                .disabled(!store.hasFile && store.draft.isDefault)
        }
        if let issue = store.fileIssue {
            Label(localizer.tr("rules.file-issue", issue), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
        if let problem = store.problem {
            Label(localizer.tr("rules.save-failed", problem), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func simpleRules(store: RulesStore, localizer: Localizer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: localizer.tr("rules.simple"), hint: localizer.tr("rules.simple.hint"))
            TextField(localizer.tr("rules.search"), text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
            HStack(alignment: .top, spacing: 12) {
                ForEach(RuleDraft.levels, id: \.self) { level in
                    RuleColumn(model: model, level: level,
                               rules: store.draft.simpleRules(at: level).filter { matches($0, localizer: localizer) },
                               locked: level == .red ? LockedRules.simpleRules.filter { matches($0, localizer: localizer) } : [])
                }
            }
        }
    }

    private func matches(_ rule: SimpleRule, localizer: Localizer) -> Bool {
        let query: String = search.trimmingCharacters(in: .whitespaces)
        if query.isEmpty { return true }
        return [rule.pattern, rule.id, localizer.ruleDescription(id: rule.id, rule.description)].contains {
            $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private func paths(localizer: Localizer) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle(title: localizer.tr("rules.paths"), hint: nil)
            PathListEditor(model: model, list: .safe, title: localizer.tr("rules.paths.safe"), hint: localizer.tr("rules.paths.safe.hint"))
            PathListEditor(model: model, list: .secret, title: localizer.tr("rules.paths.secret"), hint: localizer.tr("rules.paths.secret.hint"))
            PathListEditor(model: model, list: .secretExceptions, title: localizer.tr("rules.paths.exceptions"),
                           hint: localizer.tr("rules.paths.exceptions.hint"))
        }
    }

    private func saveBar(store: RulesStore, localizer: Localizer) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if store.issues.isEmpty {
                Text(localizer.tr("rules.unsaved")).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Label(localizer.tr("rules.issues"), systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    ForEach(Array(store.issues.prefix(3).enumerated()), id: \.offset) { _, issue in
                        Text(verbatim: issue.description).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            Spacer()
            Button(localizer.tr("rules.discard")) { store.discard() }
                .disabled(!store.hasChanges)
            Button(localizer.tr("rules.save")) { store.save() }
                .keyboardShortcut("s")
                .buttonStyle(.borderedProminent)
                .disabled(!store.hasChanges || !store.issues.isEmpty || store.fileIssue != nil)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

/// A section's title and an optional explanation under it.
struct SectionTitle: View {
    let title: String
    let hint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.title3.bold())
            if let hint {
                Text(hint).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One level's simple rules, as chips that can be dragged to another column; the red column ends with the locked rules.
private struct RuleColumn: View {
    let model: AppModel
    let level: Level
    let rules: [SimpleRule]
    let locked: [SimpleRule]
    @State private var isTargeted: Bool = false
    @State private var isAdding: Bool = false

    var body: some View {
        let localizer: Localizer = model.localizer
        let color: Color = Color(level: level, colors: model.settings.banners.colors)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(localizer.levelName(level)).font(.headline)
                Text(verbatim: "\(rules.count)").foregroundStyle(.secondary)
                Spacer()
                Button { isAdding = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help(localizer.tr("rules.add"))
                    .popover(isPresented: $isAdding, arrowEdge: .bottom) {
                        AddRuleForm(model: model, level: level) { isAdding = false }
                    }
            }
            FlowLayout(spacing: 5) {
                ForEach(rules, id: \.id) { rule in
                    RuleChip(model: model, rule: rule, isLocked: false)
                }
            }
            if !locked.isEmpty {
                Text(localizer.tr("rules.locked")).font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                FlowLayout(spacing: 5) {
                    ForEach(locked, id: \.id) { rule in
                        RuleChip(model: model, rule: rule, isLocked: true)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(isTargeted ? 0.2 : 0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(isTargeted ? 0.8 : 0.25)))
        .dropDestination(for: String.self) { ids, _ in
            var moved: Bool = false
            for id in ids { moved = model.rules.draft.move(id, to: level) || moved }
            return moved
        } isTargeted: { isTargeted = $0 }
    }
}

/// A simple rule: its pattern, the description on hover, and its details on click.
private struct RuleChip: View {
    let model: AppModel
    let rule: SimpleRule
    let isLocked: Bool
    @State private var isShowing: Bool = false

    var body: some View {
        let color: Color = Color(level: rule.level, colors: model.settings.banners.colors)
        let chip = HStack(spacing: 3) {
            if isLocked { Image(systemName: "lock.fill").font(.system(size: 8)) }
            Text(verbatim: rule.pattern).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            if rule.anyArgument != nil || rule.everyArgument != nil || rule.exact == true {
                Text(verbatim: "…").foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.18)))
        .overlay(Capsule().strokeBorder(color.opacity(0.45)))
        .contentShape(Capsule())
        .help(model.localizer.ruleDescription(id: rule.id, rule.description))
        .onTapGesture { isShowing = true }
        .popover(isPresented: $isShowing, arrowEdge: .bottom) {
            RuleDetails(model: model, rule: rule, isLocked: isLocked) { isShowing = false }
        }
        if isLocked {
            chip
        } else {
            chip.draggable(rule.id)
        }
    }
}

/// What a simple rule matches, with its level and Delete, or why it cannot be changed.
private struct RuleDetails: View {
    let model: AppModel
    let rule: SimpleRule
    let isLocked: Bool
    let close: () -> Void

    var body: some View {
        let localizer: Localizer = model.localizer
        VStack(alignment: .leading, spacing: 9) {
            Text(localizer.ruleDescription(id: rule.id, rule.description)).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: rule.id).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            field(localizer.tr("rules.pattern"), rule.pattern)
            if let values = rule.anyArgument { field(localizer.tr("rules.any-argument"), values.joined(separator: "   ")) }
            if let values = rule.everyArgument { field(localizer.tr("rules.every-argument"), values.joined(separator: "   ")) }
            if rule.exact == true { Text(localizer.tr("rules.exact")).font(.callout) }
            if rule.skipInfoOnly == true { Text(localizer.tr("rules.skip-info")).font(.callout).foregroundStyle(.secondary) }
            Divider()
            if isLocked {
                Label(localizer.tr("rules.locked.hint"), systemImage: "lock.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker(localizer.tr("rules.level"), selection: Binding(
                    get: { rule.level },
                    set: { level in model.rules.draft.move(rule.id, to: level) }
                )) {
                    ForEach(RuleDraft.levels, id: \.self) { level in
                        Text(localizer.levelName(level)).tag(level)
                    }
                }
                .pickerStyle(.segmented)
                Button(localizer.tr("rules.delete"), role: .destructive) {
                    close()
                    model.rules.draft.remove(rule.id)
                }
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A new simple rule at a level: a pattern, checked when added, and an optional description.
private struct AddRuleForm: View {
    let model: AppModel
    let level: Level
    let close: () -> Void
    @State private var pattern: String = ""
    @State private var description: String = ""
    @State private var problem: String?

    var body: some View {
        let localizer: Localizer = model.localizer
        VStack(alignment: .leading, spacing: 9) {
            Text(localizer.tr("rules.add.title", localizer.levelName(level))).font(.headline)
            TextField(localizer.tr("rules.add.pattern"), text: $pattern)
                .font(.system(.body, design: .monospaced))
                .onSubmit(add)
            Text(localizer.tr("rules.add.pattern.hint")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(localizer.tr("rules.add.description"), text: $description)
                .onSubmit(add)
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(localizer.tr("rules.cancel"), action: close)
                Button(localizer.tr("rules.add.action"), action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(pattern.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func add() {
        do {
            try model.rules.draft.addSimpleRule(pattern: pattern, level: level, description: description)
            close()
        } catch {
            problem = model.localizer.tr("rules.add.invalid", error.message)
        }
    }
}

/// The smart rules, each with a switch and a level; locked ones cannot change.
private struct SmartRulesList: View {
    let model: AppModel

    var body: some View {
        let localizer: Localizer = model.localizer
        let draft: RuleDraft = model.rules.draft
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: localizer.tr("rules.smart"), hint: localizer.tr("rules.smart.hint"))
            VStack(spacing: 0) {
                ForEach(Array(draft.ruleSet.smartRules.enumerated()), id: \.element.id) { index, rule in
                    if index > 0 { Divider() }
                    row(rule, locked: draft.isLocked(smartRule: rule.id), localizer: localizer)
                }
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
        }
    }

    private func row(_ rule: SmartRule, locked: Bool, localizer: Localizer) -> some View {
        HStack(spacing: 12) {
            Toggle(isOn: Binding(
                get: { rule.isEnabled },
                set: { enabled in model.rules.draft.setEnabled(smartRule: rule.id, enabled) }
            )) { EmptyView() }
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(locked)
            VStack(alignment: .leading, spacing: 2) {
                Text(localizer.ruleDescription(id: rule.id, rule.description))
                    .foregroundStyle(rule.isEnabled ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: rule.id).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if locked {
                Label(localizer.tr("rules.smart.locked"), systemImage: "lock.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help(localizer.tr("rules.smart.locked.hint"))
            }
            Picker(selection: Binding(
                get: { rule.level },
                set: { level in model.rules.draft.setLevel(ofSmartRule: rule.id, to: level) }
            )) {
                ForEach(RuleDraft.levels, id: \.self) { level in
                    Text(localizer.levelName(level)).tag(level)
                }
            } label: { EmptyView() }
                .labelsHidden()
                .frame(width: 110)
                .disabled(locked || !rule.isEnabled)
        }
        .padding(.vertical, 8)
    }
}

/// One path list: its entries with a remove button, and a field to add one, checked first.
private struct PathListEditor: View {
    let model: AppModel
    let list: RulePathList
    let title: String
    let hint: String
    @State private var entry: String = ""
    @State private var problem: String?

    var body: some View {
        let localizer: Localizer = model.localizer
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: 5) {
                ForEach(model.rules.draft.paths(list), id: \.self) { path in
                    HStack(spacing: 4) {
                        Text(verbatim: path).font(.system(size: 11, design: .monospaced))
                        Button { model.rules.draft.removePath(path, from: list) } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(localizer.tr("rules.paths.remove"))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
            }
            HStack {
                TextField(localizer.tr("rules.paths.placeholder"), text: $entry)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 300)
                    .onSubmit(add)
                Button(localizer.tr("rules.add.action"), action: add)
                    .disabled(entry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
        }
    }

    private func add() {
        do {
            try model.rules.draft.addPath(entry, to: list)
            entry = ""
            problem = nil
        } catch {
            problem = model.localizer.tr("rules.paths.invalid", error.message)
        }
    }
}

/// Places its views in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames: [CGRect] = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width: CGFloat = proposal.width ?? frames.map(\.maxX).max() ?? 0
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    /// Each view at its ideal size, at most the full width, left to right then top to bottom.
    private func arrange(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            var size: CGSize = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return frames
    }
}

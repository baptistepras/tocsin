import SwiftUI
import TocsinCore

/// How much of the scripts behind a command Tocsin reads (plan 7.4): the import depth and four budgets per command,
/// 0 meaning unlimited, each with what it costs. Part of the rules draft, saved with it.
struct ScriptLimitsView: View {
    let model: AppModel

    private static let depths: [Int?] = [0, 1, 2, 3, 5, 10, nil]
    private static let megabyte: Double = 1_048_576

    var body: some View {
        let localizer: Localizer = model.localizer
        let limits: ScriptInspectionLimits = model.rules.draft.inspectionLimits
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: localizer.tr("rules.scripts"), hint: localizer.tr("rules.scripts.hint"))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 14) {
                GridRow {
                    Text(localizer.tr("rules.scripts.depth"))
                    VStack(alignment: .leading, spacing: 4) {
                        Picker(localizer.tr("rules.scripts.depth"), selection: depth) {
                            ForEach(depthChoices(current: limits.importDepth), id: \.self) { choice in
                                Text(choice.map { "\($0)" } ?? localizer.tr("rules.scripts.unlimited")).tag(choice)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Hint(text: localizer.tr("rules.scripts.depth.hint"))
                    }
                }
                GridRow {
                    Text(localizer.tr("rules.scripts.time"))
                    VStack(alignment: .leading, spacing: 4) {
                        NumberField(value: integer(\.timeBudgetMilliseconds), unit: localizer.tr("rules.scripts.ms"))
                        Hint(text: localizer.tr("rules.scripts.time.hint"))
                        if limits.timeBudgetMilliseconds == 0 { Warning(text: localizer.tr("rules.scripts.time.warning")) }
                    }
                }
                GridRow {
                    Text(localizer.tr("rules.scripts.total"))
                    VStack(alignment: .leading, spacing: 4) {
                        NumberField(value: megabytes(\.totalBytes), unit: localizer.tr("rules.scripts.mb"))
                        Hint(text: localizer.tr("rules.scripts.total.hint"))
                    }
                }
                GridRow {
                    Text(localizer.tr("rules.scripts.files"))
                    VStack(alignment: .leading, spacing: 4) {
                        NumberField(value: integer(\.maxFiles), unit: "")
                        Hint(text: localizer.tr("rules.scripts.files.hint"))
                    }
                }
                GridRow {
                    Text(localizer.tr("rules.scripts.file-size"))
                    VStack(alignment: .leading, spacing: 4) {
                        NumberField(value: megabytes(\.maxFileBytes), unit: localizer.tr("rules.scripts.mb"))
                        Hint(text: localizer.tr("rules.scripts.file-size.hint"))
                        if limits.maxFileBytes == 0 { Warning(text: localizer.tr("rules.scripts.file-size.warning")) }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
            Button(localizer.tr("rules.scripts.defaults")) { model.rules.draft.inspectionLimits = .defaults }
                .disabled(limits == .defaults)
        }
    }

    /// The usual depths, plus a value set by hand in the file.
    private func depthChoices(current: Int?) -> [Int?] {
        guard let current, !ScriptLimitsView.depths.contains(current) else { return ScriptLimitsView.depths }
        let numbers: [Int] = (ScriptLimitsView.depths.compactMap { $0 } + [current]).sorted()
        return numbers.map { Optional($0) } + [nil]
    }

    private var depth: Binding<Int?> {
        Binding(get: { model.rules.draft.inspectionLimits.importDepth },
                set: { model.rules.draft.inspectionLimits.importDepth = $0 })
    }

    /// A whole number, never below 0.
    private func integer(_ key: WritableKeyPath<ScriptInspectionLimits, Int>) -> Binding<Double> {
        Binding(get: { Double(model.rules.draft.inspectionLimits[keyPath: key]) },
                set: { model.rules.draft.inspectionLimits[keyPath: key] = Int(max($0, 0).rounded()) })
    }

    /// Bytes shown and typed in megabytes.
    private func megabytes(_ key: WritableKeyPath<ScriptInspectionLimits, Int>) -> Binding<Double> {
        Binding(get: { Double(model.rules.draft.inspectionLimits[keyPath: key]) / ScriptLimitsView.megabyte },
                set: { model.rules.draft.inspectionLimits[keyPath: key] = Int((max($0, 0) * ScriptLimitsView.megabyte).rounded()) })
    }
}

/// A short number field with its unit.
private struct NumberField: View {
    let value: Binding<Double>
    let unit: String

    var body: some View {
        HStack(spacing: 6) {
            TextField("", value: value, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
        }
    }
}

private struct Hint: View {
    let text: String

    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// What a 0 budget lets happen.
struct Warning: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

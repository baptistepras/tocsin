import SwiftUI
import TocsinCore

/// One call: its level, time, project and what it ran or touched, then how it ended.
struct CallRow: View {
    let call: CallRecord
    let colors: LevelColors
    let localizer: Localizer
    let model: AppModel
    @State private var isExpanded: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            line
                .contentShape(Rectangle())
                .onTapGesture {
                    isExpanded.toggle()
                    if isExpanded { model.messages.load(call.entry) }
                }
            if isExpanded {
                CallDetails(entry: call.entry, message: model.messages[call.id], colors: colors, localizer: localizer, scrolls: false)
                    .padding(.leading, 16)
            }
            if let state = model.processes.states[call.id] {
                StopResult(state: state, color: color, localizer: localizer,
                           choose: { model.processes.choose(call.id, $0) }, force: { model.processes.force(call.id) })
                    .padding(.leading, 16)
            }
        }
    }

    private var line: some View {
        let entry: JournalEntry = call.entry
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 10)
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Group {
                if Calendar.current.isDateInToday(call.timestamp) {
                    Text(call.timestamp, format: .dateTime.hour().minute().second())
                } else {
                    Text(call.timestamp, format: .dateTime.day().month(.abbreviated).hour().minute())
                }
            }
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if let project = entry.projectName {
                Text(verbatim: project).foregroundStyle(.secondary)
            }
            Text(verbatim: call.target)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if let status {
                Text(status).foregroundStyle(.secondary)
            }
            if model.processes.states[call.id] == nil, model.tracker.canStop(call, entry: entry), let command = entry.command {
                Button(localizer.tr("process.stop")) {
                    model.processes.stop(call.id, command: command, known: model.tracker.process(of: call.id))
                }
                    .controlSize(.small)
            }
        }
    }

    private var color: Color { Color(level: call.level, colors: colors) }

    private var status: String? {
        if let code = call.post?.exitCode, code != 0 { return localizer.tr("call.failed", code) }
        switch call.decision?.decision {
        case .allow where call.decision?.decisionSource == .protectionsOff: return localizer.tr("decision.not-blocked")
        case .allow: return localizer.tr("decision.allow")
        case .deny: return localizer.tr("decision.deny")
        case .ask: return localizer.tr("decision.ask")
        case .notExecuted: return localizer.tr("decision.not-executed")
        case nil: return nil
        }
    }
}

extension Color {
    /// `#RRGGBB`, as the settings store colors; grey for anything else.
    init(hex: String) {
        guard hex.count == 7, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else {
            self = .gray
            return
        }
        self.init(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

extension Color {
    /// A level's color from the settings; normal is a faint grey.
    init(level: Level, colors: LevelColors) {
        switch level {
        case .red: self.init(hex: colors.red)
        case .orange: self.init(hex: colors.orange)
        case .yellow: self.init(hex: colors.yellow)
        case .normal: self = Color.secondary.opacity(0.4)
        }
    }
}

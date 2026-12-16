import SwiftUI
import TocsinCore

/// What Claude Code started and is still running (SPEC 9): the calls the tracker follows, then the other shells
/// below Claude Code, scanned every few seconds only while this page is on screen.
struct RunningView: View {
    let model: AppModel

    var body: some View {
        let localizer: Localizer = model.localizer
        let calls: [CallRecord] = model.tracker.running
        let others: [OtherProcess] = model.claudeProcesses.others
        List {
            if calls.isEmpty && others.isEmpty {
                Text(localizer.tr("main.running.empty")).foregroundStyle(.secondary)
            }
            ForEach(calls) { call in
                CallRow(call: call, colors: model.settings.banners.colors, localizer: localizer, model: model)
            }
            if !others.isEmpty {
                Section {
                    let known: [String: CallRecord] = latestCalls(for: others)
                    ForEach(others) { other in
                        OtherProcessRow(other: other, call: known[other.command], model: model)
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(localizer.tr("running.others"))
                        Text(localizer.tr("running.others.hint")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: model.isMainWindowVisible) {
            guard model.isMainWindowVisible else { return }
            await model.history.start()
            await model.claudeProcesses.watch()
        }
    }

    /// The newest call with each process's command, from the history, to show its details and level.
    private func latestCalls(for others: [OtherProcess]) -> [String: CallRecord] {
        let commands: Set<String> = Set(others.map(\.command))
        var found: [String: CallRecord] = [:]
        for call in model.history.calls {
            guard let command = call.entry.command, commands.contains(command), found[command] == nil else { continue }
            found[command] = call
        }
        return found
    }
}

/// A shell below Claude Code that no call heard since launch owns, with its command, start time and Stop.
private struct OtherProcessRow: View {
    let other: OtherProcess
    let call: CallRecord?
    let model: AppModel
    @State private var isExpanded: Bool = false

    var body: some View {
        let localizer: Localizer = model.localizer
        let colors: LevelColors = model.settings.banners.colors
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                    .opacity(call == nil ? 0 : 1)
                Circle()
                    .fill(call.map { Color(level: $0.level, colors: colors) } ?? Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
                if let started = other.process.started {
                    Text(started, format: .dateTime.day().month(.abbreviated).hour().minute())
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if let project = call?.entry.projectName {
                    Text(verbatim: project).foregroundStyle(.secondary)
                }
                Text(verbatim: other.command)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(localizer.tr("running.pid", Int(other.process.pid))).foregroundStyle(.secondary)
                if model.processes.states[other.id] == nil {
                    Button(localizer.tr("process.stop")) {
                        model.processes.stop(other.id, command: other.command, known: other.process)
                    }
                    .controlSize(.small)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard let call else { return }
                isExpanded.toggle()
                if isExpanded { model.messages.load(call.entry) }
            }
            if isExpanded, let call {
                CallDetails(entry: call.entry, message: model.messages[call.id], colors: colors, localizer: localizer, scrolls: false)
                    .padding(.leading, 16)
            }
            if let state = model.processes.states[other.id] {
                StopResult(state: state, color: call.map { Color(level: $0.level, colors: colors) } ?? .secondary,
                           localizer: localizer, choose: { model.processes.choose(other.id, $0) },
                           force: { model.processes.force(other.id) })
                    .padding(.leading, 16)
            }
        }
    }
}

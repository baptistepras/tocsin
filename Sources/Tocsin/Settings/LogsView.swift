import AppKit
import SwiftUI
import TocsinCore
import UniformTypeIdentifiers

/// The log settings (SPEC 10.4, plan step 8.3): where the journals are, how long they are kept, whether and when
/// older ones are compressed, and an export of them all.
struct LogsView: View {
    let model: AppModel
    @State private var usage: LogUsage?
    /// A change that would delete days, waiting for confirmation.
    @State private var pending: PendingChange?
    /// Why the last change was refused.
    @State private var refusal: String?
    @State private var isExporting: Bool = false
    @State private var exportResult: String?

    var body: some View {
        let localizer: Localizer = model.localizer
        let logs: LogSettings = model.settings.logs
        Form {
            Section(localizer.tr("logs.location")) {
                Text(verbatim: (model.layout.logsFolder as NSString).abbreviatingWithTildeInPath)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                if let usage {
                    Text(usage.days == 0 ? localizer.tr("logs.usage.empty")
                         : localizer.tr("logs.usage", count: usage.days, usage.days, ByteCountFormatter.string(fromByteCount: usage.bytes, countStyle: .file)))
                        .foregroundStyle(.secondary)
                }
                Button(localizer.tr("logs.open")) { openFolder() }
                if let problem = model.logsProblem {
                    Label(localizer.tr("logs.problem", problem), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color(nsColor: .systemRed))
                        .textSelection(.enabled)
                }
            }
            Section(localizer.tr("logs.retention")) {
                durationRow(localizer.tr("logs.retention.keep"), logs.retention) { duration in
                    var changed: LogSettings = logs
                    changed.retention = duration
                    propose(changed)
                }
                Text(localizer.tr("logs.retention.hint")).font(.callout).foregroundStyle(.secondary)
            }
            Section(localizer.tr("logs.compression")) {
                Toggle(isOn: Binding(get: { logs.compress }, set: { on in
                    var changed: LogSettings = logs
                    changed.compress = on
                    propose(changed)
                })) {
                    Text(localizer.tr("logs.compress"))
                    Text(localizer.tr("logs.compress.hint"))
                }
                if logs.compress {
                    durationRow(localizer.tr("logs.compress.after"), logs.compressAfter) { duration in
                        var changed: LogSettings = logs
                        changed.compressAfter = duration
                        propose(changed)
                    }
                }
                if logs.compress && !logs.compressesBeforeDeletion {
                    Label(localizer.tr("logs.compress.off", describe(logs.compressAfter), describe(logs.retention)),
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color(nsColor: .systemOrange))
                }
                if let refusal {
                    Label(refusal, systemImage: "xmark.octagon").foregroundStyle(Color(nsColor: .systemRed))
                }
            }
            Section(localizer.tr("logs.export")) {
                Text(localizer.tr("logs.export.hint")).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(localizer.tr("logs.export.action")) { export() }
                        .disabled(isExporting || usage?.days == 0)
                    if isExporting { ProgressView().controlSize(.small) }
                    if let exportResult { Text(exportResult).foregroundStyle(.secondary).textSelection(.enabled) }
                }
            }
        }
        .formStyle(.grouped)
        .task { await measure() }
        .confirmationDialog(localizer.tr("logs.retention.confirm"), isPresented: Binding(
            get: { pending != nil },
            set: { shown in if !shown { pending = nil } }
        )) {
            Button(localizer.tr("logs.retention.delete"), role: .destructive) {
                guard let pending else { return }
                apply(pending.logs)
            }
        } message: {
            if let pending {
                Text(localizer.tr("logs.retention.message", count: pending.expired.count, pending.expired.count, pending.expired.first ?? "", pending.expired.last ?? ""))
            }
        }
    }

    /// A number from 1 to 120 with a stepper, and its unit.
    private func durationRow(_ title: String, _ duration: LogDuration, change: @escaping (LogDuration) -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(verbatim: String(duration.value)).monospacedDigit()
            Stepper("", value: Binding(get: { duration.value }, set: { change(LogDuration(value: $0, unit: duration.unit)) }),
                    in: LogDuration.valueRange)
                .labelsHidden()
            Picker("", selection: Binding(get: { duration.unit }, set: { change(LogDuration(value: duration.value, unit: $0)) })) {
                ForEach(LogDuration.Unit.allCases, id: \.self) { unit in
                    Text(unitName(unit, count: duration.value)).tag(unit)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private func unitName(_ unit: LogDuration.Unit, count: Int) -> String {
        let localizer: Localizer = model.localizer
        switch unit {
        case .hours: return count == 1 ? localizer.tr("logs.unit.hour") : localizer.tr("logs.unit.hours")
        case .days: return count == 1 ? localizer.tr("logs.unit.day") : localizer.tr("logs.unit.days")
        case .weeks: return count == 1 ? localizer.tr("logs.unit.week") : localizer.tr("logs.unit.weeks")
        case .months: return count == 1 ? localizer.tr("logs.unit.month") : localizer.tr("logs.unit.months")
        }
    }

    private func describe(_ duration: LogDuration) -> String {
        "\(duration.value) \(unitName(duration.unit, count: duration.value))"
    }

    /// Refuses compression that would not surely come before deletion, and asks before deleting days.
    private func propose(_ logs: LogSettings) {
        if logs.compress && !logs.compressesBeforeDeletion {
            refusal = model.localizer.tr("logs.compress.refused", describe(logs.compressAfter), describe(logs.retention))
            return
        }
        refusal = nil
        let expired: [String] = JournalStore(layout: model.layout).expiredDays(retention: logs.retention)
        if expired.isEmpty {
            apply(logs)
        } else {
            pending = PendingChange(logs: logs, expired: expired)
        }
    }

    private func apply(_ logs: LogSettings) {
        pending = nil
        model.update { $0.logs = logs }
        Task {
            await model.maintainLogs()
            await measure()
        }
    }

    private func measure() async {
        let layout: StorageLayout = model.layout
        usage = await Task.detached(priority: .utility) { LogUsage.measure(layout) }.value
    }

    private func openFolder() {
        let folder: String = FileManager.default.fileExists(atPath: model.layout.logsFolder) ? model.layout.logsFolder : model.layout.root
        NSWorkspace.shared.open(URL(fileURLWithPath: folder, isDirectory: true))
    }

    /// Zips the logs folder, with `ditto` as Finder's Compress does, where the user chooses.
    private func export() {
        let panel: NSSavePanel = NSSavePanel()
        let day: String = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "Tocsin logs \(day).zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let localizer: Localizer = model.localizer
        let source: String = model.layout.logsFolder
        isExporting = true
        exportResult = nil
        Task {
            let status: Int32 = await Task.detached(priority: .userInitiated) { LogsView.zip(source, to: url.path) }.value
            isExporting = false
            exportResult = status == 0 ? localizer.tr("logs.export.done", url.lastPathComponent) : localizer.tr("logs.export.failed", Int(status))
        }
    }

    private nonisolated static func zip(_ folder: String, to destination: String) -> Int32 {
        let process: Process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", folder, destination]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}

private struct PendingChange {
    let logs: LogSettings
    let expired: [String]
}

/// How many days of journals there are and the room they take.
private struct LogUsage: Sendable {
    let days: Int
    let bytes: Int64

    static func measure(_ layout: StorageLayout) -> LogUsage {
        let days: Int = JournalStore(layout: layout).days().count
        var bytes: Int64 = 0
        if let files = FileManager.default.enumerator(at: URL(fileURLWithPath: layout.logsFolder), includingPropertiesForKeys: [.fileSizeKey]) {
            for case let url as URL in files {
                bytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return LogUsage(days: days, bytes: bytes)
    }
}

import AppKit
import SwiftUI
import TocsinCore
import UniformTypeIdentifiers

/// The log settings (SPEC 10.4): where the journals are, how long they are kept, and an export of them all.
struct LogsView: View {
    let model: AppModel
    @State private var usage: LogUsage?
    /// A shorter retention that would delete months, waiting for confirmation.
    @State private var pending: PendingRetention?
    @State private var isExporting: Bool = false
    @State private var exportResult: String?

    private static let retentionChoices: [Int] = [1, 3, 6, 12, 24, 36, 60, 120]

    var body: some View {
        let localizer: Localizer = model.localizer
        let months: Int = model.settings.logs.retentionMonths
        Form {
            Section(localizer.tr("logs.location")) {
                Text(verbatim: (model.layout.logsFolder as NSString).abbreviatingWithTildeInPath)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                if let usage {
                    Text(usage.months == 0 ? localizer.tr("logs.usage.empty")
                         : localizer.tr("logs.usage", usage.months, ByteCountFormatter.string(fromByteCount: usage.bytes, countStyle: .file)))
                        .foregroundStyle(.secondary)
                }
                Button(localizer.tr("logs.open")) { openFolder() }
            }
            Section(localizer.tr("logs.retention")) {
                Picker(localizer.tr("logs.retention.keep"), selection: Binding(get: { months }, set: { request($0) })) {
                    ForEach(choices(current: months), id: \.self) { count in
                        Text(count == 1 ? localizer.tr("logs.month") : localizer.tr("logs.months", count)).tag(count)
                    }
                }
                Text(localizer.tr("logs.retention.hint")).font(.callout).foregroundStyle(.secondary)
            }
            Section(localizer.tr("logs.export")) {
                Text(localizer.tr("logs.export.hint")).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(localizer.tr("logs.export.action")) { export() }
                        .disabled(isExporting || usage?.months == 0)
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
                apply(pending.months)
            }
        } message: {
            if let pending {
                Text(localizer.tr("logs.retention.message", pending.expired.count, pending.expired.first ?? "", pending.expired.last ?? ""))
            }
        }
    }

    /// The usual choices, plus a value set by hand in the file.
    private func choices(current: Int) -> [Int] {
        LogsView.retentionChoices.contains(current) ? LogsView.retentionChoices : (LogsView.retentionChoices + [current]).sorted()
    }

    /// A shorter retention that deletes months asks first.
    private func request(_ months: Int) {
        let expired: [String] = JournalStore(layout: model.layout).expiredMonths(retentionMonths: months)
        if expired.isEmpty {
            apply(months)
        } else {
            pending = PendingRetention(months: months, expired: expired)
        }
    }

    private func apply(_ months: Int) {
        pending = nil
        model.update { $0.logs.retentionMonths = months }
        Task {
            await model.pruneLogs()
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

private struct PendingRetention {
    let months: Int
    let expired: [String]
}

/// How many months of journals there are and the room they take.
private struct LogUsage: Sendable {
    let months: Int
    let bytes: Int64

    static func measure(_ layout: StorageLayout) -> LogUsage {
        let months: Int = JournalStore(layout: layout).months().count
        var bytes: Int64 = 0
        if let files = FileManager.default.enumerator(at: URL(fileURLWithPath: layout.logsFolder), includingPropertiesForKeys: [.fileSizeKey]) {
            for case let url as URL in files {
                bytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return LogUsage(months: months, bytes: bytes)
    }
}

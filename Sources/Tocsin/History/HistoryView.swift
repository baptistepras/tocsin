import AppKit
import SwiftUI
import TocsinCore
import UniformTypeIdentifiers

/// The history (SPEC 9): every call, newest first, with filters, a text search and export of what they keep. With
/// `onlyFilesAndWeb`, the Files and web page: file edits, web fetches and searches, without the commands.
struct HistoryView: View {
    let model: AppModel
    let history: HistoryStore
    let onlyFilesAndWeb: Bool
    @State private var filter: HistoryFilter = HistoryFilter()
    @State private var range: DateRange = .all
    @State private var customFrom: Date = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var customTo: Date = Date()

    var body: some View {
        let localizer: Localizer = model.localizer
        let all: [CallRecord] = onlyFilesAndWeb ? history.calls.filter { $0.entry.command == nil } : history.calls
        let shown: [CallRecord] = all.filter(effectiveFilter.matches)
        VStack(spacing: 0) {
            filters(all: all, localizer: localizer)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Divider()
            List {
                if shown.isEmpty {
                    Text(all.isEmpty ? (onlyFilesAndWeb ? localizer.tr("files-web.empty") : localizer.tr("main.recent.empty"))
                                     : localizer.tr("history.empty"))
                        .foregroundStyle(.secondary)
                }
                ForEach(shown) { call in
                    CallRow(call: call, colors: model.settings.banners.colors, localizer: localizer, model: model)
                }
                footer(localizer: localizer)
            }
            Divider()
            HStack {
                Text(localizer.tr("history.count", shown.count))
                if history.invalidLines > 0 {
                    Label(localizer.tr("history.invalid-lines", history.invalidLines), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Spacer()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .task { await history.start() }
    }

    private func filters(all: [CallRecord], localizer: Localizer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(localizer.tr("history.search"), text: $filter.text)
                        .textFieldStyle(.plain)
                    if !filter.text.isEmpty {
                        Button { filter.text = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
                ForEach(Level.allCases.reversed(), id: \.self) { level in
                    LevelChip(level: level, title: levelName(level, localizer: localizer), colors: model.settings.banners.colors,
                              isOn: filter.levels.contains(level)) {
                        if filter.levels.contains(level) { filter.levels.remove(level) } else { filter.levels.insert(level) }
                    }
                }
                Menu(localizer.tr("history.export")) {
                    Button(localizer.tr("history.export.csv")) { export(markdown: false, localizer: localizer) }
                    Button(localizer.tr("history.export.markdown")) { export(markdown: true, localizer: localizer) }
                }
                .fixedSize()
            }
            HStack(spacing: 10) {
                Picker(selection: $filter.projectRoot) {
                    Text(localizer.tr("history.project.all")).tag(String?.none)
                    ForEach(projects(all), id: \.root) { project in
                        Text(verbatim: project.name).tag(Optional(project.root)).help(project.root)
                    }
                } label: { EmptyView() }
                    .fixedSize()
                Picker(selection: $filter.sessionID) {
                    Text(localizer.tr("history.session.all")).tag(String?.none)
                    ForEach(sessions(all), id: \.id) { session in
                        Text(verbatim: session.label).tag(Optional(session.id))
                    }
                } label: { EmptyView() }
                    .frame(maxWidth: 280)
                Picker(selection: $range) {
                    Text(localizer.tr("history.date.all")).tag(DateRange.all)
                    Text(localizer.tr("history.date.today")).tag(DateRange.today)
                    Text(localizer.tr("history.date.week")).tag(DateRange.week)
                    Text(localizer.tr("history.date.month")).tag(DateRange.month)
                    Text(localizer.tr("history.date.custom")).tag(DateRange.custom)
                } label: { EmptyView() }
                    .fixedSize()
                if range == .custom {
                    DatePicker(localizer.tr("history.date.from"), selection: $customFrom, displayedComponents: .date)
                        .fixedSize()
                    DatePicker(localizer.tr("history.date.to"), selection: $customTo, displayedComponents: .date)
                        .fixedSize()
                }
                Spacer()
                if !effectiveFilter.isEmpty {
                    Button(localizer.tr("history.reset")) {
                        filter = HistoryFilter()
                        range = .all
                    }
                    .buttonStyle(.link)
                }
            }
            .labelsHidden()
        }
    }

    @ViewBuilder
    private func footer(localizer: Localizer) -> some View {
        HStack {
            Spacer()
            if history.isLoading {
                ProgressView().controlSize(.small)
                Text(localizer.tr("history.loading")).foregroundStyle(.secondary)
            } else if let month = history.nextMonth {
                Button(localizer.tr("history.load-earlier", monthName(month))) {
                    Task { await history.loadNext() }
                }
            } else {
                Text(localizer.tr("history.all-loaded")).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.callout)
        .padding(.vertical, 6)
    }

    /// The filter with the date range turned into dates.
    private var effectiveFilter: HistoryFilter {
        var effective: HistoryFilter = filter
        let calendar: Calendar = Calendar.current
        let today: Date = calendar.startOfDay(for: Date())
        switch range {
        case .all: break
        case .today: effective.from = today
        case .week: effective.from = calendar.date(byAdding: .day, value: -6, to: today)
        case .month: effective.from = calendar.date(byAdding: .day, value: -29, to: today)
        case .custom:
            effective.from = calendar.startOfDay(for: customFrom)
            effective.until = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: customTo))
        }
        return effective
    }

    private func projects(_ calls: [CallRecord]) -> [(root: String, name: String)] {
        var names: [String: String] = [:]
        for call in calls {
            if let root = call.entry.projectRoot { names[root] = call.entry.projectName ?? root }
        }
        return names.map { (root: $0.key, name: $0.value) }.sorted { ($0.name.lowercased(), $0.root) < ($1.name.lowercased(), $1.root) }
    }

    /// Sessions, most recent first, named by project, start time and the start of their id.
    private func sessions(_ calls: [CallRecord]) -> [(id: String, label: String)] {
        var first: [String: CallRecord] = [:]
        var last: [String: Date] = [:]
        for call in calls {
            guard let id = call.entry.sessionID else { continue }
            if first[id].map({ call.timestamp < $0.timestamp }) ?? true { first[id] = call }
            last[id] = max(last[id] ?? .distantPast, call.timestamp)
        }
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = Locale(identifier: model.language.rawValue)
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return first.sorted { (last[$0.key] ?? .distantPast) > (last[$1.key] ?? .distantPast) }.map { id, call in
            let parts: [String] = [call.entry.projectName, formatter.string(from: call.timestamp), String(id.prefix(8))].compactMap { $0 }
            return (id: id, label: parts.joined(separator: " · "))
        }
    }

    private func monthName(_ month: String) -> String {
        var components: DateComponents = DateComponents()
        components.year = Int(month.prefix(4))
        components.month = Int(month.suffix(2))
        guard let date = Calendar.current.date(from: components) else { return month }
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = Locale(identifier: model.language.rawValue)
        formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return formatter.string(from: date)
    }

    private func levelName(_ level: Level, localizer: Localizer) -> String {
        switch level {
        case .red: localizer.tr("level.red")
        case .orange: localizer.tr("level.orange")
        case .yellow: localizer.tr("level.yellow")
        case .normal: localizer.tr("level.normal")
        }
    }

    /// Asks where to save, then writes the calls the filters keep.
    private func export(markdown: Bool, localizer: Localizer) {
        let calls: [CallRecord] = history.calls.filter { !onlyFilesAndWeb || $0.entry.command == nil }
            .filter(effectiveFilter.matches).reversed()
        let headers: [String] = [localizer.tr("export.column.time"), localizer.tr("export.column.level"),
                                 localizer.tr("export.column.project"), localizer.tr("export.column.session"),
                                 localizer.tr("export.column.tool"), localizer.tr("export.column.target"),
                                 localizer.tr("export.column.rules"), localizer.tr("export.column.decision"),
                                 localizer.tr("export.column.exit-code"), localizer.tr("export.column.description")]
        let day: String = Date().formatted(.iso8601.year().month().day())
        let panel: NSSavePanel = NSSavePanel()
        panel.nameFieldStringValue = "Tocsin \(day)." + (markdown ? "md" : "csv")
        panel.allowedContentTypes = [markdown ? UTType(filenameExtension: "md") ?? .plainText : .commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text: String
        if markdown {
            let when: String = Date().formatted(.dateTime.day().month().year().hour().minute().locale(Locale(identifier: model.language.rawValue)))
            text = HistoryExport.markdown(calls, title: localizer.tr("export.title", when), headers: headers)
        } else {
            text = HistoryExport.csv(calls, headers: headers)
        }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            let alert: NSAlert = NSAlert()
            alert.messageText = localizer.tr("history.export.failed", error.localizedDescription)
            alert.runModal()
        }
    }
}

/// The history's date choices.
private enum DateRange: Hashable {
    case all, today, week, month, custom
}

/// A level that the history shows or hides.
private struct LevelChip: View {
    let level: Level
    let title: String
    let colors: LevelColors
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 5) {
                Circle().fill(Color(level: level, colors: colors)).frame(width: 8, height: 8)
                Text(title)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(isOn ? 0.1 : 0.02)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(isOn ? 0 : 0.15)))
            .opacity(isOn ? 1 : 0.45)
        }
        .buttonStyle(.plain)
    }
}

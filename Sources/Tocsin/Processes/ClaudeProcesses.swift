import Foundation
import Observation
import TocsinCore

/// A shell Claude Code runs that no call heard by the app owns: started before Tocsin, or never matched.
struct OtherProcess: Identifiable, Equatable {
    let process: ProcessSnapshot
    let command: String

    /// The key its Stop state is kept under.
    var id: String { "pid:\(process.pid)" }
}

/// The Running page's scan of Claude Code's shells. It runs only while the page is on screen (plan 7.2), every few
/// seconds; the calls the tracker follows are left out, since they are listed with their call.
@MainActor
@Observable
final class ClaudeProcesses {
    private(set) var others: [OtherProcess] = []
    @ObservationIgnored private let scanner: any ProcessScanner
    @ObservationIgnored private let tracker: ProcessTracker

    static let interval: Duration = .seconds(3)

    init(scanner: any ProcessScanner, tracker: ProcessTracker) {
        self.scanner = scanner
        self.tracker = tracker
    }

    /// Scans until the task is cancelled, when the page goes away or the window stops being visible.
    func watch() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: ClaudeProcesses.interval)
        }
    }

    func refresh() async {
        let scanner: any ProcessScanner = scanner
        let table: [ProcessSnapshot] = await Task.detached(priority: .utility) { scanner.scan() }.value
        let owned: Set<Int32> = tracker.watchedPIDs
        let found: [OtherProcess] = ProcessFinder.claudeShells(in: table)
            .filter { !owned.contains($0.process.pid) }
            .map { OtherProcess(process: $0.process, command: $0.command) }
            .sorted { ($0.process.started ?? .distantPast) > ($1.process.started ?? .distantPast) }
        if found != others { others = found }
    }
}

import Foundation
import Observation
import TocsinCore

/// Claude's last message before each call whose details were opened (SPEC 3.4), read from the transcript off the
/// main thread, once per call, for banners and history rows alike.
@MainActor
@Observable
final class ClaudeMessages {
    private(set) var messages: [String: ClaudeMessage] = [:]

    subscript(id: String) -> ClaudeMessage? {
        messages[id]
    }

    func load(_ entry: JournalEntry) {
        let id: String = entry.id
        guard messages[id] == nil else { return }
        guard let transcript = entry.transcriptPath else {
            messages[id] = .notFound
            return
        }
        messages[id] = .loading
        let path: String = TranscriptReader.path(transcriptPath: transcript, agentID: entry.agentID)
        let toolUseID: String? = entry.toolUseID
        Task {
            let text: String? = await Task.detached(priority: .userInitiated) {
                TranscriptReader(path: path).lastAssistantText(before: toolUseID).value
            }.value
            guard messages[id] == .loading else { return }
            messages[id] = text.map(ClaudeMessage.found) ?? .notFound
        }
    }

    #if DEBUG
    func preview(_ id: String, _ message: ClaudeMessage?) {
        messages[id] = message
    }
    #endif
}

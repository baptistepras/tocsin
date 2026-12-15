@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// `Tests/fixtures/transcripts/session.jsonl`: an anonymized session with the line shapes of real transcripts.
private func sessionFixture() -> String {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("fixtures/transcripts/session.jsonl").path
}

/// One compact JSON line, with its newline.
private func jsonLine(_ object: [String: Any]) -> Data {
    var data: Data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    data.append(UInt8(ascii: "\n"))
    return data
}

private func assistant(_ blocks: [[String: Any]]) -> Data {
    jsonLine(["type": "assistant", "message": ["role": "assistant", "content": blocks]])
}

private func text(_ value: String) -> [String: Any] { ["type": "text", "text": value] }

private func call(_ id: String, input: String = "ls") -> [String: Any] {
    ["type": "tool_use", "id": id, "name": "Bash", "input": ["command": input]]
}

private func prompt(_ value: String) -> Data {
    jsonLine(["type": "user", "message": ["role": "user", "content": value]])
}

/// A line of another type, `size` bytes long or a little more.
private func filler(_ size: Int) -> Data {
    jsonLine(["type": "api-request-blob", "blob": String(repeating: "b", count: size)])
}

/// A transcript written to a fresh temporary file, removed by `remove()`.
private struct TemporaryTranscript {
    let path: String

    init(_ parts: [Data]) throws {
        path = PathTools.normalize(NSTemporaryDirectory()) + "/tocsin-transcript-" + UUID().uuidString + ".jsonl"
        #expect(FileManager.default.createFile(atPath: path, contents: nil))
        let handle: FileHandle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        for part in parts { try handle.write(contentsOf: part) }
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }
}

@Suite("Transcript: Claude's last message and call outcomes")
struct TranscriptLookupTests {
    @Test("The last text before each call, within its turn, at every chunk size", arguments: [1, 7, 100, 4096, 64 << 10])
    func lastText(chunkBytes: Int) {
        let reader: TranscriptReader = TranscriptReader(path: sessionFixture(), chunkBytes: chunkBytes)
        // Text and tool results between the text and the call do not hide it
        #expect(reader.lastAssistantText(before: "toolu_A").value == "I'll remove the build folder first.")
        #expect(reader.lastAssistantText(before: "toolu_B").value == "I'll remove the build folder first.")
        // Text in the same line as the call
        #expect(reader.lastAssistantText(before: "toolu_C").value == "Now pushing.")
        // A new prompt starts a new turn: the text of the previous one is not a reason for this call
        #expect(reader.lastAssistantText(before: "toolu_D").value == nil)
        // The file ends with tool calls and other lines, and the text is two blocks back
        let reason: String = "The push was denied.\n\nI'll run the tests instead."
        #expect(reader.lastAssistantText(before: "toolu_E").value == reason)
        #expect(reader.lastAssistantText(before: nil).value == reason)
        let missing: TranscriptReader.Lookup<String?> = reader.lastAssistantText(before: "toolu_Z")
        #expect(missing.value == nil)
        #expect(!missing.reachedLimit)
    }

    @Test("Outcomes: ran, failed, rejected in the terminal, blocked by a hook, no result, not found", arguments: [1, 7, 64 << 10])
    func outcomes(chunkBytes: Int) {
        let reader: TranscriptReader = TranscriptReader(path: sessionFixture(), chunkBytes: chunkBytes)
        #expect(reader.outcome(of: "toolu_A").value == .succeeded)
        #expect(reader.outcome(of: "toolu_B").value == .failed)
        #expect(reader.outcome(of: "toolu_C").value == .rejected)
        #expect(reader.outcome(of: "toolu_D").value == .blockedByHook)
        #expect(reader.outcome(of: "toolu_E").value == .noResult)
        #expect(reader.outcome(of: "toolu_Z").value == .notFound)
        #expect(reader.outcome(of: "toolu_").value == .notFound)
    }

    @Test("A subagent's calls are in its own transcript, next to the session's")
    func subagentPath() {
        let main: String = "/Users/user/.claude/projects/-Users-user-proj/abc.jsonl"
        #expect(TranscriptReader.path(transcriptPath: main, agentID: nil) == main)
        #expect(TranscriptReader.path(transcriptPath: main, agentID: "") == main)
        #expect(TranscriptReader.path(transcriptPath: main, agentID: "a1556784dc55969f8")
            == "/Users/user/.claude/projects/-Users-user-proj/abc/subagents/agent-a1556784dc55969f8.jsonl")
        #expect(TranscriptReader.path(transcriptPath: main, agentID: "../x") == main)
    }

    @Test("A missing file, a folder and an empty file give nothing, quietly")
    func missing() throws {
        let none: TranscriptReader = TranscriptReader(path: "/nonexistent/transcript.jsonl")
        #expect(none.lastAssistantText(before: nil) == TranscriptReader.Lookup(value: nil, bytesRead: 0, reachedLimit: false))
        #expect(none.outcome(of: "toolu_A").value == .notFound)
        #expect(TranscriptReader(path: NSTemporaryDirectory()).lastAssistantText(before: nil).value == nil)
        let empty: TemporaryTranscript = try TemporaryTranscript([])
        defer { empty.remove() }
        #expect(TranscriptReader(path: empty.path).lastAssistantText(before: nil).value == nil)
        #expect(TranscriptReader(path: empty.path).outcome(of: "toolu_A").value == .notFound)
    }

    @Test("A last line cut short by a writer still at work is skipped")
    func cutShort() throws {
        let file: TemporaryTranscript = try TemporaryTranscript([
            prompt("Go."),
            assistant([text("Listing first.")]),
            assistant([call("toolu_1")]),
            Data(#"{"type":"assistant","message":{"content":[{"type":"text","text":"half"#.utf8),
        ])
        defer { file.remove() }
        let reader: TranscriptReader = TranscriptReader(path: file.path, chunkBytes: 5)
        #expect(reader.lastAssistantText(before: "toolu_1").value == "Listing first.")
        #expect(reader.lastAssistantText(before: nil).value == "Listing first.")
        #expect(reader.outcome(of: "toolu_1").value == .noResult)
    }

    @Test("Empty and blank text blocks are not a message")
    func blankText() throws {
        let file: TemporaryTranscript = try TemporaryTranscript([
            prompt("Go."),
            assistant([text("The real reason.")]),
            assistant([text("  \n")]),
            assistant([text(""), call("toolu_1")]),
        ])
        defer { file.remove() }
        #expect(TranscriptReader(path: file.path).lastAssistantText(before: "toolu_1").value == "The real reason.")
    }
}

@Suite("Transcript: bounded reads")
struct TranscriptLimitTests {
    @Test("In a 20 MB file, a recent call is found by reading only the end")
    func largeFile() throws {
        var parts: [Data] = [prompt("Go."), assistant([text("Early reason.")]), assistant([call("toolu_early")])]
        parts += Array(repeating: filler(100_000), count: 200)
        parts += [assistant([text("Recent reason.")]), filler(2_000), assistant([call("toolu_recent")]), filler(500)]
        let file: TemporaryTranscript = try TemporaryTranscript(parts)
        defer { file.remove() }
        let reader: TranscriptReader = TranscriptReader(path: file.path)
        let recent: TranscriptReader.Lookup<String?> = reader.lastAssistantText(before: "toolu_recent")
        #expect(recent.value == "Recent reason.")
        #expect(recent.bytesRead <= 64 << 10)
        #expect(reader.outcome(of: "toolu_recent") == TranscriptReader.Lookup(value: .noResult, bytesRead: 64 << 10, reachedLimit: false))

        // The early call lies past the budget: nothing is found, and the result says the search was cut short
        let capped: TranscriptReader = TranscriptReader(path: file.path, maxBytes: 1 << 20)
        #expect(capped.lastAssistantText(before: "toolu_early") == TranscriptReader.Lookup(value: nil, bytesRead: 1 << 20, reachedLimit: true))
        #expect(capped.outcome(of: "toolu_early") == TranscriptReader.Lookup(value: .notFound, bytesRead: 1 << 20, reachedLimit: true))
        let early: TranscriptReader.Lookup<String?> = reader.lastAssistantText(before: "toolu_early")
        #expect(early.value == nil)
        #expect(early.reachedLimit)
        #expect(early.bytesRead == 16 << 20)

        // With a budget covering the file, the early call is found
        let whole: TranscriptReader = TranscriptReader(path: file.path, maxBytes: 32 << 20)
        #expect(whole.lastAssistantText(before: "toolu_early").value == "Early reason.")
        #expect(whole.outcome(of: "toolu_early").value == .noResult)
    }

    @Test("A line over the length cap is skipped without stopping the search")
    func longLine() throws {
        let file: TemporaryTranscript = try TemporaryTranscript([
            prompt("Go."),
            assistant([text("Before the long line.")]),
            filler(5 << 20),
            assistant([call("toolu_1")]),
            jsonLine(["type": "user", "message": ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "toolu_1", "content": "ok", "is_error": false],
            ]]]),
        ])
        defer { file.remove() }
        for chunkBytes in [1000, 64 << 10, 1 << 20] {
            let reader: TranscriptReader = TranscriptReader(path: file.path, maxLineBytes: 1 << 20, chunkBytes: chunkBytes)
            let found: TranscriptReader.Lookup<String?> = reader.lastAssistantText(before: "toolu_1")
            #expect(found.value == "Before the long line.")
            #expect(!found.reachedLimit)
            #expect(reader.outcome(of: "toolu_1").value == .succeeded)
        }
        // A call whose own line is over the cap cannot be read
        let big: TemporaryTranscript = try TemporaryTranscript([
            prompt("Go."),
            assistant([text("Writing a large file.")]),
            assistant([call("toolu_big", input: String(repeating: "x", count: 2 << 20))]),
        ])
        defer { big.remove() }
        let reader: TranscriptReader = TranscriptReader(path: big.path, maxLineBytes: 1 << 20)
        #expect(reader.lastAssistantText(before: "toolu_big").value == nil)
        #expect(TranscriptReader(path: big.path).lastAssistantText(before: "toolu_big").value == "Writing a large file.")
    }
}

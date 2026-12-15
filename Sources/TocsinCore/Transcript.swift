import Foundation

/// Reads the end of a Claude Code transcript (JSONL) backwards, never the whole file: Claude's last message before a
/// tool call (SPEC 3.4), and what became of a call after a terminal fallback (SPEC 3.2.8). Only lines that can
/// matter are decoded; the others are skipped by a byte search.
public struct TranscriptReader: Sendable {
    public let path: String
    /// Stops after reading this many bytes from the end.
    public var maxBytes: Int
    /// Lines longer than this (a huge tool input or API blob) are skipped without being kept in memory.
    public var maxLineBytes: Int
    public var chunkBytes: Int

    public init(path: String, maxBytes: Int = 16 << 20, maxLineBytes: Int = 4 << 20, chunkBytes: Int = 64 << 10) {
        self.path = path
        self.maxBytes = maxBytes
        self.maxLineBytes = maxLineBytes
        self.chunkBytes = chunkBytes
    }

    /// The transcript holding a call: a subagent's calls are in its own file, `<session>/subagents/agent-<id>.jsonl`,
    /// next to the session's transcript (verified with Claude Code 2.1.337).
    public static func path(transcriptPath: String, agentID: String?) -> String {
        guard let agentID, !agentID.isEmpty, !agentID.contains("/"), transcriptPath.hasSuffix(".jsonl") else { return transcriptPath }
        return String(transcriptPath.dropLast(".jsonl".count)) + "/subagents/agent-" + agentID + ".jsonl"
    }

    /// A search result, with how much of the file it took.
    public struct Lookup<Value: Sendable & Equatable>: Sendable, Equatable {
        public var value: Value
        public var bytesRead: Int
        /// The search stopped at `maxBytes` before the start of the file, so a missing answer is not conclusive.
        public var reachedLimit: Bool
    }

    /// What became of a tool call, from its `tool_result`.
    public enum Outcome: Sendable, Equatable {
        case succeeded
        /// The tool ran and failed, such as a command with a non-zero exit code.
        case failed
        /// Refused at Claude Code's permission prompt in the terminal.
        case rejected
        /// Refused by a hook (`PreToolUse:… hook error`), Tocsin's deny included.
        case blockedByHook
        /// The call is there but has no result yet: still running, or never run.
        case noResult
        /// The call is not in the part of the file that was read.
        case notFound
    }

    /// The text of Claude's last message before the call `toolUseID`, or before the end of the file when nil.
    /// Nil when the turn has no text before the call: text from an earlier prompt is not Claude's reason for this call.
    public func lastAssistantText(before toolUseID: String?) -> Lookup<String?> {
        guard var lines = BackwardLines(path: path, maxBytes: maxBytes, maxLineBytes: maxLineBytes, chunkBytes: chunkBytes) else {
            return Lookup(value: nil, bytesRead: 0, reachedLimit: false)
        }
        let idBytes: Data? = toolUseID.map { Data(("\"" + $0 + "\"").utf8) }
        var foundCall: Bool = toolUseID == nil
        var value: String?
        search: while let line = lines.next() {
            if !foundCall {
                guard let idBytes, line.range(of: idBytes) != nil, let blocks = TranscriptLine.blocks(line, type: "assistant"),
                      let index = blocks.firstIndex(where: { $0["type"] as? String == "tool_use" && $0["id"] as? String == toolUseID }) else {
                    continue
                }
                foundCall = true
                // Older transcripts keep the text and the call in one line
                if let text = TranscriptLine.text(of: blocks[..<index]) {
                    value = text
                    break search
                }
                continue
            }
            if line.range(of: TranscriptLine.assistant) != nil, line.range(of: TranscriptLine.textKey) != nil,
               let blocks = TranscriptLine.blocks(line, type: "assistant") {
                if let text = TranscriptLine.text(of: blocks[...]) {
                    value = text
                    break search
                }
            } else if line.range(of: TranscriptLine.user) != nil, line.range(of: TranscriptLine.toolResult) == nil,
                      TranscriptLine.isPrompt(line) {
                break search
            }
        }
        return Lookup(value: value, bytesRead: lines.bytesRead, reachedLimit: lines.reachedLimit && value == nil)
    }

    /// What became of the call `toolUseID`. A result is written after its call, so reading backwards meets the
    /// result first; meeting the call first means it has no result.
    public func outcome(of toolUseID: String) -> Lookup<Outcome> {
        guard var lines = BackwardLines(path: path, maxBytes: maxBytes, maxLineBytes: maxLineBytes, chunkBytes: chunkBytes) else {
            return Lookup(value: .notFound, bytesRead: 0, reachedLimit: false)
        }
        let idBytes: Data = Data(("\"" + toolUseID + "\"").utf8)
        while let line = lines.next() {
            guard line.range(of: idBytes) != nil, let object = TranscriptLine.object(line),
                  let blocks = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            switch object["type"] as? String {
            case "user":
                guard let block = blocks.first(where: { $0["type"] as? String == "tool_result" && $0["tool_use_id"] as? String == toolUseID }) else {
                    continue
                }
                let outcome: Outcome = TranscriptLine.outcome(of: block, toolUseResult: object["toolUseResult"])
                return Lookup(value: outcome, bytesRead: lines.bytesRead, reachedLimit: false)
            case "assistant":
                if blocks.contains(where: { $0["type"] as? String == "tool_use" && $0["id"] as? String == toolUseID }) {
                    return Lookup(value: .noResult, bytesRead: lines.bytesRead, reachedLimit: false)
                }
            default:
                continue
            }
        }
        return Lookup(value: .notFound, bytesRead: lines.bytesRead, reachedLimit: lines.reachedLimit)
    }
}

/// Decoding of the few transcript lines that matter.
enum TranscriptLine {
    static let assistant: Data = Data("\"assistant\"".utf8)
    static let user: Data = Data("\"user\"".utf8)
    static let toolResult: Data = Data("\"tool_result\"".utf8)
    static let textKey: Data = Data("\"text\"".utf8)

    static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    /// The content blocks of a message line of the given type.
    static func blocks(_ line: Data, type: String) -> [[String: Any]]? {
        guard let object = object(line), object["type"] as? String == type else { return nil }
        return (object["message"] as? [String: Any])?["content"] as? [[String: Any]]
    }

    /// The text blocks joined by blank lines; nil when there is no non-empty text.
    static func text(of blocks: ArraySlice<[String: Any]>) -> String? {
        let texts: [String] = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    /// A line where the user speaks (a prompt or an interruption), which starts a new turn; tool results do not.
    static func isPrompt(_ line: Data) -> Bool {
        guard let object = object(line), object["type"] as? String == "user",
              let content = (object["message"] as? [String: Any])?["content"] else { return false }
        if content is String { return true }
        guard let blocks = content as? [[String: Any]] else { return false }
        return !blocks.contains { $0["type"] as? String == "tool_result" }
    }

    static func outcome(of block: [String: Any], toolUseResult: Any?) -> TranscriptReader.Outcome {
        guard block["is_error"] as? Bool == true else { return .succeeded }
        let content: String = block["content"] as? String
            ?? ((block["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? "")
        if toolUseResult as? String == "User rejected tool use" || content.hasPrefix("The user doesn't want to proceed") {
            return .rejected
        }
        if content.hasPrefix("PreToolUse:"), content.contains("hook error") { return .blockedByHook }
        return .failed
    }
}

/// The lines of a file from the last to the first, read in chunks from the end, within a byte budget. Lines over
/// the length cap are dropped as they are read, so memory stays bounded by the cap and the chunk size.
struct BackwardLines {
    private let descriptor: Int32
    private let owner: DescriptorOwner
    private let maxBytes: Int
    private let maxLineBytes: Int
    private let chunkBytes: Int
    /// File bytes from `position` on, not yet returned.
    private var buffer: Data = Data()
    private var position: Int
    /// The line being read is over the cap: its bytes are dropped until its start is reached.
    private var skipping: Bool = false
    private(set) var bytesRead: Int = 0
    private(set) var reachedLimit: Bool = false

    init?(path: String, maxBytes: Int, maxLineBytes: Int, chunkBytes: Int) {
        let descriptor: Int32 = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info: stat = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
        owner = DescriptorOwner(descriptor)
        position = Int(info.st_size)
        self.maxBytes = max(maxBytes, 0)
        self.maxLineBytes = max(maxLineBytes, 1)
        self.chunkBytes = max(chunkBytes, 1)
    }

    /// The previous non-empty line, without its newline; nil at the start of the file or at the byte budget.
    mutating func next() -> Data? {
        while true {
            if let newline = buffer.lastIndex(of: UInt8(ascii: "\n")) {
                let line: Data = buffer[(newline + 1)...]
                buffer.removeSubrange(newline...)
                if skipping {
                    skipping = false
                    continue
                }
                if line.isEmpty || line.count > maxLineBytes { continue }
                return Data(line)
            }
            if position == 0 {
                defer { buffer = Data() }
                if skipping || buffer.isEmpty || buffer.count > maxLineBytes {
                    skipping = false
                    return nil
                }
                return buffer
            }
            guard bytesRead < maxBytes else {
                reachedLimit = true
                return nil
            }
            // A line longer than a chunk doubles the read, so long lines cost linear time
            let size: Int = min(max(chunkBytes, buffer.count), position, maxBytes - bytesRead)
            var chunk: Data = Data(count: size)
            let count: Int = chunk.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, size, off_t(position - size)) }
            guard count == size else {
                position = 0
                buffer = Data()
                return nil
            }
            position -= size
            bytesRead += size
            if skipping {
                // Keep only what may follow the start of the long line: the lines before it
                if let newline = chunk.lastIndex(of: UInt8(ascii: "\n")) {
                    buffer = Data(chunk[...newline])
                    buffer.removeLast()
                    skipping = false
                } else {
                    buffer = Data()
                }
                continue
            }
            chunk.append(buffer)
            buffer = chunk
            if buffer.count > maxLineBytes, !buffer.contains(UInt8(ascii: "\n")) {
                skipping = true
                buffer = Data()
            }
        }
    }
}

/// Closes a descriptor when the last copy of the reader that uses it goes away.
private final class DescriptorOwner {
    let descriptor: Int32

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        close(descriptor)
    }
}

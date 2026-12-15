import Foundation
import TocsinCore

/// A hook payload from Claude Code (see `docs/hook-behavior.md`), with the fields Tocsin uses.
struct HookInput {
    let event: String
    let toolName: String?
    let toolInput: [String: Any]
    let toolResponse: [String: Any]
    let context: EventContext
    let object: [String: Any]

    /// The largest payload read; a `Write` of a big file is the largest kind.
    static let maxBytes: Int = 64 << 20

    enum Failure: Error, CustomStringConvertible {
        case unreadable
        case tooLarge
        case notJSON

        var description: String {
            switch self {
            case .unreadable: "could not read the payload"
            case .tooLarge: "payload larger than 64 MiB"
            case .notJSON: "payload is not a JSON object"
            }
        }
    }

    init(data: Data) throws(Failure) {
        guard data.count <= HookInput.maxBytes else { throw .tooLarge }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw .notJSON }
        self.object = object
        event = object["hook_event_name"] as? String ?? ""
        toolName = object["tool_name"] as? String
        toolInput = object["tool_input"] as? [String: Any] ?? [:]
        toolResponse = object["tool_response"] as? [String: Any] ?? [:]
        context = EventContext(sessionID: object["session_id"] as? String, toolUseID: object["tool_use_id"] as? String,
                               promptID: object["prompt_id"] as? String, agentID: object["agent_id"] as? String,
                               agentType: object["agent_type"] as? String,
                               permissionMode: object["permission_mode"] as? String,
                               transcriptPath: object["transcript_path"] as? String, cwd: object["cwd"] as? String)
    }

    /// Reads standard input whole, up to the size cap.
    static func readStandardInput() throws(Failure) -> Data {
        var data: Data = Data()
        var buffer: [UInt8] = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count: Int = read(STDIN_FILENO, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw .unreadable
            }
            data.append(buffer, count: count)
            if data.count > maxBytes { throw .tooLarge }
        }
    }

    /// The tool call, or nil when the payload lacks what the tool needs.
    var call: ToolCall? {
        toolName.flatMap { ToolCall(toolName: $0, toolInput: toolInput) }
    }

    /// Claude's short description of a Bash call.
    var description: String? {
        (toolInput["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    var durationMs: Int? {
        (object["duration_ms"] as? NSNumber)?.intValue
    }

    /// The exit status of a finished Bash call: 0 after PostToolUse, the `Exit code N` line after a failure.
    var exitCode: Int? {
        guard toolName == "Bash" else { return nil }
        if event == "PostToolUse" { return 0 }
        guard let error = object["error"] as? String else { return nil }
        return HookInput.exitCode(in: error)
    }

    var interrupted: Bool? {
        if event == "PostToolUseFailure" { return object["is_interrupt"] as? Bool }
        return toolResponse["interrupted"] as? Bool
    }

    /// N from a first line reading `Exit code N`.
    static func exitCode(in error: String) -> Int? {
        let first: Substring = error.prefix { $0 != "\n" }
        guard first.hasPrefix("Exit code ") else { return nil }
        return Int(first.dropFirst("Exit code ".count).trimmingCharacters(in: .whitespaces))
    }
}

/// What the hook prints for PreToolUse. Nothing at all lets Claude Code go on as it would without Tocsin.
enum HookAnswer {
    case allow(reason: String)
    case deny(reason: String)
    case ask(reason: String)

    /// The JSON line Claude Code reads on standard output.
    var data: Data {
        let (decision, reason): (String, String) = switch self {
        case .allow(let reason): ("allow", reason)
        case .deny(let reason): ("deny", reason)
        case .ask(let reason): ("ask", reason)
        }
        let object: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PreToolUse",
                "permissionDecision": decision,
                "permissionDecisionReason": reason,
            ] as [String: Any],
        ]
        var data: Data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        data.append(UInt8(ascii: "\n"))
        return data
    }

    func write() {
        let bytes: Data = data
        bytes.withUnsafeBytes { raw in
            var offset: Int = 0
            while offset < raw.count {
                let written: Int = Darwin.write(STDOUT_FILENO, raw.baseAddress! + offset, raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return
                }
                offset += written
            }
        }
    }
}

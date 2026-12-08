import Foundation

/// Debug mode that records raw hook payloads, used to check the real hook schema (plan step 1.2).
/// For PreToolUse on Bash, a `PROBE_*` marker in the command picks the answer, so each behavior can be tried on demand.
enum Capture {
    /// Answers the probe can give, chosen by a marker in the Bash command.
    enum Probe: String, CaseIterable {
        case allow = "PROBE_ALLOW"
        case ask = "PROBE_ASK"
        case deny = "PROBE_DENY"
        case crash = "PROBE_CRASH"
        case exit1 = "PROBE_EXIT1"
        case sleep = "PROBE_SLEEP"
    }

    /// Saves the payload read from stdin into `directory`, then answers as the marker asks.
    static func run(directory: String) -> Never {
        let payload: Data = FileHandle.standardInput.readDataToEndOfFile()
        let object: [String: Any] = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
        let event: String = object["hook_event_name"] as? String ?? "unknown"
        let tool: String = object["tool_name"] as? String ?? "none"

        // One file per call, never overwritten
        let folder: URL = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name: String = "\(timestamp())-\(getpid())-\(sanitized(event))-\(sanitized(tool)).json"
        try? payload.write(to: folder.appendingPathComponent(name))

        guard event == "PreToolUse", let probe: Probe = probe(in: object) else { exit(0) }
        appendLine("\(name) \(probe.rawValue)", to: folder.appendingPathComponent("answers.log"))

        switch probe {
        case .allow, .ask, .deny:
            let decision: String = String(probe.rawValue.dropFirst("PROBE_".count)).lowercased()
            let output: [String: Any] = [
                "hookSpecificOutput": [
                    "hookEventName": "PreToolUse",
                    "permissionDecision": decision,
                    "permissionDecisionReason": "Tocsin probe answered \(decision)",
                ]
            ]
            if let data: Data = try? JSONSerialization.data(withJSONObject: output) {
                FileHandle.standardOutput.write(data)
            }
            exit(0)
        case .crash:
            abort()
        case .exit1:
            FileHandle.standardError.write(Data("Tocsin probe exited with 1\n".utf8))
            exit(1)
        case .sleep:
            // PROBE_SLEEP waits 5 s; PROBE_SLEEP_660 waits 660 s (beyond the default 600 s hook timeout)
            Thread.sleep(forTimeInterval: sleepSeconds(in: object))
            exit(0)
        }
    }

    /// Finds the first probe marker in a Bash command, if any.
    static func probe(in object: [String: Any]) -> Probe? {
        guard object["tool_name"] as? String == "Bash",
              let input: [String: Any] = object["tool_input"] as? [String: Any],
              let command: String = input["command"] as? String
        else { return nil }
        return Probe.allCases.first { command.contains($0.rawValue) }
    }

    /// Reads the duration of a `PROBE_SLEEP_<seconds>` marker, or 5 s for a bare `PROBE_SLEEP`.
    static func sleepSeconds(in object: [String: Any]) -> TimeInterval {
        let input: [String: Any] = object["tool_input"] as? [String: Any] ?? [:]
        let command: String = input["command"] as? String ?? ""
        guard let range: Range<String.Index> = command.range(of: "PROBE_SLEEP_") else { return 5 }
        let digits: String = String(command[range.upperBound...].prefix(while: { $0.isNumber }))
        return TimeInterval(digits) ?? 5
    }

    /// Sortable local time with milliseconds, safe for file names.
    static func timestamp() -> String {
        let formatter: DateFormatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss.SSS"
        return formatter.string(from: Date())
    }

    /// Keeps letters, digits, dashes and underscores only.
    static func sanitized(_ text: String) -> String {
        String(text.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
    }

    /// Appends one line to a text file, creating it if needed.
    static func appendLine(_ line: String, to url: URL) {
        let data: Data = Data((line + "\n").utf8)
        if let handle: FileHandle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

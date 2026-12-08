import Foundation

/// A message between the hook and the app: one JSON object per line, with the protocol version `v` and a `type`
/// (see `docs/ipc-protocol.md`).
public enum IPCMessage: Sendable, Equatable {
    /// The protocol version this build speaks.
    public static let version: Int = 1
    /// Lines longer than this are refused, to bound memory.
    public static let maxLineBytes: Int = 16 << 20

    /// Introduces a peer: `role` is `hook` or `app`. The server answers with its own.
    case hello(role: String, version: String)
    case ping
    case pong
    /// Fire-and-forget: a journal entry for the app (pre, decision or post).
    case event(JournalEntry)
    /// A red call waiting for the user; the hook keeps the connection open for the `decision`.
    case decisionRequest(DecisionRequest)
    case decision(DecisionReply)
    /// The receiver could not handle a message, such as an unsupported version or type.
    case error(id: String?, reason: String)
    /// A message this build does not know, kept so it can be answered with an error.
    case unknown(type: String, version: Int, id: String?)

    public var type: String {
        switch self {
        case .hello: "hello"
        case .ping: "ping"
        case .pong: "pong"
        case .event: "event"
        case .decisionRequest: "decision_request"
        case .decision: "decision"
        case .error: "error"
        case .unknown(let type, _, _): type
        }
    }

    /// The message as one JSON line, newline included.
    public func line(timeZone: TimeZone = .current) throws -> Data {
        var data: Data = try JSONLines.encoder(timeZone: timeZone).encode(Wire(self))
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// Reads one line (with or without its newline). Throws when it is not a JSON object with `v` and `type`.
    public init(line: Data) throws {
        self = try JSONLines.decoder(timeZone: .current).decode(Wire.self, from: line).message
    }
}

/// What a red call needs from the app.
public struct DecisionRequest: Sendable, Equatable {
    /// The pre event's id, repeated in the `decision`.
    public var id: String
    /// How long the hook waits before falling back to the terminal prompt.
    public var timeoutMs: Int
    public var entry: JournalEntry

    public init(entry: JournalEntry, timeoutMs: Int) {
        id = entry.id
        self.timeoutMs = timeoutMs
        self.entry = entry
    }
}

/// The user's answer to a `decision_request`.
public struct DecisionReply: Sendable, Equatable {
    public var id: String
    public var verdict: Verdict
    /// For "Always allow…": the entries created, already saved in `allowlist.json`.
    public var allowedBy: [String]?

    public enum Verdict: String, Codable, Sendable {
        case allow, deny
    }

    public init(id: String, verdict: Verdict, allowedBy: [String]? = nil) {
        self.id = id
        self.verdict = verdict
        self.allowedBy = allowedBy
    }
}

/// The flat JSON shape of a message: `v`, `type`, then the type's own keys.
private struct Wire: Codable {
    let message: IPCMessage

    init(_ message: IPCMessage) {
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case v, type, role, version, entry, id, decision, reason
        case timeoutMs = "timeout_ms"
        case allowedBy = "allowed_by"
    }

    init(from decoder: any Decoder) throws {
        let container: KeyedDecodingContainer<CodingKeys> = try decoder.container(keyedBy: CodingKeys.self)
        let version: Int = try container.decode(Int.self, forKey: .v)
        let type: String = try container.decode(String.self, forKey: .type)
        let id: String? = try? container.decodeIfPresent(String.self, forKey: .id)
        guard version == IPCMessage.version else {
            message = .unknown(type: type, version: version, id: id)
            return
        }
        do {
            switch type {
            case "hello":
                message = .hello(role: try container.decode(String.self, forKey: .role),
                                 version: try container.decode(String.self, forKey: .version))
            case "ping":
                message = .ping
            case "pong":
                message = .pong
            case "event":
                message = .event(try container.decode(JournalEntry.self, forKey: .entry))
            case "decision_request":
                var request: DecisionRequest = DecisionRequest(entry: try container.decode(JournalEntry.self, forKey: .entry),
                                                               timeoutMs: try container.decode(Int.self, forKey: .timeoutMs))
                request.id = try container.decode(String.self, forKey: .id)
                message = .decisionRequest(request)
            case "decision":
                message = .decision(DecisionReply(id: try container.decode(String.self, forKey: .id),
                                                  verdict: try container.decode(DecisionReply.Verdict.self, forKey: .decision),
                                                  allowedBy: try container.decodeIfPresent([String].self, forKey: .allowedBy)))
            case "error":
                message = .error(id: id, reason: try container.decode(String.self, forKey: .reason))
            default:
                message = .unknown(type: type, version: version, id: id)
            }
        } catch {
            // A known type with a bad body is answered like an unknown one
            message = .unknown(type: type, version: version, id: id)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container: KeyedEncodingContainer<CodingKeys> = encoder.container(keyedBy: CodingKeys.self)
        switch message {
        case .unknown(_, let version, let id):
            try container.encode(version, forKey: .v)
            try container.encodeIfPresent(id, forKey: .id)
        default:
            try container.encode(IPCMessage.version, forKey: .v)
        }
        try container.encode(message.type, forKey: .type)
        switch message {
        case .hello(let role, let version):
            try container.encode(role, forKey: .role)
            try container.encode(version, forKey: .version)
        case .ping, .pong, .unknown:
            break
        case .event(let entry):
            try container.encode(entry, forKey: .entry)
        case .decisionRequest(let request):
            try container.encode(request.id, forKey: .id)
            try container.encode(request.timeoutMs, forKey: .timeoutMs)
            try container.encode(request.entry, forKey: .entry)
        case .decision(let reply):
            try container.encode(reply.id, forKey: .id)
            try container.encode(reply.verdict, forKey: .decision)
            try container.encodeIfPresent(reply.allowedBy, forKey: .allowedBy)
        case .error(let id, let reason):
            try container.encodeIfPresent(id, forKey: .id)
            try container.encode(reason, forKey: .reason)
        }
    }
}

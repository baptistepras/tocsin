import Foundation

/// The hook's side of the socket. Every call is bounded in time and never fails loudly: the hook must not be
/// slowed down or stopped by the app.
public struct IPCClient: Sendable {
    public let socketPath: String
    /// The default budget of a fire-and-forget send.
    public static let sendTimeout: TimeInterval = 0.02

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    /// What became of a request.
    public enum Reply: Sendable, Equatable {
        case message(IPCMessage)
        /// No app listening, or it closed the connection without answering.
        case unreachable
        case timedOut
    }

    /// Sends a message without waiting for anything, giving up when `timeout` runs out. True when the whole line
    /// was handed to the system; the app may still not read it.
    @discardableResult
    public func send(_ message: IPCMessage, timeout: TimeInterval = IPCClient.sendTimeout) -> Bool {
        let deadline: Deadline = Deadline(after: timeout)
        guard let line = try? message.line() else { return false }
        guard case .connected(let descriptor) = UnixSocket.connect(socketPath, deadline: deadline) else { return false }
        defer { close(descriptor) }
        return UnixSocket.write(line, to: descriptor, until: deadline)
    }

    /// Sends a message and waits for the first line of the answer, all within `timeout`.
    public func request(_ message: IPCMessage, timeout: TimeInterval) -> Reply {
        let deadline: Deadline = Deadline(after: timeout)
        guard let line = try? message.line() else { return .unreachable }
        let descriptor: Int32
        switch UnixSocket.connect(socketPath, deadline: deadline) {
        case .connected(let connected): descriptor = connected
        case .unreachable: return .unreachable
        case .timedOut: return .timedOut
        }
        defer { close(descriptor) }
        guard UnixSocket.write(line, to: descriptor, until: deadline) else {
            return deadline.hasPassed ? .timedOut : .unreachable
        }
        var buffer: Data = Data()
        while true {
            switch UnixSocket.readLine(from: descriptor, buffer: &buffer, until: deadline, limit: IPCMessage.maxLineBytes) {
            case .line(let data):
                // A line that is not a message is skipped; the next one may be
                guard let reply = try? IPCMessage(line: data) else { continue }
                return .message(reply)
            case .closed, .tooLong:
                return .unreachable
            case .timedOut:
                return .timedOut
            }
        }
    }
}

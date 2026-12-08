@testable import TocsinTestSupport
@testable import TocsinCore
import Testing

/// A short socket path under the system's temporary directory (socket paths are limited to 103 bytes).
private func socketPath() -> String {
    PathTools.normalize(NSTemporaryDirectory()) + "/tx-" + UUID().uuidString.prefix(8) + ".sock"
}

private func sample(_ command: String = "git push", toolUseID: String = "toolu_01") -> JournalEntry {
    JournalEntry(event: .pre, call: .bash(command: command, runInBackground: false), level: .red,
                 project: Project(root: "/Users/user/proj"),
                 context: EventContext(sessionID: "s1", toolUseID: toolUseID, cwd: "/Users/user/proj"),
                 at: Date(timeIntervalSince1970: 1_796_860_800.25))
}

/// Messages received by a test server, with a way to wait for them.
private final class Inbox: @unchecked Sendable {
    private let lock: NSLock = NSLock()
    private var items: [IPCMessage] = []
    private var closed: [Int] = []
    private let arrivals: DispatchSemaphore = DispatchSemaphore(value: 0)
    private let closings: DispatchSemaphore = DispatchSemaphore(value: 0)

    func add(_ message: IPCMessage) {
        lock.withLock { items.append(message) }
        arrivals.signal()
    }

    func disconnected(_ connection: IPCConnection) {
        lock.withLock { closed.append(connection.id) }
        closings.signal()
    }

    /// The messages once `count` have arrived, or what came within the timeout.
    func messages(count: Int, timeout: TimeInterval = 5) -> [IPCMessage] {
        for _ in 0..<count where arrivals.wait(timeout: .now() + timeout) == .timedOut { break }
        return lock.withLock { items }
    }

    func disconnections(count: Int, timeout: TimeInterval = 5) -> [Int] {
        for _ in 0..<count where closings.wait(timeout: .now() + timeout) == .timedOut { break }
        return lock.withLock { closed }
    }
}

/// A server whose handler records every message and answers decision requests: allow, unless the command
/// contains "deny".
private func startServer(_ path: String, inbox: Inbox, delay: TimeInterval = 0) throws -> IPCServer {
    // A queue of its own, like the app's main thread: the shared global pool can run short of threads when the
    // other tests keep every core busy
    let replies: DispatchQueue = DispatchQueue(label: "tocsin.tests.replies")
    let server: IPCServer = IPCServer(socketPath: path, onDisconnect: { inbox.disconnected($0) }) { connection, message in
        inbox.add(message)
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        guard case .decisionRequest(let request) = message else { return }
        let verdict: DecisionReply.Verdict = request.entry.command?.contains("deny") == true ? .deny : .allow
        // Answer later, from another thread, as the app does once the user clicks
        replies.asyncAfter(deadline: .now() + 0.01) {
            connection.send(.decision(DecisionReply(id: request.id, verdict: verdict, allowedBy: verdict == .allow ? ["e1"] : nil)))
        }
    }
    try server.start()
    return server
}

private func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

@Suite("IPC: messages")
struct IPCMessageTests {
    @Test("Every message type round-trips as one versioned JSON line")
    func roundTrip() throws {
        let messages: [IPCMessage] = [
            .hello(role: "hook", version: "0.1.0"), .ping, .pong, .event(sample()),
            .decisionRequest(DecisionRequest(entry: sample(), timeoutMs: 120_000)),
            .decision(DecisionReply(id: "x", verdict: .deny)), .decision(DecisionReply(id: "x", verdict: .allow, allowedBy: ["e1"])),
            .error(id: "x", reason: "nope"), .error(id: nil, reason: "nope"),
        ]
        for message in messages {
            let line: Data = try message.line(timeZone: TimeZone(identifier: "Europe/Paris")!)
            #expect(line.last == UInt8(ascii: "\n") && line.dropLast().allSatisfy { $0 != UInt8(ascii: "\n") })
            #expect(try IPCMessage(line: line) == message, "\(message.type)")
        }
    }

    @Test("Keys are snake_case and flat")
    func keys() throws {
        let request: IPCMessage = .decisionRequest(DecisionRequest(entry: sample(), timeoutMs: 120_000))
        let json: [String: Any] = try #require(try JSONSerialization.jsonObject(with: request.line()) as? [String: Any])
        #expect(json["v"] as? Int == 1 && json["type"] as? String == "decision_request")
        #expect(json["id"] as? String == sample().id && json["timeout_ms"] as? Int == 120_000)
        #expect((json["entry"] as? [String: Any])?["command"] as? String == "git push")
        let reply: [String: Any] = try #require(try JSONSerialization.jsonObject(
            with: IPCMessage.decision(DecisionReply(id: "x", verdict: .allow, allowedBy: ["e1"])).line()) as? [String: Any])
        #expect(reply["decision"] as? String == "allow" && reply["allowed_by"] as? [String] == ["e1"])
    }

    @Test("Other versions, unknown types and bad bodies are read as unknown; non-messages throw")
    func unknown() throws {
        #expect(try IPCMessage(line: Data(#"{"v": 2, "type": "event", "id": "a", "new": true}"#.utf8)) == .unknown(type: "event", version: 2, id: "a"))
        #expect(try IPCMessage(line: Data(#"{"v": 1, "type": "subscribe"}"#.utf8)) == .unknown(type: "subscribe", version: 1, id: nil))
        #expect(try IPCMessage(line: Data(#"{"v": 1, "type": "decision", "id": "a", "decision": "maybe"}"#.utf8))
            == .unknown(type: "decision", version: 1, id: "a"))
        // Unknown keys are ignored
        #expect(try IPCMessage(line: Data(#"{"v": 1, "type": "ping", "extra": [1]}"#.utf8)) == .ping)
        for bad in ["", "garbage", "[1]", #"{"type": "ping"}"#, #"{"v": "1", "type": "ping"}"#] {
            #expect(throws: (any Error).self) { try IPCMessage(line: Data(bad.utf8)) }
        }
    }
}

@Suite("IPC: client and server")
struct IPCExchangeTests {
    @Test("Round trip: hello, ping, events and decisions")
    func roundTrip() throws {
        let path: String = socketPath()
        let inbox: Inbox = Inbox()
        let server: IPCServer = try startServer(path, inbox: inbox)
        defer { server.stop() }
        let client: IPCClient = IPCClient(socketPath: path)

        #expect(client.request(.hello(role: "hook", version: Tocsin.version), timeout: 5) == .message(.hello(role: "app", version: Tocsin.version)))
        #expect(client.request(.ping, timeout: 5) == .message(.pong))
        #expect(client.send(.event(sample("ls"))))
        let allow: DecisionRequest = DecisionRequest(entry: sample("git push"), timeoutMs: 2000)
        #expect(client.request(.decisionRequest(allow), timeout: 5) == .message(.decision(DecisionReply(id: allow.id, verdict: .allow, allowedBy: ["e1"]))))
        let deny: DecisionRequest = DecisionRequest(entry: sample("deny me", toolUseID: "toolu_02"), timeoutMs: 2000)
        #expect(client.request(.decisionRequest(deny), timeout: 5) == .message(.decision(DecisionReply(id: deny.id, verdict: .deny))))

        // hello and ping are answered by the server itself; the rest reaches the handler, in order
        #expect(inbox.messages(count: 3) == [.event(sample("ls")), .decisionRequest(allow), .decisionRequest(deny)])
    }

    @Test("Messages the server cannot read are answered with an error")
    func errors() throws {
        let path: String = socketPath()
        let inbox: Inbox = Inbox()
        let server: IPCServer = try startServer(path, inbox: inbox)
        defer { server.stop() }
        let client: IPCClient = IPCClient(socketPath: path)
        #expect(client.request(.unknown(type: "decision_request", version: 2, id: "a"), timeout: 2)
            == .message(.error(id: "a", reason: "unsupported protocol version 2")))
        #expect(client.request(.unknown(type: "subscribe", version: 1, id: nil), timeout: 2)
            == .message(.error(id: nil, reason: "unknown message type subscribe")))

        // A garbage line does not end the connection: the next line is still read
        guard case .connected(let descriptor) = UnixSocket.connect(path, deadline: Deadline(after: 1)) else {
            Issue.record("no connection")
            return
        }
        defer { close(descriptor) }
        #expect(UnixSocket.write(Data("garbage\n\n".utf8) + (try IPCMessage.ping.line()), to: descriptor, until: Deadline(after: 1)))
        var buffer: Data = Data()
        for expected in [IPCMessage.error(id: nil, reason: "not a message"), .pong] {
            guard case .line(let line) = UnixSocket.readLine(from: descriptor, buffer: &buffer, until: Deadline(after: 2), limit: 1 << 20) else {
                Issue.record("no answer")
                return
            }
            #expect(try IPCMessage(line: line) == expected)
        }
        #expect(inbox.messages(count: 0).isEmpty)
    }

    @Test("Concurrent red calls each get their own decision")
    func concurrentRequests() throws {
        let path: String = socketPath()
        let server: IPCServer = try startServer(path, inbox: Inbox())
        defer { server.stop() }
        let client: IPCClient = IPCClient(socketPath: path)
        let wrong: Counter = Counter()
        DispatchQueue.concurrentPerform(iterations: 16) { index in
            let command: String = index.isMultiple(of: 2) ? "git push \(index)" : "deny \(index)"
            let request: DecisionRequest = DecisionRequest(entry: sample(command, toolUseID: "toolu_\(index)"), timeoutMs: 5000)
            let expected: DecisionReply = index.isMultiple(of: 2) ? DecisionReply(id: request.id, verdict: .allow, allowedBy: ["e1"])
                                                                  : DecisionReply(id: request.id, verdict: .deny)
            if client.request(.decisionRequest(request), timeout: 5) != .message(.decision(expected)) { wrong.increment() }
        }
        #expect(wrong.value == 0)
    }

    @Test("A hook that goes away while waiting is reported, so its banner can stop waiting")
    func disconnect() throws {
        let path: String = socketPath()
        let inbox: Inbox = Inbox()
        let server: IPCServer = IPCServer(socketPath: path, onDisconnect: { inbox.disconnected($0) }) { _, message in
            inbox.add(message)  // never answers
        }
        try server.start()
        defer { server.stop() }
        let request: DecisionRequest = DecisionRequest(entry: sample(), timeoutMs: 100)
        #expect(IPCClient(socketPath: path).request(.decisionRequest(request), timeout: 0.1) == .timedOut)
        #expect(inbox.messages(count: 1) == [.decisionRequest(request)])
        #expect(inbox.disconnections(count: 1).count == 1)
    }
}

@Suite("IPC: no server, slow server")
struct IPCFailureTests {
    @Test("With no app, the hook returns at once", arguments: [false, true])
    func noServer(staleSocket: Bool) throws {
        let path: String = socketPath()
        defer { unlink(path) }
        if staleSocket {
            // A socket file left behind by a crashed app: nobody listens on it
            let descriptor: Int32 = UnixSocket.makeSocket()
            var address: sockaddr_un = try #require(UnixSocket.address(path))
            let bound: Int32 = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            #expect(bound == 0)
            close(descriptor)
        }
        let client: IPCClient = IPCClient(socketPath: path)
        var sent: Bool = true
        let sendTime: Duration = ContinuousClock().measure { sent = client.send(.event(sample())) }
        #expect(!sent && seconds(sendTime) < 0.05)
        var reply: IPCClient.Reply = .timedOut
        let requestTime: Duration = ContinuousClock().measure {
            reply = client.request(.decisionRequest(DecisionRequest(entry: sample(), timeoutMs: 120_000)), timeout: 120)
        }
        #expect(reply == .unreachable && seconds(requestTime) < 0.05)
        #expect(IPCClient(socketPath: "/" + String(repeating: "x", count: 200)).send(.ping) == false)
    }

    @Test("A busy app does not slow down events: the hook never waits for it")
    func busyServer() throws {
        let path: String = socketPath()
        let inbox: Inbox = Inbox()
        let server: IPCServer = try startServer(path, inbox: inbox, delay: 0.5)
        defer { server.stop() }
        let client: IPCClient = IPCClient(socketPath: path)
        for index in 0..<3 {
            var sent: Bool = false
            let time: Duration = ContinuousClock().measure { sent = client.send(.event(sample("echo \(index)"))) }
            #expect(sent && seconds(time) < 0.05, "event \(index) took \(time)")
        }
        #expect(inbox.messages(count: 3, timeout: 5).count == 3)
    }

    @Test("An app that stops reading costs the hook its send budget at most; a request times out")
    func stuckServer() throws {
        let path: String = socketPath()
        defer { unlink(path) }
        // Listens but never accepts nor reads
        let descriptor: Int32 = UnixSocket.makeSocket()
        defer { close(descriptor) }
        var address: sockaddr_un = try #require(UnixSocket.address(path))
        let bound: Int32 = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(bound == 0 && listen(descriptor, 8) == 0)
        let client: IPCClient = IPCClient(socketPath: path)

        var large: JournalEntry = sample()
        large.description = String(repeating: "x", count: 4 << 20)
        var sent: Bool = true
        let sendTime: Duration = ContinuousClock().measure { sent = client.send(.event(large), timeout: 0.05) }
        #expect(!sent && seconds(sendTime) >= 0.05 && seconds(sendTime) < 0.5, "took \(sendTime)")

        var reply: IPCClient.Reply = .unreachable
        let requestTime: Duration = ContinuousClock().measure {
            reply = client.request(.decisionRequest(DecisionRequest(entry: sample(), timeoutMs: 300)), timeout: 0.3)
        }
        #expect(reply == .timedOut && seconds(requestTime) >= 0.3 && seconds(requestTime) < 1, "took \(requestTime)")
    }
}

@Suite("IPC: server lifecycle")
struct IPCServerLifecycleTests {
    @Test("The socket is the user's only, one server at a time, and removed on stop")
    func lifecycle() throws {
        let path: String = socketPath()
        let server: IPCServer = try startServer(path, inbox: Inbox())
        var info: stat = stat()
        #expect(lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK && info.st_mode & 0o777 == 0o600)
        #expect(throws: IPCServer.StartError.alreadyRunning) { try IPCServer(socketPath: path) { _, _ in }.start() }
        server.stop()
        #expect(lstat(path, &info) != 0)
        #expect(IPCClient(socketPath: path).request(.ping, timeout: 1) == .unreachable)
        // Restarting after a stop works
        let again: IPCServer = try startServer(path, inbox: Inbox())
        #expect(IPCClient(socketPath: path).request(.ping, timeout: 1) == .message(.pong))
        again.stop()
    }

    @Test("A stale socket is replaced; anything else at the path is left alone")
    func stalePaths() throws {
        let stale: String = socketPath()
        let descriptor: Int32 = UnixSocket.makeSocket()
        var address: sockaddr_un = try #require(UnixSocket.address(stale))
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(descriptor)
        let server: IPCServer = try startServer(stale, inbox: Inbox())
        #expect(IPCClient(socketPath: stale).request(.ping, timeout: 1) == .message(.pong))
        server.stop()

        let file: String = socketPath()
        defer { unlink(file) }
        try AtomicFile.write(Data("keep".utf8), to: file)
        #expect(throws: IPCServer.StartError.notASocket) { try IPCServer(socketPath: file) { _, _ in }.start() }
        #expect(AtomicFile.read(file, limit: 10) == .contents(Data("keep".utf8)))
        #expect(throws: IPCServer.StartError.pathTooLong) {
            try IPCServer(socketPath: "/tmp/" + String(repeating: "x", count: 120)) { _, _ in }.start()
        }
    }
}

/// A thread-safe count.
private final class Counter: @unchecked Sendable {
    private let lock: NSLock = NSLock()
    private var count: Int = 0

    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

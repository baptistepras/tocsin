import Foundation
import TocsinCore

/// The socket the hooks talk to (`docs/ipc-protocol.md`). Messages are read on the server's queue and handled on
/// the main thread, in the order they came.
@MainActor
final class EventServer {
    private let server: IPCServer

    init(layout: StorageLayout, store: EventStore) {
        server = IPCServer(socketPath: layout.socket) { [weak store] connection, message in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let store else { return }
                    EventServer.handle(message, from: connection, store: store)
                }
            }
        }
    }

    /// Listens until `stop()`. Fails when another app already listens in this Tocsin folder.
    func start() throws {
        try server.start()
    }

    func stop() {
        server.stop()
    }

    private static func handle(_ message: IPCMessage, from connection: IPCConnection, store: EventStore) {
        switch message {
        case .event(let entry):
            store.receive(entry)
        case .decisionRequest(let request):
            store.receive(request.entry)
            // Until the banners exist (step 6.3), red calls go straight back to Claude Code's prompt instead of
            // waiting out the blocking timeout with nothing on screen
            connection.send(.error(id: request.id, reason: "red banners are not available yet"))
            connection.close()
        default:
            break
        }
    }
}

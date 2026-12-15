import Foundation
import TocsinCore

/// The socket the hooks talk to (`docs/ipc-protocol.md`). Messages are read on the server's queue and handled on
/// the main thread, in the order they came.
@MainActor
final class EventServer {
    private let server: IPCServer

    init(layout: StorageLayout, store: EventStore, banners: BannerCenter) {
        server = IPCServer(socketPath: layout.socket, onDisconnect: { [weak banners] connection in
            let id: Int = connection.id
            DispatchQueue.main.async { MainActor.assumeIsolated { banners?.connectionClosed(id) } }
        }, handler: { [weak store, weak banners] connection, message in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let store, let banners else { return }
                    EventServer.handle(message, from: connection, store: store, banners: banners)
                }
            }
        })
    }

    /// Listens until `stop()`. Fails when another app already listens in this Tocsin folder.
    func start() throws {
        try server.start()
    }

    func stop() {
        server.stop()
    }

    private static func handle(_ message: IPCMessage, from connection: IPCConnection, store: EventStore, banners: BannerCenter) {
        switch message {
        case .event(let entry):
            store.receive(entry)
            banners.model.tracker.observe(entry)
            if entry.event == .pre, entry.level != .normal { banners.show(entry) }
        case .decisionRequest(let request):
            store.receive(request.entry)
            banners.ask(request, connection: connection)
        default:
            break
        }
    }
}

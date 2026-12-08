import SwiftUI
import TocsinCore

/// Entry point of the macOS app. Placeholder window until phase 6.
@main
struct TocsinApp: App {
    var body: some Scene {
        Window("Tocsin", id: "main") {
            Text("Tocsin \(Tocsin.version)")
                .frame(minWidth: 320, minHeight: 160)
        }
    }
}

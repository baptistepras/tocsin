import AppKit
import SwiftUI
import TocsinCore

/// The optional menu bar icon (SPEC 8), off by default: a bell, the unseen count beside it in the color of the
/// highest unseen level, and a menu to open Tocsin or quit.
@MainActor
final class MenuBarIcon: NSObject {
    private let model: AppModel
    private let open: () -> Void
    private var item: NSStatusItem?

    init(model: AppModel, open: @escaping () -> Void) {
        self.model = model
        self.open = open
    }

    /// Adds or removes the icon as the settings say, and refreshes its count and menu.
    func update() {
        guard model.settings.menuBarIcon else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        let item: NSStatusItem = self.item ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        let image: NSImage? = NSImage(systemSymbolName: "bell.fill", accessibilityDescription: "Tocsin")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.imagePosition = .imageLeading
        let count: Int = model.events.unseen.count
        if count > 0, let level = model.events.highestUnseen {
            let color: NSColor = NSColor(Color(level: level, colors: model.settings.banners.colors))
            item.button?.attributedTitle = NSAttributedString(string: " \(count)", attributes: [
                .foregroundColor: color, .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
            ])
        } else {
            item.button?.title = ""
        }
        let menu: NSMenu = NSMenu()
        let show: NSMenuItem = NSMenuItem(title: model.localizer.tr("menu-bar.open"), action: #selector(openWindow), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: model.localizer.tr("app.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        item.menu = menu
    }

    @objc private func openWindow() {
        open()
    }
}

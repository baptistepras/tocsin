import AppKit

/// The menu bar menus, built in code (there is no nib) and built again when the language changes.
@MainActor
enum MainMenu {
    static func install(_ localizer: Localizer, showMainWindow: Selector, showSettings: Selector) {
        let bar: NSMenu = NSMenu()

        let app: NSMenu = NSMenu()
        app.addItem(item(localizer.tr("app.about"), #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        app.addItem(.separator())
        app.addItem(item(localizer.tr("app.settings"), showSettings, ","))
        app.addItem(.separator())
        app.addItem(item(localizer.tr("app.hide"), #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item(localizer.tr("app.hide-others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(item(localizer.tr("app.show-all"), #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item(localizer.tr("app.quit"), #selector(NSApplication.terminate(_:)), "q"))
        add(app, title: "Tocsin", to: bar)

        let edit: NSMenu = NSMenu(title: localizer.tr("edit.menu"))
        edit.addItem(item(localizer.tr("edit.undo"), Selector(("undo:")), "z"))
        edit.addItem(item(localizer.tr("edit.redo"), Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item(localizer.tr("edit.cut"), #selector(NSText.cut(_:)), "x"))
        edit.addItem(item(localizer.tr("edit.copy"), #selector(NSText.copy(_:)), "c"))
        edit.addItem(item(localizer.tr("edit.paste"), #selector(NSText.paste(_:)), "v"))
        edit.addItem(item(localizer.tr("edit.select-all"), #selector(NSText.selectAll(_:)), "a"))
        add(edit, title: edit.title, to: bar)

        let window: NSMenu = NSMenu(title: localizer.tr("window.menu"))
        window.addItem(item(localizer.tr("window.close"), #selector(NSWindow.performClose(_:)), "w"))
        window.addItem(item(localizer.tr("window.minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item(localizer.tr("window.zoom"), #selector(NSWindow.performZoom(_:))))
        window.addItem(.separator())
        window.addItem(item(localizer.tr("window.main"), showMainWindow, "0"))
        window.addItem(.separator())
        window.addItem(item(localizer.tr("window.front"), #selector(NSApplication.arrangeInFront(_:))))
        add(window, title: window.title, to: bar)

        NSApplication.shared.mainMenu = bar
        NSApplication.shared.windowsMenu = window
    }

    /// An item sent to the first responder, so the window or app that can handle it does.
    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item: NSMenuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func add(_ menu: NSMenu, title: String, to bar: NSMenu) {
        let holder: NSMenuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        bar.addItem(holder)
    }
}

import AppKit
import BrightsideCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: BrightsideEngine?
    private var statusMenu: StatusMenuController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.makeMainMenu()
        let engine = BrightsideEngine(store: SettingsStore())
        statusMenu = StatusMenuController(engine: engine)
        engine.start()
        self.engine = engine
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.stop()
    }

    /// A menu bar app never shows its main menu, but the menu still supplies the standard
    /// keyboard shortcuts while the Settings window is in front.
    private static func makeMainMenu() -> NSMenu {
        let shortcuts = NSMenu()
        shortcuts.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        shortcuts.addItem(NSMenuItem(title: "Quit Brightside", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let item = NSMenuItem()
        item.submenu = shortcuts
        let main = NSMenu()
        main.addItem(item)
        return main
    }
}

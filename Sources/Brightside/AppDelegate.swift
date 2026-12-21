import AppKit
import BrightsideCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: BrightsideEngine?
    private var statusMenu: StatusMenuController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let engine = BrightsideEngine(store: SettingsStore())
        statusMenu = StatusMenuController(engine: engine)
        engine.start()
        self.engine = engine
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine?.stop()
    }
}

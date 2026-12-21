import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// Menu bar only: no Dock icon and no app switcher entry, even when run outside the bundle.
app.setActivationPolicy(.accessory)
app.run()

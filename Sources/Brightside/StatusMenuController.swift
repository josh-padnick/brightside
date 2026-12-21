import AppKit
import BrightsideCore
import ServiceManagement
import os

/// The menu bar icon and its menu. The menu is rebuilt every time it opens, so the per-display
/// sliders always match what is connected and how bright each display currently is.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "menu")

    private let engine: BrightsideEngine
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    init(engine: BrightsideEngine) {
        self.engine = engine
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        statusItem.button?.image = SunIcon.menuBarImage()
        engine.onChange = { [weak self] in self?.renderIcon() }
        renderIcon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, let window = statusItem.button?.window else { return }
            Self.log.info(
                "status item at \(NSStringFromRect(window.frame), privacy: .public), visible: \(window.occlusionState.contains(.visible))")
        }
    }

    private func renderIcon() {
        guard let button = statusItem.button else { return }
        let settings = engine.settings
        let idle = !settings.keysFollowCursor && !settings.dimInactive
        button.appearsDisabled = idle || engine.keyAccess == .needsPermission || engine.keyAccess == .unavailable
        button.toolTip =
            switch engine.keyAccess {
            case .active: "Brightside: brightness keys follow your cursor"
            case .needsPermission: "Brightside needs Accessibility access to use the brightness keys"
            case .unavailable: "Brightside couldn't take over the brightness keys"
            case .off: idle ? "Brightside is off" : "Brightside is dimming inactive displays"
            }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        engine.refreshBrightness()
        menu.removeAllItems()
        let settings = engine.settings

        menu.addItem(.sectionHeader(title: "Brightness"))
        for display in engine.displays {
            let id = display.id
            let slider = SliderMenuItemView(title: display.name, value: display.brightness, range: 0...1) { [weak self] value in
                self?.engine.setBrightness(value, for: id)
            }
            let item = NSMenuItem()
            item.view = slider
            item.toolTip = display.control.title
            menu.addItem(item)
        }

        menu.addItem(.separator())
        menu.addItem(item("Brightness Keys Follow Cursor", #selector(toggleKeysFollowCursor), on: settings.keysFollowCursor))
        if engine.keyAccess == .needsPermission {
            let allow = item("Allow Accessibility Access…", #selector(allowAccessibility))
            allow.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Needs permission")?
                .withSymbolConfiguration(.init(paletteColors: [.systemOrange]))
            allow.toolTip = "Brightside needs Accessibility access to take over the brightness keys."
            menu.addItem(allow)
            let hint = NSMenuItem(title: "Until then, use fn + brightness keys", action: nil, keyEquivalent: "")
            hint.isEnabled = false
            hint.indentationLevel = 1
            menu.addItem(hint)
        }
        if engine.keyAccess == .unavailable {
            let note = NSMenuItem(title: "Brightness keys unavailable; use fn + brightness keys", action: nil, keyEquivalent: "")
            note.isEnabled = false
            note.indentationLevel = 1
            menu.addItem(note)
        }

        menu.addItem(.separator())
        menu.addItem(item("Dim Inactive Displays", #selector(toggleDimInactive), on: settings.dimInactive))
        let level = NSMenuItem()
        level.view = SliderMenuItemView(title: "Dim Level", value: settings.dimLevel, range: BrightsideSettings.dimLevelRange) {
            [weak self] value in
            self?.engine.update { $0.dimLevel = value }
        }
        menu.addItem(level)

        menu.addItem(.separator())
        menu.addItem(item("Launch at Login", #selector(toggleLaunchAtLogin), on: SMAppService.mainApp.status == .enabled))
        menu.addItem(.separator())
        menu.addItem(item("About Brightside", #selector(showAbout)))
        menu.addItem(NSMenuItem(title: "Quit Brightside", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector, on: Bool? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        if let on {
            item.state = on ? .on : .off
        }
        return item
    }

    // MARK: Actions

    @objc private func toggleKeysFollowCursor() {
        engine.update { $0.keysFollowCursor.toggle() }
    }

    @objc private func allowAccessibility() {
        engine.openAccessibilitySettings()
    }

    @objc private func toggleDimInactive() {
        engine.update { $0.dimInactive.toggle() }
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else {
                showError("Couldn't change Launch at Login", error)
            }
        }
    }

    @objc private func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(
                string: "Your brightness keys follow your cursor.",
                attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]
            )
        ])
    }

    private func showError(_ message: String, _ error: Error) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}

import AppKit
import BrightsideCore
import os

/// The menu bar icon and its menu. The menu is rebuilt every time it opens, so the per-display
/// sliders always match what is connected and how bright each display currently is.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private static let log = Logger(subsystem: "app.brightside.Brightside", category: "menu")

    private let engine: BrightsideEngine
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let settingsWindow: SettingsWindowController
    /// The rows of the menu as last built, kept up to date while it's open.
    private var displayRows: [DisplayID: DisplayMenuRow] = [:]
    private var dimRow: SwitchMenuRow?

    init(engine: BrightsideEngine) {
        self.engine = engine
        settingsWindow = SettingsWindowController(engine: engine)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        // Nothing in the menu has a checkmark, so don't leave a gap for one.
        menu.showsStateColumn = false
        menu.minimumWidth = MenuMetrics.width
        statusItem.menu = menu
        statusItem.button?.image = SunIcon.menuBarImage()
        engine.onChange = { [weak self] in self?.refresh() }
        renderIcon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, let window = statusItem.button?.window else { return }
            Self.log.info(
                "status item at \(NSStringFromRect(window.frame), privacy: .public), visible: \(window.occlusionState.contains(.visible))")
        }
    }

    private func refresh() {
        renderIcon()
        for display in engine.displays {
            displayRows[display.id]?.show(display.brightness)
        }
        dimRow?.show(engine.settings.dimInactive)
        settingsWindow.refresh()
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

        displayRows.removeAll()
        for display in engine.displays {
            let id = display.id
            let row = DisplayMenuRow(name: display.name, isBuiltIn: display.isBuiltIn, brightness: display.brightness) {
                [weak self] value in
                self?.engine.setBrightness(value, for: id)
            }
            row.toolTip = display.control.title
            displayRows[id] = row
            menu.addItem(item(showing: row))
        }

        if engine.keyAccess == .needsPermission {
            menu.addItem(.separator())
            let allow = item("Allow Accessibility Access…", #selector(allowAccessibility))
            allow.attributedTitle = Self.warningTitle(allow.title)
            allow.toolTip = "Brightside needs Accessibility access to take over the brightness keys."
            menu.addItem(allow)
            menu.addItem(note("Until then, use fn + brightness keys"))
        }
        if engine.keyAccess == .unavailable {
            menu.addItem(.separator())
            menu.addItem(note("Brightness keys unavailable; use fn + brightness keys"))
        }

        menu.addItem(.separator())
        let dimRow = SwitchMenuRow(title: "Dim Inactive Displays", isOn: engine.settings.dimInactive) { [weak self] isOn in
            self?.engine.update { $0.dimInactive = isOn }
        }
        self.dimRow = dimRow
        menu.addItem(item(showing: dimRow))

        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(showSettings), key: ","))
        menu.addItem(NSMenuItem(title: "Quit Brightside", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    /// Puts the warning symbol in the title itself, since macOS doesn't always show a menu item's
    /// image.
    private static func warningTitle(_ title: String) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let symbol = NSTextAttachment()
        symbol.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Needs permission")?
            .withSymbolConfiguration(
                .init(pointSize: font.pointSize, weight: .regular).applying(.init(paletteColors: [.white, .systemOrange])))
        let result = NSMutableAttributedString(attachment: symbol)
        result.append(NSAttributedString(string: "  \(title)"))
        result.addAttribute(.font, value: font, range: NSRange(location: 0, length: result.length))
        return result
    }

    private func item(showing view: NSView) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = view
        return item
    }

    private func note(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: Actions

    @objc private func allowAccessibility() {
        engine.openAccessibilitySettings()
    }

    @objc private func showSettings() {
        settingsWindow.show()
    }
}

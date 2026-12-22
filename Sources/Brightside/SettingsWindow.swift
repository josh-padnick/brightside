import AppKit
import BrightsideCore
import ServiceManagement
import SwiftUI

/// Shows the Settings window, creating it the first time.
@MainActor
final class SettingsWindowController {
    private let model: SettingsModel
    private var window: NSWindow?

    init(engine: BrightsideEngine) {
        model = SettingsModel(engine: engine)
    }

    func show() {
        model.refresh()
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Call when settings or key access changed outside the window.
    func refresh() {
        if window?.isVisible == true {
            model.refresh()
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        window.title = "Brightside Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}

/// Presents the engine's settings to SwiftUI. The engine stays the only copy of them.
@MainActor
final class SettingsModel: ObservableObject {
    private let engine: BrightsideEngine
    @Published var pane: SettingsPane? = .keys

    init(engine: BrightsideEngine) {
        self.engine = engine
    }

    var settings: BrightsideSettings { engine.settings }
    var keyAccess: BrightsideEngine.KeyAccess { engine.keyAccess }
    var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func refresh() {
        objectWillChange.send()
    }

    func binding<Value>(_ keyPath: WritableKeyPath<BrightsideSettings, Value>) -> Binding<Value> {
        Binding(
            get: { self.engine.settings[keyPath: keyPath] },
            set: { value in
                self.engine.update { $0[keyPath: keyPath] = value }
                self.refresh()
            })
    }

    func allowAccessibility() {
        engine.openAccessibilitySettings()
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else {
                let alert = NSAlert()
                alert.messageText = "Couldn't change Launch at Login"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
        refresh()
    }
}

enum SettingsPane: CaseIterable {
    case keys, stepSize, inactiveDisplays, general

    var title: String {
        switch self {
        case .keys: "Brightness Keys"
        case .stepSize: "Step Size"
        case .inactiveDisplays: "Inactive Displays"
        case .general: "General"
        }
    }

    var symbol: String {
        switch self {
        case .keys: "keyboard"
        case .stepSize: "sun.max"
        case .inactiveDisplays: "moon"
        case .general: "gearshape"
        }
    }
}

/// A sidebar of panes, each about one thing.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsPane.allCases, id: \.self, selection: $model.pane) { pane in
                Label {
                    Text(pane.title).fontWeight(.regular)
                } icon: {
                    Image(systemName: pane.symbol).foregroundStyle(.secondary)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 180)
            Divider()
            Form { content }
                .formStyle(.grouped)
                .frame(width: 400)
        }
        .frame(height: 230)
    }

    @ViewBuilder private var content: some View {
        switch model.pane ?? .keys {
        case .keys: keys
        case .stepSize: stepSize
        case .inactiveDisplays: inactiveDisplays
        case .general: general
        }
    }

    @ViewBuilder private var keys: some View {
        Section {
            Toggle(isOn: model.binding(\.keysFollowCursor)) {
                Text("Follow the cursor")
                Text("The brightness keys change the display you're pointing at.")
            }
        }
        if model.keyAccess == .needsPermission {
            Section {
                LabeledContent {
                    Button("Allow…") { model.allowAccessibility() }
                } label: {
                    Label {
                        Text("Needs Accessibility access")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private var stepSize: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text("Change per key press")
                Picker("Change per key press", selection: model.binding(\.stepSize)) {
                    ForEach(StepSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                StepPreview(count: model.settings.stepSize.steps)
            }
            .disabled(!model.settings.keysFollowCursor)
        } footer: {
            Text(stepDescription)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var inactiveDisplays: some View {
        Section {
            Toggle(isOn: model.binding(\.dimInactive)) {
                Text("Dim inactive displays")
                Text("Darkens every display except the one you're pointing at.")
            }
            LabeledContent("Dim by") {
                HStack {
                    Slider(value: model.binding(\.dimLevel), in: BrightsideSettings.dimLevelRange)
                        .labelsHidden()
                        .accessibilityLabel("Dim by")
                        .frame(width: 150)
                    Text(model.settings.dimLevel, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
            }
            .disabled(!model.settings.dimInactive)
        }
    }

    private var general: some View {
        Section {
            Toggle("Launch at login", isOn: Binding(get: { model.launchesAtLogin }, set: { model.setLaunchesAtLogin($0) }))
            LabeledContent("Version \(version)") {
                Link("View on GitHub", destination: URL(string: "https://github.com/josh-padnick/brightside")!)
            }
        }
    }

    private var stepDescription: String {
        let size = model.settings.stepSize
        let note =
            switch size {
            case .standard: " (default)"
            case .system: " (same as macOS)"
            case .small, .large: ""
            }
        return "\(size.steps) presses from dark to full\(note). Hold Option-Shift for quarter steps. Doesn't affect the laptop display."
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }
}

/// The on-screen indicator's bar at the chosen step size.
private struct StepPreview: View {
    let count: Int

    var body: some View {
        HStack(spacing: count > 25 ? 1 : 1.5) {
            ForEach(0..<count, id: \.self) { index in
                Rectangle().fill(.primary.opacity(index < count * 3 / 5 ? 0.85 : 0.2))
            }
        }
        .frame(height: 5)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

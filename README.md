# Brightside

**Your brightness keys follow your cursor.** Point at your external monitor and the keyboard's brightness keys change the monitor. Point at your laptop and they change the laptop, exactly as macOS always has. Optionally, every display except the one you're using dims down.

## Install

Requires macOS 14 or later and the Xcode Command Line Tools.

```sh
make install     # tests, builds, copies to /Applications and launches
```

The first launch asks for **Accessibility** access, which macOS requires before an app can take over the brightness keys. Turn on Brightside in System Settings > Privacy & Security > Accessibility. Brightside notices within a couple of seconds; no restart needed.

Without that permission, **fn + the brightness keys** still control the display under the cursor. They're ordinary keyboard shortcuts (F1 and F2), which need no permission. Brightside only claims F1 and F2 while the cursor is on a display it handles, so they keep working as F1 and F2 on the laptop.

Builds are ad-hoc signed, so macOS ties Accessibility access to that exact binary. After rebuilding, grant access again: reset the old entry with `tccutil reset Accessibility app.brightside.Brightside`, then turn Brightside back on. To keep the grant across rebuilds, build with `SIGNING_IDENTITY="Apple Development: …" make install` using a code-signing identity you control.

| Command | What it does |
|---|---|
| `make test` | Runs the unit tests (Swift Testing) |
| `make lint` / `make format` | Checks or applies `swift format` with the project's `.swift-format` |
| `make app` | Builds and signs `build/Brightside.app` |
| `make run` | Builds and launches from `build/` |
| `make uninstall` | Quits Brightside and removes it from `/Applications` |
| `make icon` | Regenerates `Resources/AppIcon.icns` from `scripts/make-icon.swift` |

## Using it

Press the brightness keys with the cursor on whichever display you want to change.

- **Laptop display:** Brightside steps aside and macOS handles the key natively, with its own indicator and auto-brightness behavior.
- **External monitor:** Brightside changes the monitor's real backlight over DDC/CI, in the same 16 steps as macOS (64 with Option-Shift held), and shows a brightness indicator on that monitor. The sun in the indicator lights up ray by ray as brightness goes up.
- **Darker than the monitor allows:** many monitors are still bright at 0% backlight, so the bottom 4 of the 16 steps keep the backlight at 0 and darken further in software, down to 15% of the monitor's minimum. Brightside's percentages therefore cover the whole range: its 25% is the monitor's own 0%.
- **A monitor without DDC support** (some HDMI connections, DisplayLink, AirPlay): Brightside darkens the picture in software instead.

The menu bar sun opens a menu with:

- **Brightness**: a slider for every connected display.
- **Brightness Keys Follow Cursor**: turn the key routing on or off.
- **Dim Inactive Displays** and **Dim Level**: darken every display except the one under the cursor, and by how much. Displays fade smoothly, and a display only counts as active once the cursor has stayed on it briefly, so sweeping across one doesn't flash it.
- **Launch at Login**.

## How it works

**Key routing.** An event tap sees the brightness keys before the system does. If the cursor is on the laptop's display, the key passes through untouched. Otherwise Brightside swallows the key, both press and release, and adjusts the display under the cursor.

**Brightness control**, per display, in order of preference:

1. **System** (DisplayServices): Apple displays, including Studio Display and Pro Display XDR.
2. **DDC/CI** over the Apple Silicon I2C bus (`IOAVService`): most external monitors. Brightside matches each monitor to its bus by EDID vendor, model and serial, and only uses DDC after the monitor answers a read, so it never silently writes to the wrong screen or a monitor that ignores DDC. Writes are queued so a held key sends only the latest value.
3. **Software**: a click-through black overlay, faded with Core Animation.

**Inactive dimming** uses the same overlays, stacked with any software brightness. Overlays vanish the moment Brightside quits or crashes, so nothing is ever left stuck dark.

These are private macOS interfaces (DisplayServices, IOAVService), the same ones MonitorControl and Lunar use. Brightside looks them up at runtime and falls back gracefully if a future macOS removes them.

## Project layout

```
Sources/BrightsideCore/   Pure logic, unit tested: focus, key decoding, brightness steps,
                          extended range, DDC packets, monitor matching, dim levels and settings
Sources/Brightside/       The app: key tap, brightness backends, overlays, indicator and menu
Tests/                    Swift Testing suites for BrightsideCore
Resources/                Info.plist and the app icon
scripts/                  App bundling and icon generation
```

## Troubleshooting

Logs show which control each display uses, DDC traffic, key routing and every fade:

```sh
log stream --level debug --predicate 'subsystem == "app.brightside.Brightside"'
```

- **Keys still change the laptop while pointing at the monitor:** Brightside doesn't have Accessibility access yet. The menu shows **Allow Accessibility Access…** until it does.
- **A monitor uses software dimming instead of its backlight:** it didn't answer DDC. Check that DDC/CI is enabled in the monitor's own menu, and prefer USB-C or DisplayPort over HDMI.
- **The menu bar icon is missing** on a MacBook with a notch: the menu bar may be too full. Quit a few other menu bar apps or hold ⌘ and drag icons to reorder them.

## License

[MIT](LICENSE)

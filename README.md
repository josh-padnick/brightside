# Brightside

**Your brightness keys follow your cursor.** Point at your external monitor and the keyboard's brightness keys change the monitor. Point at your laptop and they change the laptop, exactly as macOS always has. Optionally, every display except the one you're using dims down.

## Install

Requires macOS 14 or later and the Xcode Command Line Tools.

```sh
make install     # tests, builds, copies to /Applications and launches
```

The first launch asks for **Accessibility** access, which macOS requires before an app can take over the brightness keys. Turn on Brightside in System Settings > Privacy & Security > Accessibility. Brightside notices within a couple of seconds; no restart needed.

Without that permission, **fn + the brightness keys** still control the display under the cursor. They're ordinary keyboard shortcuts (F1 and F2), which need no permission. Brightside only claims F1 and F2 while the cursor is on a display it handles, so they keep working as F1 and F2 on the laptop.

Builds are ad-hoc signed, so macOS ties Accessibility access to that exact binary. After rebuilding, grant access again: reset the old entry with `tccutil reset Accessibility app.brightside.Brightside`, then turn Brightside back on. To keep the grant across rebuilds, build with `SIGNING_IDENTITY="Apple Development: …" make install` using a code-signing identity you control (see [Security](#security)).

| Command | What it does |
|---|---|
| `make test` | Runs the unit tests (Swift Testing) |
| `make lint` / `make format` | Checks or applies `swift format` with the project's `.swift-format` |
| `make app` | Builds and signs `build/Brightside.app` (ad-hoc, or with `SIGNING_IDENTITY`) |
| `make run` | Builds and launches from `build/` |
| `make uninstall` | Quits Brightside and removes it from `/Applications` |
| `make icon` | Regenerates `Resources/AppIcon.icns` from `scripts/make-icon.swift` |

## Using it

Press the brightness keys with the cursor on whichever display you want to change.

- **Laptop display:** Brightside steps aside and macOS handles the key natively, with its own indicator and auto-brightness behavior.
- **External monitor:** Brightside changes the monitor's real backlight over DDC/CI, in steps of 4% (1% with Option-Shift held), finer than macOS's 6.25%, and shows a brightness indicator styled after the native one, on that monitor.
- **Darker than the monitor allows:** many monitors are still bright at 0% backlight, so the bottom 6 steps keep the backlight at 0 and darken further in software, down to 15% of the monitor's minimum. Brightside's percentages therefore cover the whole range: its 24% is the monitor's own 0%.
- **A monitor without DDC support** (some HDMI connections, DisplayLink, AirPlay): Brightside darkens the picture in software instead.

The menu bar sun opens a menu with:

- **Brightness**: a slider for every connected display.
- **Brightness Keys Follow Cursor**: turn the key routing on or off.
- **Dim Inactive Displays** and **Dim Level**: darken every display except the one under the cursor, and by how much. Displays fade smoothly, and a display only counts as active once the cursor has stayed on it briefly, so sweeping across one doesn't flash it.
- **Launch at Login**.

## How it works

**Key routing.** An event tap sees the brightness keys before the system does. If the cursor is on the laptop's display, the key passes through untouched. Otherwise Brightside swallows the key and adjusts the display under the cursor. Which display owns a key press is decided at key-down, so its repeats and release always go to the same place. The tap runs on its own thread and never waits on the rest of the app, so it can't delay anyone's typing.

**Brightness control**, per display, in order of preference:

1. **System** (DisplayServices): Apple displays, including Studio Display and Pro Display XDR.
2. **DDC/CI** over the Apple Silicon I2C bus (`IOAVService`): most external monitors. Brightside matches monitors to DDC channels one to one by EDID vendor, model and serial, refuses matches whose serial numbers conflict, and leaves identical monitors without serials on software dimming rather than guess. It only uses DDC after the monitor answers a read. Writes are queued so a held key sends only the latest value, and channels are re-matched after waking or reconnecting.
3. **Software**: Brightside darkens the picture itself.

**Software dimming**, used below a monitor's backlight minimum, for monitors without DDC, and for inactive-display dimming, scales the display's gamma table. That happens in the display pipeline after everything is composited, so full screen transitions, Spaces and Mission Control can't interrupt it, and screenshots and screen sharing aren't dimmed. macOS restores the original gamma as soon as Brightside exits, even if it crashes, so a display can't be left stuck dark. Displays without a gamma table (AirPlay, Sidecar, DisplayLink) fall back to a click-through overlay window.

These are private macOS interfaces (DisplayServices, IOAVService), the same ones MonitorControl and Lunar use. Brightside looks them up at runtime and falls back gracefully if a future macOS removes them.

## Project layout

```
Sources/BrightsideCore/   Pure logic, unit tested: focus, key decoding, brightness steps,
                          extended range, DDC packets, monitor matching, dim levels and settings
Sources/Brightside/       The app: key tap, brightness backends, gamma dimming, indicator and menu
Tests/                    Swift Testing suites for BrightsideCore
Resources/                Info.plist and the app icon
scripts/                  App bundling and icon generation
```

## Troubleshooting

Logs show which control each display uses, DDC traffic, key routing and every fade:

```sh
log stream --level debug --predicate 'subsystem == "app.brightside.Brightside"'
```

- **Keys still change the laptop while pointing at the monitor:** Brightside doesn't have Accessibility access, often because it was rebuilt since access was granted. The menu shows **Allow Accessibility Access…** until it does. Run `tccutil reset Accessibility app.brightside.Brightside` and grant it again.
- **A monitor uses software dimming instead of its backlight:** it didn't answer DDC. Check that DDC/CI is enabled in the monitor's own menu, and prefer USB-C or DisplayPort over HDMI.
- **The menu bar icon is missing** on a MacBook with a notch: the menu bar may be too full. Quit a few other menu bar apps or hold ⌘ and drag icons to reorder them.

## Security

Accessibility access lets an app watch and alter all keyboard and mouse input, so treat Brightside like any app you grant it to:

- **What it does with that access:** its event tap only acts on the two brightness keys. Every other event passes through untouched, unread and unlogged. It makes no network connections and has no IPC or URL interfaces.
- **Build only code you trust.** Review changes before building a new revision or a fork, since granting it Accessibility trusts whatever you built.
- **Signing.** Ad-hoc builds bind the grant to the exact binary. If you set `SIGNING_IDENTITY`, use an identity whose private key is protected, such as an Apple Development certificate in your login keychain. Any program that can sign with that key can produce code macOS will treat as Brightside, including its Accessibility access.
- **Removing it:** `make uninstall`, then `tccutil reset Accessibility app.brightside.Brightside` and `defaults delete app.brightside.Brightside`.
- **Logs** identify displays only by a session-local number; monitor names and serial numbers are marked private.

## License

[MIT](LICENSE)

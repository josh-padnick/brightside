# Brightside

**Your brightness keys follow your cursor.** Point at your external monitor and the keyboard's brightness keys change the monitor. Point at your laptop and macOS handles them as it always has (unless a second Apple display is connected; see below). Optionally, every display except the one you're using dims down.

## Install

Requires macOS 14 or later and the Xcode Command Line Tools.

```sh
make install     # tests, builds, copies to /Applications and launches
```

The first launch asks for **Accessibility** access, which macOS requires before an app can take over the brightness keys. Turn on Brightside in System Settings > Privacy & Security > Accessibility. Brightside notices within a couple of seconds; no restart needed.

Without that permission, **fn + the brightness keys** still control the display under the cursor, provided macOS lets Brightside register them (another app may already have claimed F1 or F2). They're ordinary keyboard shortcuts, which need no permission. Brightside only claims F1 and F2 while the cursor is on a display it handles, so they keep working as F1 and F2 elsewhere. If access is granted but macOS still refuses to let Brightside intercept the keys, the menu says so, and fn + brightness keys remain available.

Builds are ad-hoc signed, so macOS ties Accessibility access to that exact binary. After rebuilding, grant access again with **Allow Accessibility Access…** in the Brightside menu, which clears the outdated entry first. To keep the grant across rebuilds, build with `SIGNING_IDENTITY="Apple Development: …" make install` using a code-signing identity you control (see [Security](#security)).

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

- **Laptop display:** Brightside steps aside and macOS handles the key natively, with its own indicator and auto-brightness behavior. (If another Apple display, such as a Studio Display, is also connected, Brightside routes the laptop's keys too, since macOS might otherwise adjust the other Apple display.)
- **External monitor:** Brightside changes the monitor's real backlight over DDC/CI, in steps of 4% by default (Settings offers 2%, 4%, 6.25% and 10%; hold Option-Shift for quarter steps), and shows a brightness indicator styled after the native one, on that monitor.
- **Darker than the monitor allows:** many monitors are still bright at 0% backlight, so the bottom quarter or so of the range keeps the backlight at 0 and darkens further in software, down to 15% of the monitor's minimum. Brightside's percentages therefore cover the whole range: its 24% is the monitor's own 0%.
- **A monitor without DDC support** (some HDMI connections, DisplayLink, AirPlay): Brightside darkens the picture in software instead.

The menu bar sun opens a menu with:

- **A brightness slider** for every connected display.
- **Dim Inactive Displays**: darken every display except the one under the cursor. Displays fade smoothly, and a display only counts as active once the cursor has stayed on it briefly, so sweeping across one doesn't flash it.
- **Settings…**: whether the brightness keys follow the cursor, how much each key press changes a monitor, how far inactive displays dim, and launching at login.

## How it works

**Key routing.** An event tap sees keyboard events before the system does and classifies each one by its key code alone. Anything other than the two brightness keys passes through unchanged. A brightness key over the laptop's display passes through too, apart from the multiple-Apple-display case above. Otherwise Brightside swallows the key and adjusts the display under the cursor. Which display owns a key press is decided at key-down, so its repeats and release always go to the same place. The tap runs on its own thread and never waits on the rest of the app.

**Brightness control**, per display, in order of preference:

1. **System** (DisplayServices): Apple displays, including Studio Display and Pro Display XDR.
2. **DDC/CI** over the Apple Silicon I2C bus (`IOAVService`): most external monitors. Each DDC channel is paired with its monitor through the IORegistry (display coprocessor `dcpextN` drives framebuffer `dispextN`), then matched to connected displays one to one by EDID vendor, model and serial. Conflicting serials never match, and identical monitors without serials stay on software dimming rather than guess. DDC is only used after the monitor answers a read. All DDC traffic is serialized, a held key sends only the latest value, and channels are re-matched after waking or reconnecting.
3. **Software**: Brightside darkens the picture itself.

**Software dimming**, used below a monitor's backlight minimum, for monitors without DDC, and for inactive-display dimming, scales the display's gamma table. That happens in the display pipeline after everything is composited, so full screen transitions, Spaces and Mission Control can't interrupt it, and screenshots and screen sharing aren't dimmed. Brightside only takes a display's gamma table while dimming it. Before every change it checks the table still matches the one it wrote (within a small tolerance, since displays may round stored values); if another app changed it, Brightside dims on top of that app's table instead of overwriting it, and on release restores only a table it still owns. A change made in the instant between Brightside's check and its write can't be detected; it's caught at the next check. A release that fails is retried, and after a reconfiguration the display's next owner continues from the original table rather than the dimmed one. If another app keeps changing it, or a gamma write fails, Brightside yields and uses an overlay window instead, as it does for displays without a gamma table (AirPlay, Sidecar, DisplayLink). On quit, Brightside restores the tables it owns, on a best-effort basis: a restore that fails at that moment isn't retried. As a backstop, macOS resets gamma to the display's calibrated profile whenever a process that changed it exits, which also undoes the dimming after a crash. That's macOS's behavior, observed on current versions rather than guaranteed by Brightside, and it also clears other apps' gamma adjustments, which those apps typically re-apply.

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

- **Keys still change the laptop while pointing at the monitor:** check the Brightside menu. **Allow Accessibility Access…** means access is missing, often because Brightside was rebuilt since it was granted, even if System Settings still shows it switched on. Choose that item: it clears the outdated entry, so macOS asks again and you can switch Brightside back on. **Brightness keys unavailable** means access is granted but macOS refused the key interception; fn + brightness keys may still work, and quitting and reopening Brightside usually helps.
- **A monitor uses software dimming instead of its backlight:** it didn't answer DDC. Check that DDC/CI is enabled in the monitor's own menu, and prefer USB-C or DisplayPort over HDMI.
- **The menu bar icon is missing** on a MacBook with a notch: the menu bar may be too full. Quit a few other menu bar apps or hold ⌘ and drag icons to reorder them.

## Security

Accessibility access lets an app watch and alter all keyboard and mouse input, so treat Brightside like any app you grant it to:

- **What it does with that access:** the event tap classifies each keyboard event by key code and passes everything except the two brightness keys through unchanged. No keystrokes are recorded or logged, brightness keys included. It makes no network connections and has no IPC or URL interfaces.
- **Build only code you trust.** Review changes before building a new revision or a fork, since granting it Accessibility trusts whatever you built.
- **Signing.** Ad-hoc builds bind the grant to the exact binary. If you set `SIGNING_IDENTITY`, use an identity whose private key is protected, such as an Apple Development certificate in your login keychain. Any program that can sign with that key can produce code macOS will treat as Brightside, including its Accessibility access.
- **Removing it:** `make uninstall`, then `tccutil reset Accessibility app.brightside.Brightside` and `defaults delete app.brightside.Brightside`.
- **Logs** identify displays only by a session-local number; monitor names and serial numbers are marked private.

## License

[MIT](LICENSE)

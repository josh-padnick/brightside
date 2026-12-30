<p align="center">
  <img src="Resources/AppIcon.png" width="160" alt="Brightside app icon: a golden sun at dusk, its rays fading clockwise">
</p>

<h1 align="center">Brightside</h1>

Brightside is a menu bar app that makes your keyboard's brightness keys follow your cursor. Point at your external monitor to change the monitor, or at your laptop to change the laptop.

Click the sun in the menu bar for:

- **Brightness:** a slider for every connected display.
- **Dim Inactive Displays:** darkens every display except the one you're pointing at.
- **Settings:** whether the keys follow the cursor, how much each press changes a monitor, how far inactive displays dim, and launching at login.

## Install

Requires macOS 14 or later and the Xcode Command Line Tools.

```sh
make install     # tests, builds, copies to /Applications and launches
```

The first launch asks for **Accessibility** access, which macOS requires before an app can take over the brightness keys. Turn on Brightside in System Settings > Privacy & Security > Accessibility. Brightside notices within a couple of seconds, with no restart needed.

You'll need to grant access again after each rebuild, because macOS ties it to the exact build. Choose **Allow Accessibility Access…** in the Brightside menu, which clears the outdated entry first. To keep access across rebuilds, build with `SIGNING_IDENTITY="Apple Development: …" make install`, using a code-signing identity you control (see [Security](#security)).

| Command | What it does |
|---|---|
| `make test` | Runs the unit tests (Swift Testing) |
| `make lint` / `make format` | Checks or applies `swift format` with the project's `.swift-format` |
| `make app` | Builds and signs `build/Brightside.app` (ad-hoc, or with `SIGNING_IDENTITY`) |
| `make run` | Builds and launches from `build/` |
| `make uninstall` | Quits Brightside and removes it from `/Applications` |
| `make icon` | Regenerates the app icon in `Resources/` from `scripts/make-icon.swift` |

## Good to know

- **Step size.** Each key press changes a monitor by 4%. Settings offers 2%, 6.25% or 10% instead. Hold Option-Shift for quarter steps.
- **Laptop display.** macOS handles the keys itself, with its own indicator and auto-brightness. The exception is when another Apple display, such as a Studio Display, is connected: Brightside then handles the laptop's keys too, since macOS might otherwise adjust the other display.
- **Darker than the monitor allows.** Many monitors are still bright at their lowest backlight, so roughly the bottom quarter of the range darkens the picture in software instead, down to 15% of the monitor's minimum. Brightside's 24% is the monitor's own 0%.
- **Monitors without DDC support.** Over some HDMI connections, DisplayLink and AirPlay, Brightside can't reach the backlight, so it darkens the picture in software.
- **Without Accessibility access,** fn + the brightness keys still control the display under the cursor, unless another app already uses F1 or F2. Brightside only claims those keys while the cursor is on a display it handles.
- **Dimming inactive displays** waits until the cursor has stayed on a display briefly, so sweeping across one doesn't flash it.

## How it works

**The keys.** An event tap sees keyboard events before the system does and looks only at each one's key code. Everything except the two brightness keys passes through unchanged, and so do brightness keys that macOS should handle. Otherwise Brightside swallows the key and adjusts the display under the cursor. That's decided when the key goes down, so its repeats and release always go to the same display. The tap runs on its own thread and never waits on the rest of the app.

**Brightness** is controlled in one of three ways for each display, in order of preference:

1. **System** (DisplayServices), for Apple displays, including Studio Display and Pro Display XDR.
2. **DDC/CI** over the Apple Silicon I2C bus (`IOAVService`), for most external monitors. It changes the monitor's real backlight, and is only used after the monitor answers a read.
3. **Software**, which darkens the picture itself.

**Matching monitors.** Each DDC channel is paired with its monitor through the IORegistry (display coprocessor `dcpextN` drives framebuffer `dispextN`), then matched to connected displays one to one by EDID vendor, model and serial. Conflicting serials never match, and identical monitors without serials stay on software dimming rather than guess. All DDC traffic is serialized, a held key sends only the latest value, and channels are matched again after waking or reconnecting.

**Software dimming** scales the display's gamma table. That happens after everything is drawn, so full screen transitions, Spaces and Mission Control can't interrupt it, and screenshots and screen sharing aren't dimmed.

- **Sharing with other apps.** Brightside only takes a display's gamma table while dimming it. Before every change it checks that the table still matches the one it wrote, within a small tolerance. If another app changed it, Brightside dims on top of that app's table, and on release restores only a table it still owns. A change made in the instant between the check and the write is caught at the next check.
- **When gamma doesn't work.** If another app keeps changing the table, or a write fails, Brightside uses an overlay window instead, as it does for displays without a gamma table (AirPlay, Sidecar, DisplayLink).
- **Putting it back.** A release that fails is retried, and after displays are reconfigured, the next owner continues from the original table rather than the dimmed one. On quit, Brightside restores the tables it owns, but doesn't retry one that fails at that moment. As a backstop, macOS resets gamma to the display's calibrated profile when a process that changed it exits, which also undoes the dimming after a crash. That's how current versions of macOS behave rather than something Brightside guarantees, and it also clears other apps' gamma adjustments, which those apps typically apply again.

DisplayServices and IOAVService are private macOS interfaces, the same ones MonitorControl and Lunar use. Brightside looks them up at runtime and falls back gracefully if a future macOS removes them.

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

Logs show which control each display uses, DDC traffic, key routing, brightness key presses and every fade:

```sh
log stream --level debug --predicate 'subsystem == "app.brightside.Brightside"'
```

- **Keys still change the laptop while pointing at the monitor:** check the Brightside menu. **Allow Accessibility Access…** means access is missing, often because Brightside was rebuilt since it was granted, even if System Settings still shows it switched on. Choose that item: it clears the outdated entry, so macOS asks again and you can switch Brightside back on. **Brightness keys unavailable** means access is granted but macOS refused the key interception; fn + brightness keys may still work, and quitting and reopening Brightside usually helps.
- **A monitor uses software dimming instead of its backlight:** it didn't answer DDC. Check that DDC/CI is enabled in the monitor's own menu, and prefer USB-C or DisplayPort over HDMI.
- **The menu bar icon is missing** on a MacBook with a notch: the menu bar may be too full. Quit a few other menu bar apps or hold ⌘ and drag icons to reorder them.

## Security

Accessibility access lets an app watch and alter all keyboard and mouse input, so treat Brightside like any app you grant it to:

- **What it does with that access:** the event tap classifies each keyboard event by key code and passes everything except the two brightness keys through unchanged. The only key presses it logs are the brightness keys it handles, with the brightness change each one makes. Nothing else you type is recorded or logged. It makes no network connections and has no IPC or URL interfaces.
- **Build only code you trust.** Review changes before building a new revision or a fork, since granting it Accessibility trusts whatever you built.
- **Signing.** Ad-hoc builds bind the grant to the exact binary. If you set `SIGNING_IDENTITY`, use an identity whose private key is protected, such as an Apple Development certificate in your login keychain. Any program that can sign with that key can produce code macOS will treat as Brightside, including its Accessibility access.
- **Removing it:** `make uninstall`, then `tccutil reset Accessibility app.brightside.Brightside` and `defaults delete app.brightside.Brightside`.
- **Logs** identify displays only by a session-local number; monitor names and serial numbers are marked private.

## License

[MIT](LICENSE)

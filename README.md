# Flick

Flick is a window switcher for macOS 26 and later. Hold ⌘ and press Tab to see every open window with a preview, then release to switch. Unlike the built-in ⌘Tab, it switches windows, not apps.

- One tile per window, most recent first, including minimized windows and windows on other desktops.
- Tab and Shift-Tab or the arrow keys move the selection. Release, Return or a click switches. Esc cancels.
- ⌘` (the key above Tab) shows only the current app's windows.
- W closes the selected window, Q quits its app, and S searches by title.
- Release within 50 ms and Flick switches to your previous window without showing the switcher.

Written in Swift with AppKit. No dependencies.

## Permissions

- **Accessibility** (called Device Control and Data Access on macOS 27) lets Flick see the shortcut and bring windows forward.
- **Screen Recording** lets Flick show previews. Previews stay in memory and are never saved or sent anywhere.

Flick shows a setup window on first launch that walks through both.

## Build

```bash
./build.sh          # Build, sign, install to ~/Applications and relaunch
./build.sh --test   # The same, running the unit tests first
swift test          # Unit tests only
```

The first build creates a self-signed certificate ("Flick Local Signing") in its own keychain,
`~/Library/Keychains/flick-signing.keychain-db`. Signing every build with it keeps the permissions
granted across rebuilds. If you delete that keychain, you'll need to grant both permissions again.

While Flick runs with ⌘ as its shortcut, it turns off the system's own ⌘Tab and ⌘` and turns them back on when it quits.
If Flick crashes, they stay off until Flick opens again or you log out.

## Layout

| Path | What |
| --- | --- |
| `Sources/SwitcherCore` | Pure logic, unit tested: MRU ordering, start tile, selection after close, layout, navigation, key state machine, search |
| `Sources/Flick/EventTaps.swift` | Keyboard tap (always on, re-enabled if macOS disables it) and mouse tap (only while the switcher is open) |
| `Sources/Flick/WindowTracker.swift` | Accessibility observers on a background run loop, one queue per app, including windows on other desktops |
| `Sources/Flick/Switcher.swift` | Session controller: open, move, switch, mouse handling |
| `Sources/Flick/Panel.swift` | The Liquid Glass switcher window and the full-size picture shown while switching |
| `Sources/Flick/Tiles.swift` | CALayer tiles; titles and badges drawn as bitmaps |
| `Sources/Flick/Capture.swift`, `Previews.swift` | ScreenCaptureKit captures (2 at a time, 5 s cap), live refresh |
| `Sources/Flick/Setup.swift`, `SettingsWindow.swift` | First-run setup, Settings |

## Latency log

Every key or click logs the time from the event's timestamp to the commit of the frame that shows its
result to `~/Library/Logs/Flick/latency.log`. To open it, hold Option in the Flick menu and choose Show Latency Log.

| Entry | Measures |
| --- | --- |
| `first-tab-panel` | First Tab → switcher visible (includes the delay, shown separately) |
| `tab-highlight` | Next Tab/arrow → highlight moved |
| `release-switch` | Release → full-size picture shown, switcher gone |
| `release-switch-nopic` | Release → switcher gone after the window arrived (≤ 60 ms) |
| `release-switch-nopanel` | Release before the switcher appeared, no picture ready |
| `click-switch` | Click on a tile → picture shown |
| `esc-hide` | Esc → switcher gone |

The log ends when the frame is committed; the display adds up to one refresh (≈ 8 ms at 120 Hz) after that.

## Try by hand

**Rapid taps**
- [ ] Tap ⌘Tab quickly ten times in a row: each tap swaps the two most recent windows, and the switcher never flashes.
- [ ] Tap at roughly one per 90 ms: every tap still switches.
- [ ] With two windows of one app, ⌘` switches between them and never shows another app's windows.
- [ ] Hold ⌘, hold Tab: the selection keeps wrapping. Release: that window comes forward.
- [ ] Release and type at once: the text lands in the new window.

**Two windows of one app**
- [ ] With two Safari windows and another app between them, switch to the older Safari window: it comes forward (the switcher stays up briefly, no picture) and typing goes into it, not the other Safari window.
- [ ] Switch back to the newer one: it appears at once.

**Minimized and hidden**
- [ ] Minimize a window, then press ⌘Tab: the first tile is selected and releasing restores it.
- [ ] Minimize one of two windows of an app: the next ⌘Tab restores it.
- [ ] Hide an app (⌘H): its tiles show a "Hidden" badge and switching unhides it.

**Full screen and other desktops**
- [ ] Put an app in full screen: its tile appears with "Full Screen" and switching goes to it.
- [ ] Windows on another desktop show "Other Desktop"; switching goes there.
- [ ] The switcher opens over a full-screen app.

**Many windows**
- [ ] Open 10+ windows: rows are even (5+5 rather than 6+4), centered.
- [ ] Open enough to overflow: tiles shrink to five rows, then the wheel scrolls; the wheel never moves the selection.
- [ ] Arrow Up/Down jumps to the horizontally nearest tile; all arrows wrap.
- [ ] Hover highlights faintly; Return switches to the keyboard selection, not the hovered tile.
- [ ] W, Delete, the hover X and a middle click close a window and leave the switcher open; a double middle click closes only one.
- [ ] Q quits the selected app. S starts a search, and the switcher stays open after release. Delete edits the search; ⌘Delete closes the window.
- [ ] Control-⌘Tab keeps the switcher open after release; ⌘Space closes it and opens Spotlight.
- [ ] Shift-⌘4 with the switcher open: the screenshot crosshair works.
- [ ] Esc or a click outside cancels; the click doesn't reach the window under it.

**First-run setup**
- [ ] Remove Flick from both privacy lists (or `tccutil reset All io.github.akash329d.Flick`), relaunch: setup appears.
- [ ] Open System Settings: a bar with the app icon sits under System Settings; dragging the icon into the list adds it. The card ticks without a relaunch.
- [ ] Allow Screen Recording: the system prompt appears (no Accessibility prompt blocks it). If macOS offers Quit & Reopen, setup comes back where it was.
- [ ] "Open Flick at login" applies whether you click Done or close the window.

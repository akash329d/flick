# Flick

A window switcher for macOS 26 and later. Hold ⌘ and press Tab to see every open window with a preview, then release to switch. Unlike the built-in ⌘Tab, it switches windows, not apps.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img src="docs/screenshot.png" alt="The Flick switcher showing six windows, the second one selected">
</picture>

- ⌘` shows only the current app's windows.
- Tab, Shift-Tab and the arrow keys move. Return or a click switches. Esc cancels.
- W closes a window, Q quits its app, and S searches.
- A quick tap switches to your previous window without showing the switcher.

## Privacy

- **No network access.** Flick has no networking code, so nothing leaves your Mac: no analytics, no update checks, no accounts.
- **Screen Recording is only for window previews.** Pictures of your windows are kept in memory while Flick runs and
  are never saved to disk. Without the permission Flick still works, showing app icons instead of previews.
- **Accessibility** lets Flick see the shortcut and bring windows forward.
- The only file Flick writes is a log of how long each switch took (`~/Library/Logs/Flick/latency.log`): timings only,
  no window titles or app names.

## Install

Download `Flick-<version>.dmg` from [Releases](../../releases/latest), open it and drag Flick to Applications.

Flick isn't notarized by Apple, so the first time you open it macOS refuses. Open
System Settings › Privacy & Security, scroll down and click Open Anyway. You only need to do this once.
Or run this in Terminal instead:

```bash
xattr -dr com.apple.quarantine /Applications/Flick.app
```

Updates keep the same signature, so you don't need to grant permissions again.

Flick then asks for the two permissions described under Privacy.

Flick uses private macOS functions to switch windows quickly, so it can't be in the App Store.

## Build

```bash
./build.sh          # Build, sign, install to ~/Applications and open
./build.sh --test   # The same, running the tests first
./build.sh --release  # Build dist/Flick-<version>.dmg instead
scripts/screenshot/run.sh  # Redraw the README screenshots, with made-up windows
```

The first build creates a self-signed certificate in its own keychain (`~/Library/Keychains/flick-signing.keychain-db`),
so the permissions survive rebuilds.

While Flick runs with ⌘ as its shortcut, it turns off the system's ⌘Tab and ⌘` and turns them back on when it quits.
If Flick crashes, they stay off until Flick opens again or you log out.

## Code

`Sources/SwitcherCore` holds the logic that's unit tested: window order, layout, navigation and the keyboard state machine.
`Sources/Flick` is the app: event taps, window tracking, previews, the switcher window and Settings.

To see how fast each key press is handled, hold Option in the Flick menu and choose Show Latency Log.

# Flick

A window switcher for macOS 26 and later. Hold ⌘ and press Tab to see every open window with a preview, then release to switch. Unlike the built-in ⌘Tab, it switches windows, not apps.

- ⌘` shows only the current app's windows.
- Tab, Shift-Tab and the arrow keys move. Return or a click switches. Esc cancels.
- W closes a window, Q quits its app, and S searches.
- A quick tap switches to your previous window without showing the switcher.

## Build

```bash
./build.sh          # Build, sign, install to ~/Applications and open
./build.sh --test   # The same, running the tests first
```

Flick needs Accessibility to see the shortcut and bring windows forward, and Screen Recording for previews.
Previews stay in memory and are never saved or sent anywhere.

The first build creates a self-signed certificate in its own keychain (`~/Library/Keychains/flick-signing.keychain-db`),
so the permissions survive rebuilds.

While Flick runs with ⌘ as its shortcut, it turns off the system's ⌘Tab and ⌘` and turns them back on when it quits.
If Flick crashes, they stay off until Flick opens again or you log out.

## Code

`Sources/SwitcherCore` holds the logic that's unit tested: window order, layout, navigation and the keyboard state machine.
`Sources/Flick` is the app: event taps, window tracking, previews, the switcher window and Settings.

To see how fast each key press is handled, hold Option in the Flick menu and choose Show Latency Log.

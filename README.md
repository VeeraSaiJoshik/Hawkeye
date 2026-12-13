# Hawkeye

Press any button on screen from the keyboard.

1. **Double tap ⌘** (either side). A glass bubble grows out of the notch (or drops from the
   menu bar on displays without one).
2. **Type a word** and press **Return**, e.g. `save`.
3. The bubble flies to the best match. **Tab** / **Shift-Tab** (or the arrow keys) move it
   between matches. Matches in the frontmost window come first, then other windows front to back.
4. **Return** presses the selected control and Hawkeye disappears.
   **Esc**, another double tap of ⌘, a mouse click or any ⌘ shortcut closes it. **Delete** or typing goes back to the query.

## Build and run

```sh
./scripts/build.sh          # builds and signs dist/Hawkeye.app
open dist/Hawkeye.app
```

On first launch, grant **Accessibility** in System Settings → Privacy & Security. Hawkeye
starts watching the keyboard as soon as the grant appears; no relaunch is needed.

The app is ad-hoc signed, like an Xcode "Sign to Run Locally" build, because macOS refuses to
launch apps signed with an Apple Development certificate and no provisioning profile (it
reports them as malware). macOS ties an ad-hoc grant to one exact build, so after each rebuild
grant Accessibility again; `build.sh` clears the old entry so the prompt comes back.

The menu bar scope icon also has **Open Hawkeye**.

Developer tools:

```sh
swift test                                  # double-tap detector and match ranking
.build/debug/Hawkeye --dump save            # print ranked matches, no UI (needs AX access)
.build/debug/Hawkeye --demo save            # open, type and search by itself, for screenshots
.build/debug/Hawkeye --demo save --press    # ...then press the first match
```

## How it works

- **Activation** (`DoubleTap.swift`, `KeyTap.swift`): an event tap watches modifier changes.
  Two bare ⌘ presses, each under 0.35 s and starting within 0.4 s of the last release, open
  Hawkeye. A press used in a shortcut (⌘C), combined with ⇧ ⌃ ⌥, or separated by typing or a
  click doesn't count. ⌘ events always pass through, so apps see nothing unusual.
- **Capture**: while Hawkeye is open, the tap takes every key and builds the query itself.
  The overlay never takes focus, so the app you were using stays frontmost.
- **Search** (`Search.swift`): walks the Accessibility tree of each on-screen window, ordered by
  window z-order with the frontmost app's focused window first, and streams results per window.
  Text inside a button or link counts for that control. Ranking: whole label, then word start,
  then anywhere; then real controls; then reading order.
- **Press** (`Press.swift`): raises the window if it is behind, then uses `AXPress`, focuses text
  fields, or clicks the center of rows and cells.

## Limits

- Password fields and Terminal's Secure Keyboard Entry turn on secure input, which hides typed
  keys from event taps, so the query can't be typed there (and Hawkeye may not open at all).
- Only visible windows on the current Space are searched; background browser tabs, minimized
  windows, closed menus and windows on other Spaces (including behind a full-screen app) aren't.
- The frontmost app's windows always rank first, even if another app's floating panel is on top.
- Chromium and Electron apps build their web accessibility tree on request. Hawkeye asks as soon
  as it opens, but the very first search in such an app can miss web content.
- Labels are read locally to find matches and are never stored or sent anywhere.

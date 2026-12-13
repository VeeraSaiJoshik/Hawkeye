# Hawkeye

Press any button on screen from the keyboard.

1. **Mash the home row.** Press six of `A S D F J K L ;` at once, in any order. A glass
   bubble grows out of the notch (or drops from the menu bar on displays without one).
2. **Type a word** and press **Return**, e.g. `save`.
3. The bubble flies to the best match. **Tab** / **Shift-Tab** (or the arrow keys) move it
   between matches. Matches in the frontmost window come first, then other windows front to back.
4. **Return** presses the selected control and Hawkeye disappears.
   **Esc**, a mouse click or any ⌘ shortcut closes it. **Delete** or typing goes back to the query.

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

The menu bar scope icon has **Open Hawkeye** if you want to open it without the chord.

Developer tools:

```sh
swift test                                  # chord detector and match ranking
.build/debug/Hawkeye --dump save            # print ranked matches, no UI (needs AX access)
.build/debug/Hawkeye --demo save            # open, type and search by itself, for screenshots
.build/debug/Hawkeye --demo save --press    # ...then press the first match
```

## How it works

- **Chord** (`Chord.swift`, `KeyTap.swift`): an active event tap watches physical key codes.
  The first two home-row keys held together pass through straight away, so typing has no lag.
  From the third, keys are held back until the chord completes (dropped) or turns out to be
  typing (replayed in order). If the two keys that got through went into a text field,
  Hawkeye deletes them.
- **Capture**: while Hawkeye is open, the tap takes every key and builds the query itself.
  The overlay never takes focus, so the app you were using stays frontmost.
- **Search** (`Search.swift`): walks the Accessibility tree of each on-screen window, ordered by
  window z-order with the frontmost app's focused window first, and streams results per window.
  Text inside a button or link counts for that control. Ranking: whole label, then word start,
  then anywhere; then real controls; then reading order.
- **Press** (`Press.swift`): raises the window if it is behind, then uses `AXPress`, focuses text
  fields, or clicks the center of rows and cells.

## Limits

- **Two chord keys reach the app before the chord is recognized.** In a text field Hawkeye
  deletes them, but in apps with single-key shortcuts they still act: on YouTube `j k l f`
  seek, pause and go full screen, and Gmail with shortcuts on reacts too. To let only one key
  through, at the cost of a short delay when two home-row keys overlap while typing:
  `defaults write local.hawkeye.app passThrough -int 1`, then relaunch.
- Some keyboards can't report six keys held at once (limited rollover), so the chord can't fire.
- Password fields and Terminal's Secure Keyboard Entry turn on secure input, which hides keys
  from every event tap, so the chord can't fire there.
- Only visible windows on the current Space are searched; background browser tabs, minimized
  windows, closed menus and windows on other Spaces (including behind a full-screen app) aren't.
- The frontmost app's windows always rank first, even if another app's floating panel is on top.
- Chromium and Electron apps build their web accessibility tree on request. Hawkeye asks as soon
  as it opens, but the very first search in such an app can miss web content.
- Labels are read locally to find matches and are never stored or sent anywhere.

# Hawkeye

Press any button on screen from the keyboard.

1. **Double tap ⌘** (either side). A glass bubble grows out of the notch (or drops from the
   menu bar on displays without one).
2. **Type a word** and press **Return**, e.g. `save`.
3. The bubble flies to the best match. **Tab** / **Shift-Tab** (or the arrow keys) move it
   between matches. Matches come from three places:
   - controls in on-screen windows, matched by their title, their accessibility label (what an
     icon-only button is called for VoiceOver) or their tooltip;
   - the frontmost app's **menu bar commands**, through every submenu (the chip shows the menu
     path and shortcut, e.g. `Menu: File   ⌘T`);
   - **text on screen**, read with macOS's built-in OCR (Vision) on every Return, for things the
     accessibility tree doesn't expose, such as PDFs, canvases and images.

   Order: the frontmost window, then its app's menu commands, then other windows front to back.
4. **Return** presses the selected match, and the bubble flies back to the notch for the next
   command. Hawkeye stays open, chaining commands, until **Esc** (or another double tap of ⌘).
   A mouse click or a ⌘ shortcut also closes it. **Delete** or typing goes back to the query.

## Build and run

```sh
./scripts/build.sh          # builds and signs dist/Hawkeye.app
open dist/Hawkeye.app
```

On first launch, grant two permissions in System Settings → Privacy & Security:
- **Accessibility**, to see the keyboard and press controls. Hawkeye starts as soon as it's on.
- **Screen & System Audio Recording**, for the OCR pass. macOS may ask you to quit and reopen
  Hawkeye after turning it on. Without it, Hawkeye still works, just without OCR matches.

The app is ad-hoc signed, like an Xcode "Sign to Run Locally" build, because macOS refuses to
launch apps signed with an Apple Development certificate and no provisioning profile (it
reports them as malware). macOS ties an ad-hoc grant to one exact build, so after each rebuild
grant both permissions again; `build.sh` clears the old entries so the prompts come back.

On Macs with Apple Intelligence, Siri's keyboard shortcut defaults to **Press Either Command
Key Twice**, which opens Siri together with Hawkeye. In System Settings → Apple Intelligence &
Siri → Keyboard shortcut, pick **Press 🌐 S** or a custom shortcut. macOS 26 offers no "Off",
and the left- and right-⌘ options still overlap with Hawkeye, which accepts either ⌘ key.

The menu bar scope icon also has **Open Hawkeye**.

Developer tools:

```sh
swift test                                  # double-tap detector, matching, OCR words, shortcuts
.build/debug/Hawkeye --dump save            # print matches from windows, menus and OCR, no UI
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
- **Menus**: the frontmost app's `AXMenuBar` is walked through submenus; enabled items whose
  titles match become targets, highlighted on their menu-bar title.
- **OCR** (`ScreenText.swift`): each display is captured with ScreenCaptureKit (without
  Hawkeye's own windows) and read with `VNRecognizeTextRequest`. Each occurrence is boxed at the
  word, assigned to the frontmost window under it, and dropped if it sits on a control already
  found. It runs alongside the accessibility walk (about 0.35 s on a Retina display).
- **Press** (`Press.swift`): menu commands get `AXPress` without opening the menu; controls are
  raised if behind, then pressed (text fields focused, rows clicked); OCR text is clicked after
  bringing its app forward.

## Limits

- Password fields and Terminal's Secure Keyboard Entry turn on secure input, which hides typed
  keys from event taps, so the query can't be typed there (and Hawkeye may not open at all).
- Only visible windows on the current Space are searched; background browser tabs, minimized
  windows, closed menus and windows on other Spaces (including behind a full-screen app) aren't.
- The frontmost app's windows always rank first, even if another app's floating panel is on top.
- Chromium and Electron apps build their web accessibility tree on request. Hawkeye asks as soon
  as it opens, but the very first search in such an app can miss web content.
- Labels are read locally to find matches and are never stored or sent anywhere.

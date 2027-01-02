# Hawkeye

Press any button on screen from the keyboard.

1. **Double tap ⌘** (either side). A glass bubble grows out of the notch (or drops from the
   menu bar on displays without one). It searches only **the window you're working in** (the
   front app's focused window), plus that app's menu bar commands.
   - **Esc twice** in quick succession widens it to **the whole screen**, searching the same
     query again. A single Esc still closes Hawkeye.
   - **Hold ⌘** for a second or more, alone, and let go: Hawkeye opens on the whole screen
     straight away (or widens, if it's already open).
   - With no focused window (the desktop, say), the double tap searches the whole screen.
2. **Type a word** and press **Return**, e.g. `save`.
3. A glass highlight surrounds the match **Return** will press. Its name and position in the
   results appear near the top of the display, moving to the bottom if the control is in the way.
   **Left and Right** prefer the next match in the same row. **Up and Down** prefer
   the next match in the same column. Faint blue highlights
   preview the available destinations. A soft blue line leaves each side of the glass
   toward the matching arrow’s destination when there’s space. At an edge the glass
   stretches toward the arrow and springs back, keeping the same selection. Pressing
   the opposite arrow returns to the previous control when it still qualifies in that direction.
   **Tab** and **⇧Tab** cycle through all results, including overlapping controls and
   menu bar commands.
   **⌘⇧ + arrow keys** use the same alignment preference across clickable controls (any
   button, link, field or row in the same window, web page or app). They work from a match, and
   also straight from the query bubble, before searching: then they start from the app's focused
   control, else the mouse pointer, else the window's corner. Use a plain arrow to move to a
   match in that direction, or **Tab** to return to the matches.

   **Scroll with an arrow** while the search bubble is open and nothing is highlighted.
   The first press goes to the app. If Hawkeye sees one area scroll that way, it highlights
   that area automatically. Keep holding the arrow to speed up, just as with **⌃⌘S**.
   If nothing visibly scrolls, the app keeps the arrows. You can still use **⌥← / ⌥→**
   when Hawkeye can't tell which area moved.

   Trackpad and mouse scrolling go to the app as usual while Hawkeye stays open. The highlights
   follow their controls once the scroll settles. OCR text can't be followed and is dropped.

   **⌥← / ⌥→** select the front window's scrollable areas one by one (Dia's sidebar, the
   chat, an artifact panel; Finder's sidebar and file list). The first press picks the area
   under the pointer, then they cycle left to right. While an area is selected, the **arrow keys** scroll
   it. Tap for a small step or hold an arrow to scroll faster. The pointer moves into the area
   so the trackpad scrolls it too. ⌘⇧ arrows move from it
   to the controls inside; Return does nothing on an area.

   Only what is actually visible counts: a window fully covered by others is skipped, and so is
   a control whose center is under another window. Matches are ordered:
   1. **visible text**: words drawn on screen, from a control's title or caption, or read by
      macOS's built-in OCR (Vision) while you type, which also catches PDFs, canvases, images
      and unlabelled web pages. OCR text on a button or link becomes that control.
   2. **icons**, known only by their accessibility label (what VoiceOver calls an icon-only
      button) or their tooltip. An icon whose label OCR also reads on screen counts as text.
   3. the frontmost app's **menu bar commands**, through every submenu (the chip shows the menu
      path and shortcut, e.g. `Menu: File   ⌘T`).

   Within each group: front window first, then better matches (whole word, word start, inside).
   In window scope OCR reads only that window, which also makes it sharper.
4. **Return** presses the selected match, and the bubble flies back to the notch for the next
   command. Hawkeye stays open, chaining commands, until **Esc** (or another double tap of ⌘).
   A mouse click or a ⌘ shortcut also closes it. **Delete** or typing goes back to the query.
5. To repeat a button click, turn on **Continuous Clicking** in **Settings** (off by default).
   After clicking a button, press **Return** again with the search empty. Each tap clicks once
   while the same button is visible in the focused window. Typing, navigating, scrolling or
   leaving Hawkeye clears the shortcut.

## Arrow keys: click anything, scroll anything

Two modes need no search. Both cover the window you're working in, and in both, typing a letter
starts a normal search, and a mouse click or a ⌘ shortcut closes Hawkeye.

- **Triple tap ⌘** shows clickable controls with dotted outlines. **Arrow keys** move the glass highlight,
  **Return** clicks, **Esc** closes. It stays open after a click and looks again at what changed,
  except after a text field or a pop-up menu, where the keys go to the app.
  - Arrows only navigate visible controls. At an edge, the glass springs back and the
    page stays put. To scroll, use the trackpad, mouse wheel or **⌃⌘S**.
  - The highlight starts on the focused control, else nearest the mouse pointer.
    Its white outline surrounds a glass rim tinted by the selected item. Tiny bubbles
    drift outward as the highlight lands.
  - Shared edges are trimmed to keep nearby controls distinct. This only changes the drawing.
    Turn on **Reduce Motion** in macOS Accessibility settings to move the highlight instantly
    and disable the bubbles.
- **⌃⌘S**: every scrollable area is highlighted. **Arrow keys** choose one, **Return** locks onto
  it, and then the **arrow keys** scroll it (and so does the trackpad: the pointer moves in).
  Hold an arrow for half a second to start speeding up. Scrolling reaches 3× speed after two
  seconds. Releasing the key or changing direction resets the speed.
  **Esc** goes back to choosing, and again closes. If only one area scrolls, it's locked straight
  away. ⌃⌘S again closes too.

## ⌘⇧Tab and ⌘Tab

**Press ⌘⇧Tab** to choose a visible window across apps and displays on the current Space.
Release the keys and use **arrows** to move the ring between windows in their desktop positions.
**Return** brings the selection forward and opens Hawkeye search in that window. **Esc** cancels.
A partially covered window is eligible, even if only a narrow strip is visible. Minimized and
fully covered windows are excluded, and so are windows of background helpers without a Dock icon
(Grammarly's invisible overlay, say).

**Hold ⌃⌘ and press an arrow** to focus the nearest visible window that way, straight away, with
no picker and no Return. Keep holding and press again to go on. It uses the same visible windows
as ⌘⇧Tab, and works whether or not Hawkeye is open (an open Hawkeye closes first).

While ⌃⌘ is held (after a moment, or at once on an arrow), every window you can switch to is
outlined and labelled with its app and title. The active window has the glowing ring and an
"Active" label, and each window one press away shows its arrow (⌃⌘→, say). The ring follows each
switch; letting go of ⌃⌘, or using it for another shortcut, hides it all.

With **Replace ⌘Tab** enabled, Hawkeye also replaces macOS's app switcher.

- **Hold ⌘ and press Tab**: a grid of your apps, most recently used first, with the previous app
  selected. **Tab** / **⇧Tab**, **⌘\`** or the **arrow keys** move; **release ⌘** to switch; **Esc**
  cancels. A quick ⌘Tab switches straight to the previous app without the grid flashing up.
- If the app you land on has **more than one window**, a second grid shows them with live
  thumbnails (minimized ones included). **Arrow keys** pick, **Return** (or Space) opens the
  window, **Esc** keeps the front one. A click, or typing anything else, closes the grid and goes
  to the app as usual. An app whose only window is minimized gets it back.
- Once the app grid is open, **⇧Tab** still steps backward. Turning off **Replace ⌘Tab** in
  Hawkeye’s **Settings** gives both shortcuts back to macOS.

macOS's own ⌘Tab is turned off only while Hawkeye's runs (it needs Accessibility). It comes back
whenever Hawkeye stops, even by Force Quit: a small watcher process (a second `Hawkeye` in
Activity Monitor) turns it back on. While secure input is on (a password field, a password
manager, Terminal's Secure Keyboard Entry), Hawkeye can't see keys, so macOS's ⌘Tab takes over
until it's off. If ⌘Tab ever stays dead, run
`/Applications/Hawkeye.app/Contents/MacOS/Hawkeye --restore-cmd-tab`.

## Hawkeye menu

Use **⌃⌘,** (Control–Command–Comma) to toggle the dark Liquid Glass panel once
Accessibility is enabled. You can also click the scope icon or open Hawkeye again
from Spotlight. Use the sidebar or **⌘1–4** for **App Access**, **Shortcuts**,
**Mouse Time** and **Settings**. **Search Screen** starts a whole-screen search.
Press **⌘F** to find an app, **↑** or **↓** to select it and **Return** to start
its action. **Esc** clears the search first, then closes the panel.

### App Access

In **App Access**, search for **Spotify** and select its row. Save any work and choose
**Relaunch and Check** (or **Open and Check** if the app is closed). Hawkeye asks the
app to quit normally and waits up to 15 seconds. It never forces the app to quit.
Relaunching a player can interrupt playback.

Open **App Access** again to see the result. **CDP unverified** means Hawkeye found a
Chromium framework. **CDP connected** means Hawkeye has mapped controls from a
Chrome DevTools Protocol snapshot to the app’s focused window during this launch.
**No controls verified** means the protocol answered but targeting hasn’t been
verified yet. Bring the app forward and triple-tap **⌘** to navigate with the
arrow keys, or choose **Retry**. A later scan can verify a slow-loading app.
Hawkeye uses macOS Accessibility when a snapshot is empty or incomplete. Text
search can also use OCR. Support varies by app and version.

Hawkeye looks at running apps and the top level of both Applications folders. It
remembers which app versions worked. A connection lasts for that launch. To stop
using it, quit the app and open it normally. If Hawkeye restarts, use App Access
again to reconnect. A small helper keeps the private pipe open until the app quits
so quitting Hawkeye won't close the app. No debugging port is opened.

Chrome opens a separate profile for CDP. For your regular Chrome profile or Dia,
use the Page Reader extension below.

## Web pages: the Page Reader extension

In Dia and Chrome, Hawkeye can read the page itself instead of guessing from the Accessibility
tree. With the **Hawkeye Page Reader** extension loaded, search, the triple tap and ⌃⌘S take
the page's own links, buttons, fields and scrolling boxes: things behind a dialog are left out,
scrolling `<div>`s are found, and elements that only show a pointer cursor count as clickable.
Without it (or on a page it can't read), Hawkeye works as before.

Load it once (`scripts/build.sh` installs it):

1. Open `chrome://extensions` in Dia or Chrome and turn on **Developer mode**.
2. Click **Load unpacked**, press **⌘⇧G**, and paste
   `~/Library/Application Support/Hawkeye/Extension`.

After an update, press the extension's reload button there: the browser keeps its old copy
otherwise. `Hawkeye --dom ping` checks the connection; `--dom snapshot` and `--dom find <word>`
show what it reads.

The extension runs nothing in pages on its own. When Hawkeye asks, it reads the active tab once
and answers with positions, element kinds and short labels (a button's text, an aria-label, a
field's placeholder), never what is typed into a field. The answer goes to Hawkeye's helper, a
copy of Hawkeye the browser starts through native messaging, over a socket only your user can
open; nothing leaves the Mac.

## Mouse time

While Hawkeye runs, it counts the seconds you use the mouse or trackpad (moving, clicking,
scrolling) against the seconds you use the keyboard or mouse at all. Today's share sits beside
the menu bar icon (turn this off in **Mouse Time**), and the **Mouse Time** section
shows today, the last 7 days and the total. A second counts once however many events fall in
it, and time away from the computer doesn't count. Clicks and scrolls Hawkeye makes for you
don't count as mouse use. Only the per-day counts are kept, in Hawkeye's preferences, saved
every 30 s and on quit; `Hawkeye --mouse-stats` prints them.

## Build and run

```sh
./scripts/build.sh          # builds, signs and installs /Applications/Hawkeye.app
open /Applications/Hawkeye.app
```

Hawkeye needs two permissions in System Settings → Privacy & Security. It doesn't ask at launch:
it asks every time it is activated (double tap or hold of ⌘, triple tap, ⌃⌘S, ⌘⇧Tab, or
**Search Screen**) while either is missing, and opens only once both are on. It shows "Turn on
Hawkeye in Accessibility", raises the macOS prompt and opens the pane. Once Accessibility is on, it
goes straight on to Screen Recording. Until Accessibility is granted, Hawkeye can't use an event
tap, so it reads the ⌘ key state about 60 times a second instead, which needs no permission.
- **Accessibility**, to see the keyboard and press controls. Hawkeye starts as soon as it's on.
- **Screen & System Audio Recording**, for the OCR pass. macOS only applies this grant to a
  fresh launch, so choose **Quit & Reopen** when macOS offers it, or **Relaunch Hawkeye** in
  Hawkeye’s **Settings**. Until then Hawkeye keeps showing "Turn on Screen Recording, then relaunch".

Both are granted once and survive restarts and rebuilds. macOS ties a grant to the app's
signature, so `build.sh` signs with an Apple Development certificate (free, from Xcode → Settings
→ Accounts → Manage Certificates), which makes every build the same app to macOS. It skips revoked
certificates, because macOS refuses to launch apps signed with one and reports them as malware.
The permissions are only asked for again if the signing certificate's name changes, or after an
ad-hoc build (`SIGN_IDENTITY=-`), which macOS treats as a new app every time. Separately, macOS
may now and then ask to confirm that Hawkeye can keep recording the screen.

On Macs with Apple Intelligence, Siri's keyboard shortcut defaults to **Press Either Command
Key Twice**, which opens Siri together with Hawkeye. In System Settings → Apple Intelligence &
Siri → Keyboard shortcut, pick **Press 🌐 S** or a custom shortcut. macOS 26 offers no "Off",
and the left- and right-⌘ options still overlap with Hawkeye, which accepts either ⌘ key.

Developer tools:

```sh
swift test                                  # double-tap detector, matching, OCR words, shortcuts
.build/debug/Hawkeye --dump save            # print matches from windows, menus and OCR, no UI
.build/debug/Hawkeye --dump save --window   # ...only in the front window, as the ⌘ double tap does
.build/debug/Hawkeye --controls [app]       # list the clickable elements of a window (default: front app)
.build/debug/Hawkeye --nav-demo windows,right       # preview ⌘⇧Tab without focusing a window
.build/debug/Hawkeye --peek-demo                    # the window map that holding ⌃⌘ shows
.build/debug/Hawkeye --nav-demo click,down,right    # the triple tap mode, without the keyboard
.build/debug/Hawkeye --nav-demo scroll,left,return  # the ⌃⌘S mode; also find:<word>, near-down (⌘⇧↓), esc
.build/debug/Hawkeye --areas [app]          # list the scrollable areas of a window
.build/debug/Hawkeye --nav-demo area+,area+ # select areas as ⌥→ would, without the keyboard
.build/debug/Hawkeye --switcher-demo apps   # show the ⌘Tab app grid for 4 s, switching nothing
.build/debug/Hawkeye --switcher-demo windows # show the front app's window grid, raising nothing
.build/debug/Hawkeye --demo save            # open, type and search by itself, for screenshots
.build/debug/Hawkeye --demo save --press    # ...then press the first match
```

## How it works

- **Activation** (`DoubleTap.swift`, `KeyTap.swift`): an event tap watches modifier changes.
  Two bare ⌘ presses, each under 0.35 s and starting within 0.4 s of the last release, open
  Hawkeye on the focused window. One bare press held 1–3 s opens it on the whole screen; it
  fires on release, so holding ⌘ before a shortcut or ⌘Tab never opens it. After Esc closes a
  window search, the tap takes a second Esc for 0.35 s (the app never sees it) to widen. A press used in a shortcut (⌘C), combined with ⇧ ⌃ ⌥, or separated by typing or a
  click doesn't count. A third tap within 0.4 s of the second makes it a triple tap: the double
  tap never waits for it, so the bubble opens at once and then switches mode. ⌘ events always pass through, so apps see nothing unusual.
- **Capture**: while Hawkeye is open, the tap takes every key and builds the query itself.
  The overlay never takes focus, so the app you were using stays frontmost.
- **Search** (`Search.swift`): walks the Accessibility tree of each on-screen window, ordered by
  window z-order with the frontmost app's focused window first, and streams results per window.
  Text inside a button or link counts for that control. Each match records whether it came from
  drawn text (title, value, placeholder, static text) or only from an accessibility label or
  tooltip (icon). Window frames are clipped to the displays and the windows above them are
  subtracted. Fully covered windows and matches whose centers are covered are skipped.
- **Menus**: the frontmost app's `AXMenuBar` is walked through submenus; enabled items whose
  titles match become targets, highlighted on their menu-bar title.
- **OCR** (`ScreenText.swift`, `OCRCache.swift`): opening search starts Vision recognition in
  the background. Query edits check for changes at most twice a second. There is no idle polling.
  ScreenCaptureKit excludes Hawkeye and the cursor. Return captures the current region alongside
  the Accessibility walk and compares its pixels and geometry with the previous capture for each
  display. Unchanged captures reuse the Vision candidates or join recognition already in progress.
  Even a small change, such as a blinking caret, can require fresh recognition for that display.
- **Query matching**: Vision candidates keep the text and geometry needed to locate each matching
  substring. The window list and AX hit tests are fresh for each search. A word on a button, link
  or row can resolve to the control, promoting an icon match to visible text. Scrolling, changing
  scope or mode, pressing a target and closing the overlay invalidate the OCR cache.
- **Arrow navigation** (`Nav` in `Search.swift`) requires at least 30% of the destination’s
  width (←/→) or height (↑/↓) to extend beyond the selected edge. The destination cannot
  span both edges of the selection on that axis. Its center must lie in the arrow’s 90°
  sector unless a line parallel to the arrow through either center crosses the other control.
  This lets Up reach a wide tab above a small button. A control far above and slightly
  left of the button is reachable with Up. Left stays put if nothing qualifies.
  Among eligible controls, Hawkeye prefers a direct return, then the next center in the
  same row or column. Otherwise it uses Euclidean distance with a 0.8 weight on the
  perpendicular offset. **⌘⇧ arrows** use the same rules across visible controls in the window.
- **Clickable elements** (`Walker.controls`): known control roles and list rows, plus anything
  that says it can be pressed or opened (`AXPress`, `AXOpen`): chats in Messages, icons in
  Finder, web elements with a click handler. Page-sized ones are left out, as web apps often put
  a click handler on the whole page.
- **Scrollable areas** (`Panes` and `Walker.scrollAreas` in `Search.swift`): native
  `AXScrollArea`s, web pages and frames (`AXWebArea`), and, inside web pages, boxes laid out
  side by side as columns (Chromium doesn't say which of its boxes scroll), and in Catalyst apps
  groups that offer `AXScroll…ByPage` actions. A box that only
  wraps another, or is mostly split into areas, gives way to them. When search opens,
  `ScrollProbe.swift` samples scroll bars, the position of content inside native views and
  Page Reader offsets in the focused window. It checks for movement after a plain arrow
  reaches the app, skipping text fields and ambiguous results. Once selected, the area
  receives small pixel scroll-wheel steps marked so the tap lets them through.
- **Press** (`Press.swift`): menu commands get `AXPress` without opening the menu; controls are
  raised if behind, then pressed (text fields focused, rows clicked). For standalone OCR text,
  Hawkeye brings the app forward and checks the word's pixels again before clicking. If verification
  fails, the query stays available for another Return.

- **Page Reader** (`Extension/`, `PageLink.swift`, `Pages.swift`): the browser starts
  Hawkeye's binary as its native messaging host (it sees the extension's origin as its first
  argument and does nothing else). That helper listens on
  `~/Library/Application Support/Hawkeye/pages/<browser pid>.sock`, so Hawkeye knows which
  browser owns a window's page. A request runs the reader (`page.js`) in the active tab with
  `chrome.scripting`: it lists elements by tag, ARIA role, handlers and cursor, keeps those
  `elementFromPoint` actually reaches, and finds scrolling boxes by overflow. Positions come back
  in CSS pixels and are placed with the page's `AXWebArea` frame (matched by URL, else shape);
  its width over the page's width is the zoom. Inside the page, Hawkeye uses these instead of
  the Accessibility walk, which skips the page altogether when all of it could be read. Frames
  from other sites stay with Accessibility. Page elements are clicked where they show (their
  center, or a visible corner when a sticky header or dialog covers it) and followed by id after
  a scroll. The arrow-key algorithm (`Nav`) is unchanged: it gets cleaner candidates.
- **Mouse time** (`MouseTime.swift`): a second, listen-only event tap sees pointer movement,
  clicks and scrolls without ever holding them up, and skips events carrying Hawkeye's marker.
  Key presses come from the main tap. Counts are bucketed by whole seconds of uptime.
- **⌘⇧Tab** (`Controller.swift`, `Search.swift`): the picker keeps one AX reference per visible
  window. Arrow navigation uses the largest uncovered piece of each window, while the ring shows
  the full frame. After Return, Hawkeye checks the frontmost app and its focused AX window before
  starting window search. If focus fails, the picker refreshes.
- **⌃⌘ + arrow** (`KeyTap.swift`, `Controller.swift`, `Search.swift`): the same windows and
  arrow links as the picker, starting from the frontmost app's focused window. Each press waits
  for the previous window to come forward, so quick presses chain from window to window.
  The window map (`Peek.swift`) waits 0.3 s after ⌃⌘ goes down, so ⌃⌘ shortcuts don't flash it,
  and refreshes after the last queued switch.
- **⌘Tab** (`Switcher.swift`): macOS's switcher is symbolic hot keys 1 and 2 (⌘Tab, ⌘⇧Tab),
  turned off with the private `CGSSetSymbolicHotKeyEnabled`, as app switchers like AltTab do, so
  ⌘Tab reaches the event tap. Apps are ordered by last activation (seeded from window z-order).
  Switching sets the app frontmost through Accessibility as well as `activate()`, since macOS can
  ignore activation requests from a background app. Windows come from `AXWindows` (standard
  windows only); thumbnails from ScreenCaptureKit, matched by window number
  (`_AXUIElementGetWindow`, private), at most 520 px wide.

## Limits

- Password fields and Terminal's Secure Keyboard Entry turn on secure input, which hides typed
  keys from event taps, so the query can't be typed there (and Hawkeye may not open at all).
- Only visible windows on the current Space are searched; background browser tabs, minimized
  windows, closed menus and windows on other Spaces (including behind a full-screen app) aren't.
- The frontmost app's windows rank first within each group, even if another app's floating
  panel is on top.
- ⌘⇧ arrows stay inside one window, and take ⌘⇧ + arrow (text selection) from the app while
  Hawkeye is open. Menu-command matches have no window, so there they step through matches.
- Scrollable areas inside a web page are found by layout, not by asking the page: two
  scrolling boxes stacked one above the other (or a column that doesn't scroll) can show up
  as one area, or as an area that doesn't move. Safari's engine leaves out plain
  `<div>` scrollers, so there such a page is one area unless it marks its parts (`<nav>`, `<main>`). ⌥←/→ also take word-by-word cursor movement
  from the app while Hawkeye is open.
- Chromium and Electron apps build their web accessibility tree on request. Hawkeye asks as soon
  as it opens, but the very first search in such an app can miss web content.
- After a switch, the window grid is skipped if you already typed or clicked by the time it's
  ready, so it never takes a key meant for the app.
- The window grid lists windows on the current Space only (and minimized ones); windows on
  other Spaces or behind a full-screen app aren't shown. ⌘Tab's app grid lists every app.
- ⌘Tab replacement uses private macOS calls, which a future macOS could change.
- ⌃⌘ + arrow keys are taken in every app while Hawkeye runs (Xcode, for one, uses them to go
  back and forward). Fully covered windows can't be reached.
- ⌃⌘S is Show/Hide Sidebar in some apps (Finder, Mail, Notes, OrbStack, cmux). While Hawkeye
  runs it takes the shortcut; the View menu command still works.
- Sliders and steppers aren't in the clickable elements: clicking their middle would change them.
- The glass rim uses a local sample of the selected item, up to 96 pixels on its longest side.
  Hawkeye excludes its own overlay and discards the sample after choosing a hue.
  Neutral items and unavailable samples get a white rim.
- Recognition runs locally. The OCR cache holds Vision candidates and pixel fingerprints in
  memory during search. Hawkeye does not write captures or recognized labels to disk or send
  them to a server.

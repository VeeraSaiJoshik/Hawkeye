import AppKit
import ApplicationServices

enum KeyCommand: Equatable {
    /// `move`: a plain arrow key while something is highlighted: go to the next one that way, or
    /// scroll the selected area. `arrow`: ⌘⇧ + an arrow key, moving to any control nearby.
    /// `appArrow`: an unmodified arrow passed to the app that might scroll a view.
    /// `scrolled`: a wheel gesture or modified arrow passed to the app.
    /// `area`: ⌥←/→, the previous or next scrollable area.
    /// `escape`: Esc, which closes Hawkeye but may be followed by a second Esc. `widen`: that
    /// second Esc, or a long hold of ⌘ while Hawkeye is open: search the whole screen.
    case type(String), backspace, clear, submit, cancel, arrow(Nav.Direction), scrolled
    case move(Nav.Direction, heldFor: TimeInterval = 0)
    case appArrow(Nav.Direction)
    case area(Int), cycle(Int), escape, widen
}

/// Keys for Hawkeye's ⌘Tab switcher. `start`: ⌘Tab. `step`: Tab or ⇧Tab
/// again. `commit`: ⌘ released (apps) or Return (windows). `cancel`: Esc, a click, or (in the
/// window grid) any other key, which then goes on to the app.
enum SwitchKey: Equatable {
    case start, step(Int), arrow(Nav.Direction), commit, cancel
}

private func tapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType,
                         _ event: CGEvent, _ context: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<KeyTap>.fromOpaque(context).takeUnretainedValue()
    return tap.receive(type, event)
}

/// An active session event tap on the main run loop. Outside Hawkeye mode it only watches
/// for a double tap of ⌘ and passes everything through; inside it, it takes every key so the
/// frontmost app never sees the query and never loses focus to Hawkeye.
final class KeyTap {
    /// Marks events Hawkeye posts itself, so the tap lets them through untouched.
    static let marker: Int64 = 0x4841_574B

    var onActivate: (Search.Scope) -> Void = { _ in }
    var onMenu: () -> Void = {}
    var onCommand: (KeyCommand) -> Void = { _ in }
    /// ⌃⌘S (scrollable areas) or a triple tap of ⌘ (clickable elements), whether or not Hawkeye is
    /// open. The triple tap's first two taps have already opened it.
    var onEnter: (Model.Mode) -> Void = { _ in }
    /// ⌃⌘ + an arrow key: focus the nearest visible window that way, whether or not Hawkeye is open.
    var onFocus: (Nav.Direction) -> Void = { _ in }
    /// ⌃⌘ held alone (`hold`), let go (`release`), or used for some other shortcut while held (`other`),
    /// for the map of windows ⌃⌘ + arrow can reach.
    enum Peek { case hold, other, release }
    var onPeek: (Peek) -> Void = { _ in }
    /// True while exactly ⌃⌘ is held.
    private var controlCommand = false
    /// Any key press or modifier change by the user (not Hawkeye's own), for the mouse-time count.
    var onKeyInput: () -> Void = {}
    /// True while something is highlighted, so plain arrow keys move between the highlights
    /// instead of reaching the app.
    var takesArrows: () -> Bool = { false }
    var choosingWindow: () -> Bool = { false }
    /// True while Hawkeye mode owns the keyboard.
    var capturing = false

    /// Hawkeye's ⌘Tab: `apps` while ⌘ is held over the app grid, `windows` while the window
    /// grid waits for a pick.
    enum Switching { case off, apps, windows }
    var switching = Switching.off
    var onSwitch: (SwitchKey) -> Void = { _ in }
    /// True while Hawkeye's switcher stands in for macOS's ⌘Tab.
    var takesCommandTab = false
    /// Counts key presses and clicks, so slow work can tell whether the user moved on meanwhile.
    private(set) var inputs = 0
    var running: Bool { tap != nil }

    private var tap: CFMachPort?
    private var doubleTap = DoubleTap()
    /// Until Accessibility is granted there is no event tap; the ⌘ key is polled instead.
    private var poll: Timer?
    private var lastFlags: (command: Bool, others: Bool) = (false, false)
    /// Keys whose keyDown was dropped: their keyUp is dropped too.
    private var eaten: Set<Int> = []
    /// A hold can start in the app and continue in Hawkeye once a scroll is detected.
    private var arrowDown: (code: Int, time: TimeInterval)?
    /// Identifies the press that owns any queued scroll steps.
    var arrowPressedAt: TimeInterval? { arrowDown?.time }
    /// Until this time, after Esc closed Hawkeye, a second Esc is taken (it widens the search)
    /// instead of reaching the app, where it could dismiss a dialog or leave full screen.
    private var escapeUntil: TimeInterval = 0

    /// Take a second Esc for the next moment.
    func awaitSecondEscape(for interval: TimeInterval = 0.35) {
        escapeUntil = ProcessInfo.processInfo.systemUptime + interval
    }

    func start() -> Bool {
        if running { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: tapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        self.tap = tap
        poll?.invalidate()
        poll = nil
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    /// Watch for the ⌘ double tap without an event tap, by reading the modifier state about
    /// 60 times a second. Reading it needs no permission, so the double tap can ask for one.
    func watchWithoutAccess() {
        guard !running, poll == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    private func sample() {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let now = (command: flags.contains(.maskCommand),
                   others: !flags.intersection([.maskShift, .maskControl, .maskAlternate]).isEmpty)
        guard now != lastFlags else { return }
        lastFlags = now
        let input = DoubleTap.Input.modifiers(command: now.command, others: now.others,
                                              time: ProcessInfo.processInfo.systemUptime)
        switch doubleTap.handle(input) {
        case .doubleTap, .tripleTap: onActivate(.window)
        case .longHold: onActivate(.screen)
        case nil: break
        }
    }

    func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            arrowDown = nil
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.marker { return pass }
        if type != .keyDown && type != .keyUp { arrowDown = nil }
        if type == .keyDown || type == .flagsChanged { onKeyInput() }
        switch type {
        case .flagsChanged:
            let flags = event.flags
            let held = Self.isControlCommand(flags)
            if held != controlCommand {
                controlCommand = held
                onPeek(held ? .hold : .release)
            }
            if switching == .apps && !flags.contains(.maskCommand) { onSwitch(.commit) } // ⌘ let go
            let input = DoubleTap.Input.modifiers(command: flags.contains(.maskCommand),
                                                  others: !flags.intersection([.maskShift, .maskControl, .maskAlternate]).isEmpty,
                                                  time: ProcessInfo.processInfo.systemUptime)
            switch doubleTap.handle(input) {
            case .doubleTap: if capturing { onCommand(.cancel) } else { onActivate(.window) } // again to close
            case .tripleTap: onEnter(.click)
            case .longHold: if capturing { onCommand(.widen) } else { onActivate(.screen) }
            case nil: break
            }
            return pass // ⌘ alone does nothing in apps, so it always goes through
        case .leftMouseDown, .rightMouseDown:
            inputs += 1
            _ = doubleTap.handle(.other)
            if switching != .off { onSwitch(.cancel) }
            if capturing { onCommand(.cancel) }
            return pass
        case .scrollWheel:
            if event.flags.contains(.maskCommand) { _ = doubleTap.handle(.other) } // ⌘-scroll zooms
            if capturing { onCommand(.scrolled) }
            return pass
        default:
            break
        }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let down = type == .keyDown
        if down {
            if arrowDown?.code != code { arrowDown = nil }
            inputs += 1
            _ = doubleTap.handle(.other)
        } else if arrowDown?.code == code {
            arrowDown = nil
        }
        if !down && eaten.remove(code) != nil { return nil }
        if down && controlCommand && Self.focusDirection(code, event) == nil { onPeek(.other) }
        // Match the typed key so both shortcuts follow the current keyboard layout.
        if down, switching != .apps, Self.isControlCommand(event.flags),
           let key = NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.lowercased(),
           key == "s" || key == "," {
            eaten.insert(code)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                if switching == .windows { onSwitch(.cancel) }
                if key == "," { onMenu() } else { onEnter(.scroll) }
            }
            return nil
        }
        // The app grid owns the arrows while ⌘ is held, and the open window picker moves its ring.
        if down && switching != .apps && !(capturing && choosingWindow()), let direction = Self.focusDirection(code, event) {
            eaten.insert(code)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                if switching == .windows { onSwitch(.cancel) }
                if capturing { onCommand(.cancel) }
                onFocus(direction)
            }
            return nil
        }
        if down, let taken = switchKey(code, event) { return taken ? nil : pass }
        if down && !capturing && escapeUntil > 0 {
            let second = code == 53 && ProcessInfo.processInfo.systemUptime < escapeUntil
            escapeUntil = 0
            if second {
                eaten.insert(code)
                onCommand(.widen)
                return nil
            }
        }
        return capturing ? capture(code, down: down, event: event) : pass
    }

    /// ⌃⌘ + an arrow key. Arrow events also carry the numeric-pad and fn flags, so only these four count.
    private static func focusDirection(_ code: Int, _ event: CGEvent) -> Nav.Direction? {
        guard isControlCommand(event.flags) else { return nil }
        return [123: .left, 124: .right, 125: .down, 126: .up][code]
    }

    private static func isControlCommand(_ flags: CGEventFlags) -> Bool {
        flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]) == [.maskCommand, .maskControl]
    }

    /// ⌘Tab and the switcher's keys. True: the key is taken. False: it goes on to the app.
    /// Nil: not a switcher key.
    private func switchKey(_ code: Int, _ event: CGEvent) -> Bool? {
        let flags = event.flags
        let shift = flags.contains(.maskShift)
        let directions: [Int: Nav.Direction] = [123: .left, 124: .right, 125: .down, 126: .up]
        if takesCommandTab, code == 48, flags.contains(.maskCommand),
           flags.intersection([.maskControl, .maskAlternate]).isEmpty {
            eaten.insert(code)
            if switching == .apps {
                onSwitch(.step(shift ? -1 : 1))
            } else if shift {
                // ⇧Tab reverses an existing app grid. From the desktop, ⌘⇧Tab
                // opens a spatial picker that remains active after ⌘ is released.
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    if switching == .windows { onSwitch(.cancel) }
                    onEnter(.windows)
                }
            } else {
                if capturing { onCommand(.cancel) } // ⌘Tab leaves Hawkeye mode for the switcher
                onSwitch(.start)
            }
            return true
        }
        switch switching {
        case .off:
            return nil
        case .apps:
            // ⌘ is held: the grid takes every key.
            eaten.insert(code)
            if let direction = directions[code] { onSwitch(.arrow(direction)) }
            else if code == 53 { onSwitch(.cancel) }  // esc
            else if code == 50 { onSwitch(.step(-1)) } // ⌘`: back one, as in macOS's switcher
            return true
        case .windows:
            if let direction = directions[code] { onSwitch(.arrow(direction)) }
            else if code == 48 { onSwitch(.step(shift ? -1 : 1)) }
            else if code == 36 || code == 76 || code == 49 { onSwitch(.commit) } // return, enter, space
            else if code == 53 { onSwitch(.cancel) }
            else {
                onSwitch(.cancel) // typing goes to the app, which keeps its front window
                return false
            }
            eaten.insert(code)
            return true
        }
    }

    private func capture(_ code: Int, down: Bool, event: CGEvent) -> Unmanaged<CGEvent>? {
        // KeyUps of keys that went down before Hawkeye mode belong to the app.
        guard down else { return Unmanaged.passUnretained(event) }
        let shift = event.flags.contains(.maskShift)
        let option = event.flags.contains(.maskAlternate)
        let directions: [Int: Nav.Direction] = [123: .left, 124: .right, 125: .down, 126: .up]
        if choosingWindow() {
            // The shortcut modifiers may still be down when the first arrow arrives.
            if let direction = directions[code] {
                eaten.insert(code)
                onCommand(.move(direction))
                return nil
            }
            if code == 36 || code == 76 || code == 53 {
                eaten.insert(code)
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    onCommand(code == 53 ? .escape : .submit)
                }
                return nil
            }
        }
        if event.flags.contains(.maskCommand) {
            if shift, let direction = directions[code] {
                eaten.insert(code)
                onCommand(.arrow(direction)) // ⌘⇧ + arrow: move between controls
                return nil
            }
            onCommand(.cancel) // let ⌘-shortcuts through and step aside
            return Unmanaged.passUnretained(event)
        }
        if code == 48, !option, !event.flags.contains(.maskControl) {
            eaten.insert(code)
            onCommand(.cycle(shift ? -1 : 1))
            return nil
        }
        if option, code == 123 || code == 124 {
            eaten.insert(code)
            onCommand(.area(code == 124 ? 1 : -1)) // ⌥←/→: cycle the window's scrollable areas
            return nil
        }
        if let direction = directions[code] {
            let take = !option && takesArrows()
            let plain = !option && !shift && !event.flags.contains(.maskControl)
            guard take || plain else {
                onCommand(.scrolled)
                return Unmanaged.passUnretained(event)
            }
            let now = TimeInterval(event.timestamp) / 1_000_000_000
            let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let start = repeating ? arrowDown?.time ?? now : now
            arrowDown = (code, start)
            if take {
                // The app still needs the keyUp if it received the original keyDown.
                if !repeating { eaten.insert(code) }
                onCommand(.move(direction, heldFor: max(0, now - start)))
                return nil
            } else {
                onCommand(.appArrow(direction))
                return Unmanaged.passUnretained(event)
            }
        }
        eaten.insert(code)
        switch code {
        case 53: onCommand(.escape)                          // esc
        case 36, 76: // One submit per physical Return or keypad Enter press.
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { onCommand(.submit) }
        case 51: onCommand(option ? .clear : .backspace)     // delete
        default:
            if let text = NSEvent(cgEvent: event)?.characters,
               !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                onCommand(.type(text))
            }
        }
        return nil
    }
}

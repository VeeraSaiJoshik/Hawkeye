import AppKit
import ApplicationServices

enum KeyCommand: Equatable {
    /// `arrow`: ⌘⇧ + an arrow key, moving between controls. `scrolled`: the page moved under
    /// the highlights (a scroll gesture or a plain arrow key, both of which reach the app).
    /// `area`: ⌥←/→, the previous or next scrollable area. `scroll`: ↑/↓ while an area is
    /// selected, which scroll it instead of reaching the app.
    case type(String), backspace, clear, next, previous, submit, cancel, arrow(Nav.Direction), scrolled
    case area(Int), scroll(Nav.Direction)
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

    var onActivate: () -> Void = {}
    var onCommand: (KeyCommand) -> Void = { _ in }
    /// True while a scrollable area is selected, so ↑/↓ scroll it.
    var scrollsArea: () -> Bool = { false }
    /// True while Hawkeye mode owns the keyboard.
    var capturing = false
    var running: Bool { tap != nil }

    private var tap: CFMachPort?
    private var doubleTap = DoubleTap()
    /// Until Accessibility is granted there is no event tap; the ⌘ key is polled instead.
    private var poll: Timer?
    private var lastFlags: (command: Bool, others: Bool) = (false, false)
    /// Keys whose keyDown was dropped: their keyUp is dropped too.
    private var eaten: Set<Int> = []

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
        if doubleTap.handle(input) { onActivate() }
    }

    fileprivate func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.marker { return pass }
        switch type {
        case .flagsChanged:
            let flags = event.flags
            let input = DoubleTap.Input.modifiers(command: flags.contains(.maskCommand),
                                                  others: !flags.intersection([.maskShift, .maskControl, .maskAlternate]).isEmpty,
                                                  time: ProcessInfo.processInfo.systemUptime)
            if doubleTap.handle(input) {
                // Double tap again to close.
                if capturing { onCommand(.cancel) } else { onActivate() }
            }
            return pass // ⌘ alone does nothing in apps, so it always goes through
        case .leftMouseDown, .rightMouseDown:
            _ = doubleTap.handle(.other)
            if capturing { onCommand(.cancel) }
            return pass
        case .scrollWheel:
            if capturing { onCommand(.scrolled) }
            return pass
        default:
            break
        }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let down = type == .keyDown
        if down { _ = doubleTap.handle(.other) }
        if !down && eaten.remove(code) != nil { return nil }
        return capturing ? capture(code, down: down, event: event) : pass
    }

    private func capture(_ code: Int, down: Bool, event: CGEvent) -> Unmanaged<CGEvent>? {
        // KeyUps of keys that went down before Hawkeye mode belong to the app.
        guard down else { return Unmanaged.passUnretained(event) }
        let shift = event.flags.contains(.maskShift)
        let option = event.flags.contains(.maskAlternate)
        let directions: [Int: Nav.Direction] = [123: .left, 124: .right, 125: .down, 126: .up]
        if event.flags.contains(.maskCommand) {
            if shift, let direction = directions[code] {
                eaten.insert(code)
                onCommand(.arrow(direction)) // ⌘⇧ + arrow: move between controls
                return nil
            }
            onCommand(.cancel) // let ⌘-shortcuts through and step aside
            return Unmanaged.passUnretained(event)
        }
        if option, code == 123 || code == 124 {
            eaten.insert(code)
            onCommand(.area(code == 124 ? 1 : -1)) // ⌥←/→: cycle the window's scrollable areas
            return nil
        }
        if !option, !shift, code == 125 || code == 126, scrollsArea() {
            eaten.insert(code)
            onCommand(.scroll(code == 125 ? .down : .up)) // scroll the selected area
            return nil
        }
        if directions[code] != nil {
            // Plain arrows belong to the app: they scroll the page or move in its list.
            onCommand(.scrolled)
            return Unmanaged.passUnretained(event)
        }
        eaten.insert(code)
        switch code {
        case 53: onCommand(.cancel)                          // esc
        case 36, 76: onCommand(.submit)                      // return, enter
        case 48: onCommand(shift ? .previous : .next)        // tab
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

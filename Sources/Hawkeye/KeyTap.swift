import AppKit
import ApplicationServices

enum KeyCommand: Equatable {
    case type(String), backspace, clear, next, previous, submit, cancel
}

private func tapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType,
                         _ event: CGEvent, _ context: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<KeyTap>.fromOpaque(context).takeUnretainedValue()
    return tap.receive(type, event)
}

/// An active session event tap on the main run loop. Outside Hawkeye mode it only watches
/// for the home-row chord; inside it, it takes every key so the frontmost app never sees
/// the query and never loses focus to Hawkeye.
final class KeyTap {
    /// Marks events Hawkeye posts itself, so the tap lets them through untouched.
    static let marker: Int64 = 0x4841_574B

    var onChord: (_ leaked: Int) -> Void = { _ in }
    var onCommand: (KeyCommand) -> Void = { _ in }
    /// True while Hawkeye mode owns the keyboard.
    var capturing = false {
        didSet { if capturing && !oldValue { capturedAt = ProcessInfo.processInfo.systemUptime } }
    }
    var running: Bool { tap != nil }

    private var tap: CFMachPort?
    private var detector: ChordDetector = {
        var detector = ChordDetector()
        // `defaults write local.hawkeye.app passThrough -int 1` lets only one chord key reach
        // the app, at the cost of a short delay when two home-row keys overlap while typing.
        let passThrough = UserDefaults.standard.integer(forKey: "passThrough")
        if (1...3).contains(passThrough) { detector.passThrough = passThrough }
        return detector
    }()
    private var queue: [CGEvent] = []
    private var expiry: Timer?
    /// Keys whose keyDown was dropped: their keyUp is dropped too.
    private var eaten: Set<Int> = []
    private var capturedAt: TimeInterval = 0

    func start() -> Bool {
        if running { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: tapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    fileprivate func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.marker { return pass }
        if type == .leftMouseDown || type == .rightMouseDown {
            if capturing { onCommand(.cancel) }
            return pass
        }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let down = type == .keyDown
        if !down && eaten.remove(code) != nil { return nil }
        if capturing { return capture(code, down: down, event: event) }

        let now = ProcessInfo.processInfo.systemUptime
        let input = KeyInput(code: code, down: down, time: now,
                             isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                             commandLike: !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty)
        switch detector.handle(input) {
        case .pass:
            return pass
        case .swallow:
            return nil
        case .hold:
            if let copy = event.copy() { queue.append(copy) }
            scheduleExpiry()
            return nil
        case .release:
            // Replay through the same path so the held keys stay ahead of this one.
            if let copy = event.copy() { queue.append(copy) }
            flush()
            return nil
        case .activate(let leaked):
            for held in queue { eaten.insert(Int(held.getIntegerValueField(.keyboardEventKeycode))) }
            eaten.insert(code)
            queue.removeAll()
            expiry?.invalidate()
            onChord(leaked)
            return nil
        }
    }

    private func capture(_ code: Int, down: Bool, event: CGEvent) -> Unmanaged<CGEvent>? {
        // KeyUps of keys that went down before Hawkeye mode belong to the app.
        guard down else { return Unmanaged.passUnretained(event) }
        if event.flags.contains(.maskCommand) {
            onCommand(.cancel) // let ⌘-shortcuts through and step aside
            return Unmanaged.passUnretained(event)
        }
        eaten.insert(code)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        // Stragglers of the chord itself, and fingers still resting on it.
        if HomeRow.codes.contains(code)
            && (isRepeat || ProcessInfo.processInfo.systemUptime - capturedAt < 0.2) { return nil }
        let shift = event.flags.contains(.maskShift)
        let option = event.flags.contains(.maskAlternate)
        switch code {
        case 53: onCommand(.cancel)                          // esc
        case 36, 76: onCommand(.submit)                      // return, enter
        case 48: onCommand(shift ? .previous : .next)        // tab
        case 124, 125: onCommand(.next)                      // → ↓
        case 123, 126: onCommand(.previous)                  // ← ↑
        case 51: onCommand(option ? .clear : .backspace)     // delete
        default:
            if let text = NSEvent(cgEvent: event)?.characters,
               !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                onCommand(.type(text))
            }
        }
        return nil
    }

    private func scheduleExpiry() {
        guard expiry == nil || !expiry!.isValid else { return }
        let timer = Timer(timeInterval: detector.window, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.detector.expire(now: ProcessInfo.processInfo.systemUptime) { self.flush() }
        }
        RunLoop.main.add(timer, forMode: .common)
        expiry = timer
    }

    private func flush() {
        expiry?.invalidate()
        for event in queue { Self.post(event) }
        queue.removeAll()
    }

    static func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        event.post(tap: .cgSessionEventTap)
    }

    /// Type `count` backspaces into the focused app, bypassing the tap.
    static func backspace(_ count: Int) {
        let source = CGEventSource(stateID: .hidSystemState)
        for _ in 0..<count {
            for down in [true, false] {
                if let event = CGEvent(keyboardEventSource: source, virtualKey: 51, keyDown: down) {
                    event.flags = []
                    post(event)
                }
            }
        }
    }
}

import AppKit

/// Seconds of input in one day: `mouse`, seconds in which the mouse or trackpad moved, clicked or
/// scrolled; `active`, seconds with any input, keys included.
struct InputTally: Codable, Equatable {
    var mouse = 0
    var active = 0

    static func + (a: InputTally, b: InputTally) -> InputTally {
        InputTally(mouse: a.mouse + b.mouse, active: a.active + b.active)
    }

    /// The mouse's share of active time: "6%", "<1%", or "–" before any input.
    var share: String {
        guard active > 0 else { return "–" }
        if mouse > 0 && mouse * 100 < active { return "<1%" }
        return "\(Int((Double(mouse) * 100 / Double(active)).rounded()))%"
    }

    static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        if seconds < 3600 { return "\(seconds / 60) min \(seconds % 60) s" }
        return "\(seconds / 3600) h \(seconds / 60 % 60) min"
    }
}

/// Input seconds by day. A second counts once however many events fall in it, so a mouse that is
/// moving continuously adds one second a second, and a single click adds one.
struct MouseLedger: Codable, Equatable {
    /// Keyed by local date, "2026-12-22".
    var days: [String: InputTally] = [:]
    private var lastMouse = Int.min
    private var lastActive = Int.min
    private enum CodingKeys: String, CodingKey { case days }

    /// Returns whether anything was added. `day` is only worked out when a new second begins.
    @discardableResult
    mutating func record(mouse: Bool, second: Int, day: @autoclosure () -> String) -> Bool {
        let newActive = second != lastActive
        let newMouse = mouse && second != lastMouse
        guard newActive || newMouse else { return false }
        let key = day()
        if newActive { lastActive = second; days[key, default: InputTally()].active += 1 }
        if newMouse { lastMouse = second; days[key, default: InputTally()].mouse += 1 }
        return true
    }

    func total(_ keys: [String]) -> InputTally { keys.compactMap { days[$0] }.reduce(InputTally(), +) }
    var allTime: InputTally { days.values.reduce(InputTally(), +) }

    static func day(_ date: Date = Date(), calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Today and the six days before it.
    static func week(_ date: Date = Date(), calendar: Calendar = .current) -> [String] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: -$0, to: date) }.map { day($0, calendar: calendar) }
    }
}

private func mouseCallback(_ proxy: CGEventTapProxy, _ type: CGEventType,
                           _ event: CGEvent, _ context: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if let context { Unmanaged<MouseTime>.fromOpaque(context).takeUnretainedValue().receive(type, event) }
    return Unmanaged.passUnretained(event)
}

/// Counts how many seconds the mouse is used while Hawkeye runs, against seconds of any input.
/// It watches through a listen-only tap, separate from the keyboard tap, so pointer movement is
/// never held up, and it skips the clicks and scrolls Hawkeye posts itself. Only the per-day
/// counts are kept: no positions, no apps.
final class MouseTime {
    static let defaultsKey = "mouseLedger"
    private(set) var ledger: MouseLedger
    private var tap: CFMachPort?
    private var saver: Timer?
    private var dirty = false

    init() {
        let data = UserDefaults.standard.data(forKey: Self.defaultsKey)
        ledger = data.flatMap { try? JSONDecoder().decode(MouseLedger.self, from: $0) } ?? MouseLedger()
    }

    var today: InputTally { ledger.total([MouseLedger.day()]) }
    var week: InputTally { ledger.total(MouseLedger.week()) }
    /// The first day with any count, for "since Dec 22".
    var firstDay: String? { ledger.days.keys.min() }

    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                    .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                          options: .listenOnly, eventsOfInterest: mask,
                                          callback: mouseCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        saver = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.save() }
        return true
    }

    fileprivate func receive(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        if event.getIntegerValueField(.eventSourceUserData) == KeyTap.marker { return } // Hawkeye's own
        record(mouse: true)
    }

    /// A key press or modifier change, from the keyboard tap.
    func keyPressed() { record(mouse: false) }

    private func record(mouse: Bool) {
        let second = Int(ProcessInfo.processInfo.systemUptime.rounded(.down))
        if ledger.record(mouse: mouse, second: second, day: MouseLedger.day()) { dirty = true }
    }

    /// Writes only when something was counted, so a second copy (a demo run) that counted nothing
    /// never overwrites the running app's totals.
    func save() {
        guard dirty, let data = try? JSONEncoder().encode(ledger) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        dirty = false
    }
}

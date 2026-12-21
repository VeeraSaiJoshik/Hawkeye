import Foundation

/// Recognizes the ⌘ gestures (either side): a double tap, two short bare presses in quick
/// succession; a triple tap, a third one right after (the double tap has fired by then, so it
/// never waits to see whether a third is coming); and a long hold, one bare press held for a while and then released. A press that
/// is part of a shortcut (⌘C), combined with ⇧ ⌃ ⌥, or interrupted by typing or a click doesn't
/// count. The long hold fires on release, so holding ⌘ before a shortcut or ⌘Tab never opens it.
struct DoubleTap {
    enum Input {
        /// Modifier state after a flagsChanged event.
        case modifiers(command: Bool, others: Bool, time: TimeInterval)
        /// Any keyDown or mouse click.
        case other
    }

    enum Gesture: Equatable { case doubleTap, tripleTap, longHold }

    var maxHold: TimeInterval = 0.35
    var maxGap: TimeInterval = 0.4
    /// A long hold lasts at least this long, and at most `maxLongHold` (held longer, it was
    /// more likely forgotten than meant).
    var minLongHold: TimeInterval = 1
    var maxLongHold: TimeInterval = 3

    private var pressedAt: TimeInterval?
    private var clean = false
    private var lastTap: TimeInterval?
    /// Taps so far in this quick succession.
    private var taps = 0

    /// The gesture this input completes, if any.
    mutating func handle(_ input: Input) -> Gesture? {
        switch input {
        case .other:
            clean = false
            lastTap = nil
            return nil
        case let .modifiers(command, others, time):
            if others {
                clean = false
                lastTap = nil
                return nil
            }
            if command {
                if pressedAt == nil {
                    pressedAt = time
                    clean = true
                }
                return nil
            }
            guard let start = pressedAt else { return nil }
            pressedAt = nil
            let held = time - start
            guard clean else {
                lastTap = nil
                return nil
            }
            if held >= minLongHold {
                lastTap = nil
                return held <= maxLongHold ? .longHold : nil
            }
            guard held <= maxHold else {
                lastTap = nil
                return nil
            }
            if let last = lastTap, start - last <= maxGap { taps += 1 } else { taps = 1 }
            lastTap = time
            if taps == 2 { return .doubleTap }
            guard taps == 3 else { return nil }
            lastTap = nil
            return .tripleTap
        }
    }
}

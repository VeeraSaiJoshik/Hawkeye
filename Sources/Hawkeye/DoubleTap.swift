import Foundation

/// Recognizes a double tap of ⌘ (either side): two short, bare presses in quick succession.
/// A press that is part of a shortcut (⌘C), held too long, or combined with ⇧ ⌃ ⌥ doesn't count,
/// and typing or clicking between the taps starts over.
struct DoubleTap {
    enum Input {
        /// Modifier state after a flagsChanged event.
        case modifiers(command: Bool, others: Bool, time: TimeInterval)
        /// Any keyDown or mouse click.
        case other
    }

    var maxHold: TimeInterval = 0.35
    var maxGap: TimeInterval = 0.4

    private var pressedAt: TimeInterval?
    private var clean = false
    private var lastTap: TimeInterval?

    /// True when this input completes a double tap.
    mutating func handle(_ input: Input) -> Bool {
        switch input {
        case .other:
            clean = false
            lastTap = nil
            return false
        case let .modifiers(command, others, time):
            if others {
                clean = false
                lastTap = nil
                return false
            }
            if command {
                if pressedAt == nil {
                    pressedAt = time
                    clean = true
                }
                return false
            }
            guard let start = pressedAt else { return false }
            pressedAt = nil
            guard clean, time - start <= maxHold else {
                lastTap = nil
                return false
            }
            if let last = lastTap, start - last <= maxGap {
                lastTap = nil
                return true
            }
            lastTap = time
            return false
        }
    }
}

import Foundation

/// Physical home-row keys as ANSI key codes, so the chord is the same on any layout.
enum HomeRow {
    static let codes: Set<Int> = [0, 1, 2, 3, 38, 40, 37, 41] // a s d f j k l ;
}

struct KeyInput {
    var code: Int
    var down: Bool
    var time: TimeInterval
    var isRepeat = false
    /// ⌘, ⌃ or ⌥ is held: the key is a shortcut, never part of the chord.
    var commandLike = false
}

/// Decides, event by event, whether a home-row mash is forming.
///
/// The first `passThrough` home-row keys held at once are delivered immediately, so ordinary
/// typing has no added latency. From the next held key on, keyDowns are held back until the
/// chord completes (they are dropped) or the input turns out to be typing (they are replayed
/// in order). At most `passThrough` characters reach the focused app during a mash.
struct ChordDetector {
    enum Decision: Equatable {
        case pass                  // deliver this event now
        case hold                  // keep this event back
        case swallow               // drop this event
        case release               // deliver the held events, then this one
        case activate(leaked: Int) // chord complete: drop the held events and this one
    }

    var threshold = 6
    var window: TimeInterval = 0.3
    var passThrough = 2

    /// Home-row keys physically down, with the time each went down.
    private(set) var held: [Int: TimeInterval] = [:]
    /// Keys whose keyDown is currently being held back.
    private(set) var heldBack: Set<Int> = []
    private var holdStart: TimeInterval = 0

    var holding: Bool { !heldBack.isEmpty }

    mutating func handle(_ input: KeyInput) -> Decision {
        if !input.down {
            guard held.removeValue(forKey: input.code) != nil else { return .pass }
            return holding ? endHold() : .pass
        }
        guard HomeRow.codes.contains(input.code), !input.commandLike else {
            // Another key or a shortcut means this is typing.
            return holding ? endHold() : .pass
        }
        if input.isRepeat {
            // A repeat delivered now would jump ahead of held-back keys.
            return holding ? .swallow : .pass
        }
        held[input.code] = input.time
        let recent = held.filter { input.time - $0.value <= window }
        if recent.count >= threshold {
            let leaked = recent.keys.filter { $0 != input.code && !heldBack.contains($0) }.count
            held.removeAll()
            heldBack.removeAll()
            return .activate(leaked: leaked)
        }
        if recent.count > passThrough {
            if !holding { holdStart = input.time }
            heldBack.insert(input.code)
            return .hold
        }
        return .pass
    }

    /// Call when the hold may have gone stale. True means: deliver the held events now.
    mutating func expire(now: TimeInterval) -> Bool {
        guard holding, now - holdStart >= window - 0.01 else { return false }
        heldBack.removeAll()
        return true
    }

    private mutating func endHold() -> Decision {
        heldBack.removeAll()
        return .release
    }
}

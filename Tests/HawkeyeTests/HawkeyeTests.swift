import Testing
@testable import Hawkeye

// a s d f j k l ;
private let a = 0, s = 1, d = 2, f = 3, j = 38, k = 40, l = 37, semi = 41

private func down(_ code: Int, at time: Double, command: Bool = false) -> KeyInput {
    KeyInput(code: code, down: true, time: time, commandLike: command)
}
private func up(_ code: Int, at time: Double) -> KeyInput { KeyInput(code: code, down: false, time: time) }

@Suite struct ChordTests {
    @Test func mashActivatesInAnyOrder() {
        var chord = ChordDetector()
        let keys = [l, a, semi, f, j, k]
        let decisions = keys.enumerated().map { chord.handle(down($0.element, at: Double($0.offset) * 0.02)) }
        #expect(decisions == [.pass, .pass, .hold, .hold, .hold, .activate(leaked: 2)])
        #expect(!chord.holding)
    }

    @Test func ordinaryTypingPassesThroughUntouched() {
        var chord = ChordDetector()
        // "flask" typed with brief overlaps, never more than two keys held.
        var t = 0.0
        for key in [f, l, a, s, k] {
            do { let r = chord.handle(down(key, at: t)); #expect(r == .pass) }
            do { let r = chord.handle(up(key, at: t + 0.06)); #expect(r == .pass) }
            t += 0.09
        }
    }

    @Test func threeKeyRollReplaysWhenAKeyIsReleased() {
        var chord = ChordDetector()
        do { let r = chord.handle(down(a, at: 0)); #expect(r == .pass) }
        do { let r = chord.handle(down(s, at: 0.01)); #expect(r == .pass) }
        do { let r = chord.handle(down(d, at: 0.02)); #expect(r == .hold) }
        do { let r = chord.handle(up(a, at: 0.05)); #expect(r == .release) }
        #expect(!chord.holding)
    }

    @Test func otherKeysAndShortcutsReleaseTheHold() {
        var chord = ChordDetector()
        _ = chord.handle(down(a, at: 0))
        _ = chord.handle(down(s, at: 0.01))
        _ = chord.handle(down(d, at: 0.02))
        do { let r = chord.handle(down(14, at: 0.03)); #expect(r == .release) } // e
        _ = chord.handle(down(f, at: 0.04))
        #expect(chord.holding)
        do { let r = chord.handle(down(j, at: 0.05, command: true)); #expect(r == .release) }
    }

    @Test func staleHoldExpiresAndSlowPressesDoNotCount() {
        var chord = ChordDetector()
        _ = chord.handle(down(a, at: 0))
        _ = chord.handle(down(s, at: 0.01))
        _ = chord.handle(down(d, at: 0.02))
        do { let r = chord.expire(now: 0.1); #expect(!r) }
        do { let r = chord.expire(now: 0.33); #expect(r) }
        // Keys held since long ago don't make a later press a chord.
        for (i, key) in [f, j].enumerated() { _ = chord.handle(down(key, at: 1 + Double(i) * 0.01)) }
        do { let r = chord.handle(down(k, at: 1.02)); #expect(r != .activate(leaked: 2)) }
    }
}

@Suite struct MatchTests {
    @Test func qualityPrefersWholeLabelThenWordStart() {
        #expect(Match.quality("Save", "save") == 3)
        #expect(Match.quality("Save…", "save") == 3)
        #expect(Match.quality("Save to playlist", "save") == 2)
        #expect(Match.quality("Autosave settings", "save") == 1)
        #expect(Match.quality("Open", "save") == 0)
        #expect(Match.quality("Café  Menu", "cafe menu") == 3)
    }
}

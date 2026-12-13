import Testing
@testable import Hawkeye

private func cmd(_ down: Bool, at time: Double, others: Bool = false) -> DoubleTap.Input {
    .modifiers(command: down, others: others, time: time)
}

/// Feeds inputs and reports which ones completed a double tap.
private func run(_ inputs: [DoubleTap.Input]) -> [Int] {
    var detector = DoubleTap()
    return inputs.indices.filter { detector.handle(inputs[$0]) }
}

@Suite struct DoubleTapTests {
    @Test func twoQuickTapsActivateOnTheSecondRelease() {
        #expect(run([cmd(true, at: 0), cmd(false, at: 0.08), cmd(true, at: 0.2), cmd(false, at: 0.28)]) == [3])
    }

    @Test func shortcutsAndOtherModifiersDoNotCount() {
        // ⌘C then a tap: the first press was a shortcut.
        #expect(run([cmd(true, at: 0), .other, cmd(false, at: 0.1), cmd(true, at: 0.2), cmd(false, at: 0.28)]).isEmpty)
        // ⌘⇧ in the middle of the second tap.
        #expect(run([cmd(true, at: 0), cmd(false, at: 0.08), cmd(true, at: 0.2), cmd(true, at: 0.22, others: true),
                     cmd(false, at: 0.28)]).isEmpty)
    }

    @Test func slowTapsLongHoldsAndTypingInBetweenDoNotCount() {
        #expect(run([cmd(true, at: 0), cmd(false, at: 0.08), cmd(true, at: 0.9), cmd(false, at: 0.98)]).isEmpty)
        #expect(run([cmd(true, at: 0), cmd(false, at: 0.6), cmd(true, at: 0.7), cmd(false, at: 0.78)]).isEmpty)
        #expect(run([cmd(true, at: 0), cmd(false, at: 0.08), .other, cmd(true, at: 0.2), cmd(false, at: 0.28)]).isEmpty)
    }

    @Test func aThirdTapStartsOver() {
        let taps = (0..<6).map { cmd($0 % 2 == 0, at: Double($0) * 0.08) }
        #expect(run(taps) == [3]) // tap 3 starts a new pair, not a second activation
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

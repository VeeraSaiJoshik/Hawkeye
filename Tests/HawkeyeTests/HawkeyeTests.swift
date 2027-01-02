import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import Hawkeye

private func cmd(_ down: Bool, at time: Double, others: Bool = false) -> DoubleTap.Input {
    .modifiers(command: down, others: others, time: time)
}

/// Feeds inputs and reports which ones completed the gesture (a double tap by default).
private func run(_ inputs: [DoubleTap.Input], _ gesture: DoubleTap.Gesture = .doubleTap) -> [Int] {
    var detector = DoubleTap()
    return inputs.indices.filter { detector.handle(inputs[$0]) == gesture }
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

    @Test func aThirdQuickTapIsATripleTapAndAFourthStartsOver() {
        let taps = (0..<10).map { cmd($0 % 2 == 0, at: Double($0) * 0.08) }
        #expect(run(taps) == [3, 9]) // the double tap fires at once, without waiting for a third
        #expect(run(taps, .tripleTap) == [5])
        // A third tap that comes late, or after typing, is the first of a new pair.
        let pair = Array(taps[0..<4])
        #expect(run(pair + [cmd(true, at: 0.9), cmd(false, at: 0.98)], .tripleTap).isEmpty)
        #expect(run(pair + [.other, cmd(true, at: 0.32), cmd(false, at: 0.4)], .tripleTap).isEmpty)
    }

    @Test func aLongBareHoldFiresOnRelease() {
        #expect(run([cmd(true, at: 0), cmd(false, at: 1.2)], .longHold) == [1])
        #expect(run([cmd(true, at: 0), cmd(false, at: 1.2)]).isEmpty) // not a double tap
        // Too short (⌘ held over a link, then let go), too long, used for a shortcut (⌘Tab, ⌘C)
        // or with ⇧: nothing.
        #expect(run([cmd(true, at: 0), cmd(false, at: 0.7)], .longHold).isEmpty)
        #expect(run([cmd(true, at: 0), cmd(false, at: 5)], .longHold).isEmpty)
        #expect(run([cmd(true, at: 0), .other, cmd(false, at: 1.2)], .longHold).isEmpty)
        #expect(run([cmd(true, at: 0), cmd(true, at: 0.3, others: true), cmd(false, at: 1.2)], .longHold).isEmpty)
        // A tap followed by a long hold is a long hold, not a double tap.
        #expect(run([cmd(true, at: 0), cmd(false, at: 0.08), cmd(true, at: 0.2), cmd(false, at: 1.4)], .longHold) == [3])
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

    @Test func ocrOccurrencesScoreEachPlaceTheWordAppears() {
        let line = "2. Compute the following; recompute later"
        let hits = Match.occurrences(of: "compute", in: line)
        #expect(hits.map(\.quality) == [2, 1])
        #expect(String(line[hits[0].range]) == "Compute")
        #expect(Match.occurrences(of: "chat", in: "Chat").map(\.quality) == [3])
    }

    @Test func ocrBoxesUseTheCapturedRegionInGlobalPoints() {
        let region = CGRect(x: -960, y: 120, width: 800, height: 400)
        let box = CGRect(x: 0.25, y: 0.75, width: 0.5, height: 0.125)
        #expect(ScreenText.Frame.rect(for: box, in: region) == CGRect(x: -760, y: 170, width: 400, height: 50))
    }

    @Test func visibleTextComesBeforeIconsAndMenusWhateverTheWindow() {
        func target(_ label: String, rank: Int, tier: Target.Tier) -> Target {
            Target(element: nil, window: nil, pid: 0, appName: "", label: label, role: "AXButton",
                   frame: .zero, rank: rank, quality: 3, tier: tier)
        }
        let order = Match.ordered([target("menu", rank: -150_000, tier: .menu),
                                   target("front icon", rank: -200_000, tier: .icon),
                                   target("back text", rank: 7, tier: .text),
                                   target("front text", rank: -200_000, tier: .text)]).map(\.label)
        #expect(order == ["front text", "back text", "front icon", "menu"])
    }

    @Test func menuShortcutsReadLikeTheMenu() {
        #expect(Match.shortcut("t", modifiers: 0) == "⌘T")
        #expect(Match.shortcut("S", modifiers: 1) == "⇧⌘S")
        #expect(Match.shortcut("E", modifiers: 4) == "⌃⌘E")
        #expect(Match.shortcut("", modifiers: 0) == "")
    }
}

@Suite struct OCRCacheTests {
    @Test func unchangedFramesShareRecognitionEvenAcrossConcurrentQueries() async {
        let cache = OCRCache()
        await confirmation(expectedCount: 3) { scan in
            async let first = cache.lines(on: 1, fingerprint: 10) { scan(); return [] }
            async let second = cache.lines(on: 1, fingerprint: 10) { scan(); return [] }
            _ = await (first, second)
            _ = await cache.lines(on: 2, fingerprint: 10) { scan(); return [] }
            _ = await cache.lines(on: 1, fingerprint: 10) { scan(); return [] }
            _ = await cache.lines(on: 1, fingerprint: 11) { scan(); return [] }
        }
    }

    @Test func failedRecognitionCanBeRetriedOnTheSamePixels() async {
        let cache = OCRCache()
        let failed = await cache.lines(on: 1, fingerprint: 42) { nil }
        let retried = await cache.lines(on: 1, fingerprint: 42) { [] }
        #expect(failed == nil)
        #expect(retried?.isEmpty == true)
    }

    @Test func fingerprintsRespectScalePositionAndChangesWithinAWord() throws {
        let bounds = CGRect(x: -40, y: 20, width: 32, height: 16)
        let context = try #require(CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        func capture(_ area: CGRect) throws -> ScreenText.Frame {
            let image = try #require(context.makeImage())
            return ScreenText.Frame(displayID: 1, bounds: area, image: image)
        }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        let before = try capture(bounds)
        let shifted = bounds.offsetBy(dx: 1, dy: 0)
        let moved = try capture(shifted)
        let fingerprint = try #require(before.fingerprint(in: bounds))
        #expect(fingerprint != moved.fingerprint(in: shifted))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 50, y: 24, width: 4, height: 4))
        let after = try capture(bounds)
        #expect(fingerprint != after.fingerprint(in: bounds))
        let word = CGRect(x: -16, y: 21, width: 6, height: 5)
        let changed = try #require(ScreenText.Word(word, in: before))
        #expect(changed.matches(before))
        #expect(!changed.matches(after))
        #expect(!changed.matches(moved))
        let other = try #require(ScreenText.Word(word.offsetBy(dx: -18, dy: 0), in: before))
        #expect(other.matches(after))
        #expect(!other.matches(ScreenText.Frame(displayID: 2, bounds: bounds, image: before.image)))
        #expect(before.fingerprint(in: .zero) == nil)
    }
}

@Suite struct NavTests {
    @Test func glassTakesItsHueFromArtworkInsideANeutralRow() throws {
        let context = try #require(CGContext(data: nil, width: 96, height: 16, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 16))
        let plain = try #require(context.makeImage())
        #expect(ScreenText.dominantHue(in: plain) == nil)
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 3, y: 3, width: 10, height: 10))
        let green = try #require(context.makeImage())
        let hue = try #require(ScreenText.dominantHue(in: green))
        #expect(abs(hue - 1.0 / 3) < 0.04)
    }

    @Test func reversingMidHopStartsAtTheVisibleFrameAndSettlesExactly() {
        let row = CGRect(x: 20, y: 100, width: 360, height: 52)
        let button = CGRect(x: 400, y: 106, width: 40, height: 40)
        let hop = FocusHop(from: row, to: button, start: 1)
        let now = hop.start + 0.4 * hop.duration
        let visible = hop.frame(at: now)
        #expect(visible.midY < row.midY && visible.midX > row.midX && visible.midX < button.midX)
        let reverse = FocusHop(from: visible, to: row, start: now)
        #expect(reverse.frame(at: now) == visible)
        #expect(reverse.frame(at: now + 0.3) == row)
        #expect(hop.frame(at: 2) == button)
    }

    @Test func touchingRowsAndNestedButtonsKeepSeparateOutlines() throws {
        let row = CGRect(x: 10, y: 10, width: 200, height: 36)
        let next = row.offsetBy(dx: 0, dy: row.height)
        let rows = TargetOutline.layout([row, row, next], active: nil)
        #expect(rows.count == 2)
        let gap = try #require(rows.last?.box.minY) - rows[0].box.maxY
        #expect(gap >= 4)

        let button = CGRect(x: 182, y: 15, width: 28, height: 26)
        let nested = TargetOutline.layout([row, button], active: nil)
        let large = try #require(nested.last)
        #expect(large.cutouts.contains { $0.contains(CGPoint(x: large.box.maxX, y: button.midY)) })
        let glass = button.insetBy(dx: -6, dy: -5)
        let inactive = TargetOutline.layout([row, button], active: glass)
        #expect(inactive.count == 1)
        #expect(inactive[0].cutouts.contains { $0.contains(glass) })
    }

    @Test func aNarrowWindowEdgeIsSelectableUntilFullyCovered() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let left = CGRect(x: 0, y: 0, width: 500, height: 800)
        let right = left.offsetBy(dx: 505, dy: 0)
        #expect(Walker.exposedPart(of: screen, on: [screen], behind: [left, right])
                == CGRect(x: 500, y: 0, width: 5, height: 800))
        #expect(Walker.exposedPart(of: screen, on: [screen], behind: [left, right.offsetBy(dx: -5, dy: 0)]) == nil)
    }

    @Test func visibilityClipsToDisplaysAndExcludesTheGapBetweenThem() {
        let left = CGRect(x: -900, y: 0, width: 800, height: 600)
        let right = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let spanning = CGRect(x: -300, y: 400, width: 600, height: 400)
        #expect(Walker.exposedPart(of: spanning, on: [left, right], behind: [right])
                == CGRect(x: -300, y: 400, width: 200, height: 200))
        #expect(Walker.exposedPart(of: spanning, on: [left, right], behind: [left, right]) == nil)
    }

    /// A 3×3 grid of 40×20 buttons, 60 apart.
    private let grid = (0..<9).map { CGRect(x: 60 * ($0 % 3), y: 60 * ($0 / 3), width: 40, height: 20) }

    @Test func arrowsMoveToTheNeighbourInLine() {
        let middle = grid[4]
        #expect(Nav.pick(from: middle, .right, among: grid) == 5)
        #expect(Nav.pick(from: middle, .left, among: grid) == 3)
        #expect(Nav.pick(from: middle, .down, among: grid) == 7)
        #expect(Nav.pick(from: middle, .up, among: grid) == 1)
    }

    @Test func arrowsReachWideTabsBeforeControlsBeyondThem() {
        let options = CGRect(x: 1291, y: 341, width: 28, height: 28)
        let tab = CGRect(x: 1192, y: 299, width: 130, height: 34)
        let filter = CGRect(x: 1280, y: 261, width: 28, height: 28)
        #expect(Nav.pick(from: options, .up, among: [filter, tab]) == 1)
        #expect(Nav.pick(from: options, .up, among: [filter, tab.offsetBy(dx: -25, dy: 0)]) == 0)

        // The same geometry applies when moving sideways along a toolbar.
        func transpose(_ r: CGRect) -> CGRect {
            CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width)
        }
        #expect(Nav.pick(from: transpose(options), .left, among: [filter, tab].map(transpose)) == 1)
    }

    @Test func arrowsRequireThirtyPercentOfTheDestinationBeyondTheEdge() {
        let source = CGRect(x: 0, y: 0, width: 100, height: 100)
        for direction in Nav.Direction.allCases {
            func candidate(beyond: CGFloat, length: CGFloat = 50, offset: CGFloat = 0) -> CGRect {
                let start = direction == .left || direction == .up ? -beyond : 100 + beyond - length
                if direction == .left || direction == .right {
                    return CGRect(x: start, y: 40 + offset, width: length, height: 20)
                }
                return CGRect(x: 40 + offset, y: start, width: 20, height: length)
            }
            let almost = candidate(beyond: 14.99)
            let exact = candidate(beyond: 15)
            #expect(Nav.pick(from: source, direction, among: [almost]) == nil)
            #expect(Nav.pick(from: source, direction, among: [almost, exact]) == 1)
            // Both source edges are covered on the movement axis, even though
            // the destination is in a different row or column.
            let spanning = candidate(beyond: 160, length: 270, offset: 65)
            let sharedEdge = candidate(beyond: 160, length: 260, offset: 65)
            #expect(Nav.pick(from: source, direction, among: [spanning, sharedEdge]) == nil)
        }
    }

    @Test func directionsFilterBeforeDiscountingThePerpendicularDistance() {
        let origin = CGRect(x: 0, y: 0, width: 20, height: 20)
        for direction in Nav.Direction.allCases {
            func item(_ forward: CGFloat, _ sideways: CGFloat) -> CGRect {
                switch direction {
                case .right: return origin.offsetBy(dx: forward, dy: sideways)
                case .left: return origin.offsetBy(dx: -forward, dy: sideways)
                case .up: return origin.offsetBy(dx: sideways, dy: -forward)
                case .down: return origin.offsetBy(dx: sideways, dy: forward)
                }
            }
            let choices = [origin, item(300, 1), item(20, 21), item(50, 48), item(60, -25)]
            // The 0.8 weight puts (50, 48) just ahead of (60, -25), while the
            // closer (20, 21) is still outside the original sector.
            #expect(Nav.pick(from: origin, direction, among: choices) == 3)
            #expect(Nav.links(choices)[0][direction.rawValue] == 3)
            #expect(Nav.pick(from: origin, direction, among: [item(30, -30)]) == 0)
            #expect(Nav.pick(from: origin, direction, among: [item(20, -21), item(-30, 0)]) == nil)
            #expect(Nav.pick(from: origin, direction, among: [item(40, 37.5), item(50, 0)]) == 1)
            #expect(Nav.pick(from: origin, direction, among: [item(30, 100), item(70, 74)]) == nil)

            // A much closer diagonal loses to the first center on the same axis,
            // regardless of the order or dimensions of the aligned controls.
            let row = [origin, item(25, 4), item(300, 0), item(130, 0).insetBy(dx: -6, dy: 3), item(-30, 0)]
            #expect(Nav.pick(from: origin, direction, among: row) == 3)
            #expect(Nav.links(row)[0][direction.rawValue] == 3)
        }
        #expect(Nav.pick(from: grid[0], .down, among: [CGRect(x: -10, y: -10, width: 300, height: 40)]) == nil)
        #expect(Nav.links(grid)[4] == [1, 7, 3, 5])
        #expect(Nav.links(grid)[0] == [nil, 3, nil, 1])
    }

    @Test func blockedArrowsStretchTheLeadingRimThenReturnToTheButton() {
        let button = CGRect(x: 80, y: 110, width: 36, height: 32)
        for direction in Nav.Direction.allCases {
            let bump = EdgeBump(direction: direction)
            let pulled = bump.frame(button, at: bump.start + 0.08)
            switch direction {
            case .right: #expect(abs(pulled.minX - button.minX) < 0.001 && pulled.maxX > button.maxX)
            case .left:  #expect(abs(pulled.maxX - button.maxX) < 0.001 && pulled.minX < button.minX)
            case .down:  #expect(abs(pulled.minY - button.minY) < 0.001 && pulled.maxY > button.maxY)
            case .up:    #expect(abs(pulled.maxY - button.maxY) < 0.001 && pulled.minY < button.minY)
            }
            #expect(bump.frame(button, at: bump.start + 0.3) == button)
        }
    }

    @MainActor @Test func reversingAnArrowReturnsToThePreviousControlWhileItIsStillPresent() {
        let controller = Controller()
        let model = controller.model
        func button(_ id: Int, _ x: CGFloat, _ y: CGFloat) -> Target {
            Target(element: nil, window: nil, pid: 1, appName: "Test", label: "Button", role: "AXButton",
                   frame: CGRect(x: x, y: y, width: 20, height: 20), rank: 0, quality: 0,
                   pageID: id, buttonDocument: "page")
        }
        let a = button(1, 0, 0), b = button(2, 100, 40), c = button(3, 25, 40)
        model.mode = .click
        model.show([a, b, c], selecting: 1)
        model.phase = .targeting
        #expect(model.neighbour(.left) == 2) // C shares B's row but lies outside A's right sector.
        model.select(0)
        controller.handle(.move(.right))
        #expect(model.current?.target.pageID == 2)
        model.show([c, a, b], selecting: 2) // A delayed refresh changed the result order.
        #expect(model.neighbour(.left) == 1)
        #expect(model.arrowPreviews[.left]?.target.pageID == 1)
        controller.handle(.move(.left))
        #expect(model.current?.target.pageID == 1)
        controller.handle(.move(.right))
        model.show([c, b], selecting: 1)
        #expect(model.neighbour(.left) == 0)
        #expect(model.arrowPreviews[.left]?.target.pageID == 3)
    }

    @MainActor @Test func aReverseMoveMustStillClearTheNewEdge() {
        let controller = Controller()
        let model = controller.model
        let frames = [CGRect(x: 0, y: 0, width: 100, height: 40), CGRect(x: 10, y: 0, width: 140, height: 40)]
        model.show(frames.map {
            Target(element: nil, window: nil, pid: 1, appName: "Test", label: "", role: "AXButton",
                   frame: $0, rank: 0, quality: 0)
        }, selecting: 0)
        model.phase = .targeting
        controller.handle(.move(.right))
        #expect(model.selected == 1)
        #expect(model.arrowPreviews[.left] == nil)
        controller.handle(.move(.left))
        #expect(model.selected == 1)
        #expect(model.edgeBump?.direction == .left)
    }

    @MainActor @Test func previewsMatchArrowLandingsAndStopAtTheEdge() {
        let controller = Controller()
        let model = controller.model
        model.mode = .click
        model.show(grid.map {
            Target(element: nil, window: nil, pid: 1, appName: "Grid", label: "", role: "AXButton",
                   frame: $0, rank: 0, quality: 0)
        }, selecting: 4)
        model.phase = .targeting
        let previews = model.arrowPreviews
        #expect(previews.count == 4)
        for direction in Nav.Direction.allCases {
            model.select(4)
            controller.handle(.move(direction))
            #expect(model.current?.id == previews[direction]?.id)
            #expect(model.arrowPreviews[direction] == nil)
        }
        model.phase = .pressing
        #expect(model.arrowPreviews.isEmpty)
    }

    @MainActor @Test func leftStaysOnTheChatRowAndUpReachesTheHigherHeader() {
        let controller = Controller()
        let model = controller.model
        func close(_ x: CGFloat, _ y: CGFloat, kind: Target.Kind = .control) -> Target {
            Target(element: nil, window: nil, pid: 1, appName: "Browser", label: "Close", role: "AXButton",
                   frame: CGRect(x: x - 6, y: y - 6, width: 12, height: 12), rank: 0, quality: 0, kind: kind)
        }
        // Two minimized chats along the bottom, one open chat with its close button above-left.
        model.show([close(323, 153), close(415, 411), close(508, 411), close(46, 7, kind: .menu)], selecting: 2)
        model.phase = .targeting
        controller.handle(.move(.right))
        #expect(model.selected == 2)
        #expect(model.edgeBump?.direction == .right)
        controller.handle(.move(.left))
        #expect(model.selected == 1)
        #expect(model.arrowPreviews[.left] == nil)
        #expect(model.arrowPreviews[.up]?.id == model.targets[0].id)
        controller.handle(.move(.left))
        #expect(model.selected == 1)
        #expect(model.edgeBump?.direction == .left)
        controller.handle(.move(.up))
        #expect(model.selected == 0)
        controller.handle(.cycle(-1))
        #expect(model.selected == 3)
    }

    @MainActor @Test func holdingReturnOrKeypadEnterDoesNotRepeatClicks() throws {
        let tap = KeyTap()
        tap.capturing = true
        var commands: [KeyCommand] = []
        tap.onCommand = { commands.append($0) }
        for key in [CGKeyCode(36), CGKeyCode(76)] {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
            event.flags = []
            #expect(tap.receive(.keyDown, event) == nil)
            event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            #expect(tap.receive(.keyDown, event) == nil)
            #expect(tap.receive(.keyUp, event) == nil)
        }
        #expect(commands == [.submit, .submit])
    }

    @MainActor @Test func tabReachesCoincidentControlsWithoutChangingArrowDirections() throws {
        let controller = Controller()
        controller.tap.capturing = true
        let model = controller.model
        let items = [grid[0], grid[0], grid[1]].map {
            Target(element: nil, window: nil, pid: 1, appName: "Test", label: "", role: "AXButton",
                   frame: $0, rank: 0, quality: 0)
        }
        model.mode = .click
        model.show(items, selecting: 0)
        model.phase = .targeting
        #expect(model.neighbour(.left) == nil)
        #expect(model.neighbour(.right) == 2)
        let tab = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: true))
        for (shift, expected) in [(false, 1), (false, 2), (false, 0), (true, 2)] {
            tab.flags = shift ? [.maskShift] : []
            #expect(controller.tap.receive(.keyDown, tab) == nil)
            #expect(controller.tap.receive(.keyUp, tab) == nil)
            #expect(model.selected == expected)
        }
    }
}

@Suite struct PaneTests {
    @Test func onlyOneViewMovingWithTheArrowCanTakeOver() {
        let sidebar = ScrollPosition(y: 0.3)
        let page = ScrollPosition(x: 10, y: 80)
        let before = [sidebar, page]
        let moved = [sidebar, ScrollPosition(x: 10, y: 120)]
        #expect(ScrollPosition.moved(.down, from: before, to: moved) == 1)
        #expect(ScrollPosition.moved(.up, from: before, to: moved) == nil)
        #expect(ScrollPosition.moved(.right, from: before, to: moved) == nil)
        #expect(ScrollPosition.moved(.down, from: before, to: before) == nil)
        #expect(ScrollPosition.moved(.down, from: before, to: [.init(y: 0.4), moved[1]]) == nil)
        #expect(ScrollPosition.moved(.up, from: before, to: [.init(), page]) == nil)

        // A view without a scrollbar exposes movement through a stable child.
        let start = ScrollPosition(anchor: CGPoint(x: 120, y: 40))
        let end = ScrollPosition(anchor: CGPoint(x: 200, y: 40))
        #expect(ScrollPosition.moved(.left, from: [start], to: [end]) == 0)
        #expect(ScrollPosition.moved(.right, from: [end], to: [start]) == 0)
    }

    @Test func takingOverAnAppArrowKeepsTheHoldAndPassesItsRelease() throws {
        let tap = KeyTap()
        tap.capturing = true
        var commands: [KeyCommand] = []
        tap.onCommand = { commands.append($0) }
        let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 125, keyDown: true))
        down.flags = [.maskShift]
        #expect(tap.receive(.keyDown, down) != nil)
        #expect(commands == [.scrolled])
        down.flags = [.maskNumericPad, .maskSecondaryFn]
        down.timestamp = 1_000_000_000
        #expect(tap.receive(.keyDown, down) != nil)
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        down.timestamp += 500_000_000
        #expect(tap.receive(.keyDown, down) != nil)
        tap.takesArrows = { true }
        down.timestamp += 500_000_000
        #expect(tap.receive(.keyDown, down) == nil)
        #expect(commands == [.scrolled, .appArrow(.down), .appArrow(.down), .move(.down, heldFor: 1)])
        #expect(tap.receive(.keyUp, down) != nil)
        #expect(tap.arrowPressedAt == nil)
    }

    @Test func heldArrowsAccelerateOnlyUntilReleasedOrReversed() throws {
        let tap = KeyTap()
        tap.capturing = true
        tap.takesArrows = { true }
        var steps: [Int32] = []
        tap.onCommand = { command in
            if case let .move(direction, heldFor) = command {
                steps.append(Controller.scrollStep(direction, heldFor: heldFor))
            }
        }
        let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 125, keyDown: true))
        down.flags = []
        down.timestamp = 1_000_000_000
        _ = tap.receive(.keyDown, down)
        let press = try #require(tap.arrowPressedAt)
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        for time: UInt64 in [1_500_000_000, 2_250_000_000, 3_000_000_000, 8_000_000_000] {
            down.timestamp = time
            _ = tap.receive(.keyDown, down)
        }
        #expect(steps == [-15, -15, -30, -45, -45])
        #expect(tap.arrowPressedAt == press)

        let up = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 126, keyDown: true))
        up.flags = []
        up.timestamp = 8_100_000_000
        _ = tap.receive(.keyDown, up)
        #expect(steps.last == 15)
        #expect(tap.arrowPressedAt != press)
        _ = tap.receive(.keyUp, up)
        #expect(tap.arrowPressedAt == nil)
        down.timestamp = 8_200_000_000 // original key still down, repeats resume
        _ = tap.receive(.keyDown, down)
        #expect(steps.last == -15)
    }

    @Test func chatColumnsAreAreasButStackedMessagesAreNot() {
        // claude.ai in Dia: the chat column and the artifact panel side by side.
        let columns = [CGRect(x: 190, y: 81, width: 788, height: 869), CGRect(x: 979, y: 126, width: 485, height: 824),
                       CGRect(x: 978, y: 81, width: 1, height: 869)]
        #expect(Panes.columns(columns) == [0, 1])
        // Messages stacked in the chat, each tall enough to look like a pane.
        let messages = [CGRect(x: 216, y: 100, width: 736, height: 220), CGRect(x: 216, y: 340, width: 736, height: 260)]
        #expect(Panes.columns(messages) == [])
    }

    @Test func wrappersAndSplitContainersGiveWayToTheirAreas() {
        // Dia's window: the page's scroll view and web area (one box twice), split into the chat
        // column and the artifact panel, whose frame sits just inside it, plus the sidebar.
        let frames = [CGRect(x: 190, y: 81, width: 1274, height: 869),  // 0 scroll view
                      CGRect(x: 190, y: 81, width: 1274, height: 869),  // 1 web page
                      CGRect(x: 190, y: 81, width: 788, height: 869),   // 2 chat column
                      CGRect(x: 979, y: 126, width: 485, height: 824),  // 3 artifact column
                      CGRect(x: 979, y: 163, width: 485, height: 787),  // 4 artifact frame
                      CGRect(x: 309, y: 45, width: 999, height: 30),    // 5 tab strip, too short
                      CGRect(x: 0, y: 271, width: 190, height: 644)]    // 6 sidebar
        #expect(Panes.pick(frames) == [6, 2, 4])
        // A page that isn't split stays one area.
        #expect(Panes.pick(Array(frames[0...1])) == [1])
    }
}

@Suite struct SwitcherGridTests {
    @Test func shiftCommandTabPicksWindowsButReversesAnOpenAppGrid() throws {
        let tap = KeyTap()
        var switches: [SwitchKey] = []
        var entries: [Model.Mode] = []
        tap.onSwitch = { switches.append($0) }
        tap.onEnter = { entries.append($0) }
        let tab = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: true))
        tab.flags = [.maskCommand, .maskShift]
        #expect(tap.receive(.keyDown, tab) != nil) // replacement disabled
        tap.takesCommandTab = true
        #expect(tap.receive(.keyDown, tab) == nil)
        tab.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        _ = tap.receive(.keyDown, tab)
        tab.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        tap.switching = .apps
        _ = tap.receive(.keyDown, tab)
        tap.switching = .off
        tab.flags = .maskCommand
        _ = tap.receive(.keyDown, tab)
        #expect(entries == [.windows])
        #expect(switches == [.step(-1), .start])
    }

    @Test func windowPickerAcceptsHeldModifiersAndWaitsForReturn() throws {
        let tap = KeyTap()
        tap.capturing = true
        tap.choosingWindow = { true }
        var commands: [KeyCommand] = []
        tap.onCommand = { commands.append($0) }
        let right = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 124, keyDown: true))
        right.flags = [.maskCommand, .maskShift]
        #expect(tap.receive(.keyDown, right) == nil)
        right.flags = []
        _ = tap.receive(.flagsChanged, right)
        #expect(commands == [.move(.right)])
        let enter = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true))
        #expect(tap.receive(.keyDown, enter) == nil)
        #expect(commands == [.move(.right), .submit])
    }

    @MainActor @Test func controlCommandArrowsFocusWindowsButLeaveThePickerAndOtherArrowsAlone() throws {
        let tap = KeyTap()
        var focus: [Nav.Direction] = []
        var commands: [KeyCommand] = []
        tap.onFocus = { focus.append($0) }
        tap.onCommand = { commands.append($0) }
        let right = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 124, keyDown: true))
        right.flags = [.maskControl, .maskCommand, .maskNumericPad, .maskSecondaryFn]
        #expect(tap.receive(.keyDown, right) == nil)
        right.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.receive(.keyDown, right) == nil) // held: taken, but focuses once
        right.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        right.flags = [.maskCommand, .maskShift]
        #expect(tap.receive(.keyDown, right) != nil) // ⌘⇧→ selects text in the app
        // Open Hawkeye steps aside; the open window picker moves its ring instead.
        right.flags = [.maskControl, .maskCommand]
        tap.capturing = true
        _ = tap.receive(.keyDown, right)
        tap.choosingWindow = { true }
        _ = tap.receive(.keyDown, right)
        #expect(focus == [.right, .right])
        #expect(commands == [.cancel, .move(.right)])
    }

    @MainActor @Test func menuShortcutTogglesOnceAndLeavesCommandCommaToTheApp() throws {
        let tap = KeyTap()
        var toggles = 0
        tap.onMenu = { toggles += 1 }
        let comma = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 43, keyDown: true))
        comma.flags = [.maskCommand]
        #expect(tap.receive(.keyDown, comma) != nil)
        #expect(tap.receive(.keyUp, comma) != nil)
        comma.flags = [.maskCommand, .maskControl]
        #expect(tap.receive(.keyDown, comma) == nil)
        comma.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(tap.receive(.keyDown, comma) == nil)
        #expect(tap.receive(.keyUp, comma) == nil)
        #expect(toggles == 1)
    }

    @MainActor @Test func holdingControlCommandPeeksUntilReleasedOrUsedForAnotherShortcut() throws {
        let tap = KeyTap()
        var peeks: [KeyTap.Peek] = []
        tap.onPeek = { peeks.append($0) }
        let flags = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 59, keyDown: true))
        flags.flags = [.maskControl, .maskCommand]
        _ = tap.receive(.flagsChanged, flags)
        _ = tap.receive(.flagsChanged, flags) // no change: no second hold
        let right = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 124, keyDown: true))
        right.flags = [.maskControl, .maskCommand]
        _ = tap.receive(.keyDown, right) // an arrow keeps the map up
        let q = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: true))
        q.flags = [.maskControl, .maskCommand]
        _ = tap.receive(.keyDown, q)
        flags.flags = [.maskControl, .maskCommand, .maskShift]
        _ = tap.receive(.flagsChanged, flags)
        #expect(peeks == [.hold, .other, .release])
    }

    @Test func arrowsWrapSidewaysAndStopAtTopAndBottom() {
        // 7 tiles in rows of 3:  0 1 2 / 3 4 5 / 6
        #expect(GridNav.move(2, count: 7, columns: 3, .right) == 3)
        #expect(GridNav.move(0, count: 7, columns: 3, .left) == 6)
        #expect(GridNav.move(6, count: 7, columns: 3, .right) == 0)
        #expect(GridNav.move(1, count: 7, columns: 3, .down) == 4)
        #expect(GridNav.move(4, count: 7, columns: 3, .down) == 4) // nothing under 4
        #expect(GridNav.move(1, count: 7, columns: 3, .up) == 1)
    }

    @Test func windowGridsStaySquareish() {
        #expect([1, 2, 3, 4, 5, 9, 12].map { GridNav.columns(count: $0, windows: true) } == [1, 2, 3, 2, 3, 3, 4])
        #expect(GridNav.columns(count: 14, windows: false) == 8)
    }
}

@Suite struct MouseTimeTests {
    @Test func eachSecondCountsOnceAndKeysCountOnlyAsActiveTime() {
        var ledger = MouseLedger()
        // A mouse moving through seconds 10 and 11 (many events each), a key in 11, then keys alone in 15.
        for second in [10, 10, 10, 11, 11] { ledger.record(mouse: true, second: second, day: "d") }
        ledger.record(mouse: false, second: 11, day: "d")
        ledger.record(mouse: false, second: 15, day: "d")
        ledger.record(mouse: false, second: 15, day: "d")
        #expect(ledger.days["d"] == InputTally(mouse: 2, active: 3)) // the idle gap adds nothing
        // A key then the mouse in the same second: the mouse still counts.
        ledger.record(mouse: false, second: 20, day: "d")
        ledger.record(mouse: true, second: 20, day: "d")
        #expect(ledger.days["d"] == InputTally(mouse: 3, active: 4))
        // A new day keeps its own count, and the totals survive saving (without the last seconds).
        ledger.record(mouse: true, second: 21, day: "e")
        let saved = try! JSONDecoder().decode(MouseLedger.self, from: JSONEncoder().encode(ledger))
        #expect(saved.days == ledger.days)
        #expect(saved.total(["d", "e", "missing"]) == InputTally(mouse: 4, active: 5))
    }

    @Test func sharesAndDurationsReadWell() {
        #expect(InputTally(mouse: 0, active: 0).share == "–")
        #expect(InputTally(mouse: 0, active: 50).share == "0%")
        #expect(InputTally(mouse: 1, active: 500).share == "<1%")
        #expect(InputTally(mouse: 6, active: 100).share == "6%")
        #expect(InputTally.duration(45) == "45 s")
        #expect(InputTally.duration(161) == "2 min 41 s")
        #expect(InputTally.duration(3_900) == "1 h 5 min")
    }
}

@Suite struct PageReaderTests {
    @Test func repeatFollowsTheSameButtonButRejectsReusedIDsAndDisabledButtons() throws {
        let geometry = PageGeometry(area: CGRect(x: 0, y: 0, width: 600, height: 400), scale: 1)
        let window = AXUIElementCreateApplication(1)
        func read(_ items: [[String: Any]]) -> PageRead {
            Pages.build(["items": items], geometry, query: nil, pid: 1, window: window, appName: "Browser", rank: 0)
        }
        var button: [String: Any] = ["role": "AXButton", "id": 1, "buttonDocument": "first",
                                     "shown": ["x": 10, "y": 20, "w": 100, "h": 40]]
        let original = try #require(read([button]).items.first)
        button["shown"] = ["x": 110, "y": 20, "w": 100, "h": 40]
        button["at"] = [0.2, 0.25]
        #expect(read([button]).button(matching: original)?.clickPoint == CGPoint(x: 130, y: 30))
        button["id"] = 2
        #expect(read([button]).button(matching: original) == nil)
        button["id"] = 1
        button["buttonDocument"] = "second"
        #expect(read([button]).button(matching: original) == nil)
        button["buttonDocument"] = nil
        #expect(read([button]).button(matching: original) == nil)
    }

    @MainActor @Test func arrowsCrossListBoundariesWithoutScrollingEvenMidwayThroughAList() throws {
        let geometry = PageGeometry(area: CGRect(x: 0, y: 0, width: 350, height: 400), scale: 1)
        let window = AXUIElementCreateApplication(1)
        let controller = Controller()
        let model = controller.model
        model.mode = .click
        model.phase = .targeting
        for offset in [80, 0] {
            let reply: [String: Any] = [
                "areas": [["id": 1, "top": offset, "max": 800, "frame": ["x": 0, "y": 80, "w": 350, "h": 320]]],
                "items": [["id": 2, "role": "AXButton", "shown": ["x": 291, "y": 91, "w": 28, "h": 28], "scroller": 1],
                          ["id": 3, "role": "AXRadioButton", "shown": ["x": 192, "y": 49, "w": 130, "h": 34]],
                          ["id": 4, "role": "AXButton", "shown": ["x": 280, "y": 11, "w": 28, "h": 28]]]
            ]
            let page = Pages.build(reply, geometry, query: nil, pid: 1, window: window, appName: "Browser", rank: 0)
            model.show(page.items, selecting: 0)
            try #require(model.arrowPreviews[.up]?.target.pageID == 3)
            controller.handle(.move(.up))
            try #require(model.current?.target.pageID == 3)
            try #require(model.arrowPreviews[.down]?.target.pageID == 2)
            controller.handle(.move(.down))
            #expect(model.current?.target.pageID == 2)
            controller.handle(.move(.down, heldFor: 1.5))
            #expect(model.edgeBump?.direction == .down)
            #expect(model.current?.target.pageID == 2)
        }
    }

    @Test func emptyOrPartialDocumentsLeaveMissingTargetsToAccessibility() {
        let geometry = PageGeometry(area: CGRect(x: 0, y: 0, width: 600, height: 400), scale: 1)
        let window = AXUIElementCreateApplication(1)
        func read(_ reply: [String: Any]) -> PageRead {
            Pages.build(reply, geometry, query: nil, pid: 1, window: window, appName: "Player", rank: 0)
        }
        let point = CGPoint(x: 40, y: 40)
        #expect(!read([:]).covers(point))
        let scrollOnly = read(["areas": [["id": 1, "frame": ["x": 0, "y": 0, "w": 600, "h": 400]]]])
        #expect(scrollOnly.covers(point, scrolling: true))
        #expect(!scrollOnly.covers(point))
        let partial = read(["partial": true, "items": [["id": 2, "shown": ["x": 10, "y": 10, "w": 80, "h": 60]]]])
        #expect(partial.covers(point))
        #expect(!partial.covers(CGPoint(x: 300, y: 200)))
        #expect(!partial.replacesAX())
    }

    @Test func desktopReaderRequiresMatchingWindowAndContentSize() {
        let outer = ["x": 200, "y": 80, "w": 1200, "h": 830]
        let window = CGRect(x: 200, y: 80, width: 1200, height: 830)
        let content = CGSize(width: 1200, height: 800)
        let page = PageGeometry.desktop(viewport: content, outer: outer, window: window)
        #expect(page?.area == CGRect(x: 200, y: 110, width: 1200, height: 800))
        #expect(PageGeometry.desktop(viewport: content, outer: outer, window: window.offsetBy(dx: 50, dy: 0)) == nil)
        #expect(PageGeometry.desktop(viewport: CGSize(width: 400, height: 100), outer: outer, window: window) == nil)
    }

    // A page in a viewport 1000×600 CSS px, zoomed to 125%: 1250×750 points on screen.
    let zoomed = CGRect(x: 300, y: 120, width: 1250, height: 750)

    @Test func thePageIsPlacedByItsURLOrShapeAndAnotherWindowsPageIsRefused() {
        let viewport = CGSize(width: 1000, height: 600)
        let sidebar = CGRect(x: 0, y: 120, width: 300, height: 750)
        let byURL = PageGeometry.match(viewport: viewport, url: "https://a.test/x#top",
                                       among: [(sidebar, "https://chat.test/"), (zoomed, "https://a.test/x")])
        #expect(byURL == PageGeometry(area: zoomed, scale: 1.25))
        #expect(byURL?.screen(["x": 100, "y": 40, "w": 80, "h": 20]) == CGRect(x: 425, y: 170, width: 100, height: 25))
        // No URL to go by: the only viewport shaped like the page.
        #expect(PageGeometry.match(viewport: viewport, url: "https://a.test/", among: [(sidebar, nil), (zoomed, nil)])?.area == zoomed)
        // The reader answered for a page of another size (another window's tab): no match.
        #expect(PageGeometry.match(viewport: CGSize(width: 800, height: 900), url: "https://a.test/x",
                                   among: [(zoomed, "https://a.test/x")]) == nil)
    }

    @Test func itemsAreasAndMatchesBecomeTargetsOnScreen() {
        let geometry = PageGeometry(area: zoomed, scale: 1.25)
        let window = AXUIElementCreateApplication(1)
        let reply: [String: Any] = [
            "holes": [["x": 0, "y": 500, "w": 200, "h": 100]],
            "areas": [["id": 2, "label": "Page", "frame": ["x": 0, "y": 0, "w": 1000, "h": 600], "page": true],
                      ["id": 9, "label": "", "left": 10, "top": 330,
                       "frame": ["x": 10, "y": 100, "w": 300, "h": 200], "aim": ["x": 160, "y": 200]]],
            "items": [["id": 5, "role": "AXLink", "label": "Feed link 1", "shown": ["x": 20, "y": 110, "w": 80, "h": 16], "scroller": 9,
                       "at": [0.8, 0.25]], // its center is covered: clicked where it shows
                      // Partly outside the viewport: only what shows is kept.
                      ["id": 6, "role": "AXButton", "label": "Edge", "shown": ["x": 980, "y": 10, "w": 40, "h": 20]]],
            "matches": [["id": 5, "role": "AXLink", "label": "Feed link 1", "text": "Feed link 1", "tier": "text",
                         "frame": ["x": 20, "y": 110, "w": 80, "h": 16]],
                        ["id": 5, "role": "AXLink", "label": "Feed link 1", "text": "feed", "tier": "icon",
                         "frame": ["x": 20, "y": 110, "w": 80, "h": 16]],
                        ["role": "AXStaticText", "label": "A long feed of text", "text": "A long feed of text", "tier": "text",
                         "frame": ["x": 400, "y": 300, "w": 30, "h": 10]]],
            "frames": ["5": ["x": 20, "y": 60, "w": 80, "h": 16], "7": NSNull()],
        ]
        let page = Pages.build(reply, geometry, query: "feed link 1", pid: 1, window: window, appName: "Browser", rank: 0)
        #expect(page.holes == [CGRect(x: 300, y: 745, width: 250, height: 125)])
        #expect(page.covers(CGPoint(x: 900, y: 500)) && !page.covers(CGPoint(x: 350, y: 800)) && !page.covers(CGPoint(x: 100, y: 500)))
        // Inner boxes first, the page last; a box keeps its aim point.
        #expect(page.areas.map(\.pageID) == [9, 2])
        #expect(page.offsets[9]?.x == 10 && page.offsets[9]?.y == 330)
        #expect(page.offsets[2]?.y == nil)
        #expect(page.areas[0].aim == CGPoint(x: 500, y: 370) && page.areas[0].kind == .scroll)
        let link = page.items[0]
        #expect(link.frame == CGRect(x: 325, y: 257.5, width: 100, height: 20) && link.element == nil && link.pageID == 5)
        #expect(link.scroller == CGRect(x: 312.5, y: 245, width: 375, height: 250))
        #expect(link.clickPoint == CGPoint(x: 405, y: 262.5))
        #expect(page.items[1].clickPoint == CGPoint(x: page.items[1].frame.midX, y: page.items[1].frame.midY))
        #expect(page.items[1].frame.maxX == zoomed.maxX)
        // One match per element, the best one; plain text has no element to follow.
        #expect(page.matches.count == 2)
        #expect(page.matches[0].quality == 3 && page.matches[0].tier == .text)
        #expect(page.matches[1].pageID == nil && page.matches[1].quality >= 1)
        #expect(page.frames[5] == CGRect(x: 325, y: 195, width: 100, height: 20))
        #expect(page.frames[7] == .some(nil))
    }
}

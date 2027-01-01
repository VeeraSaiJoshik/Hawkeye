import AppKit
import ScreenCaptureKit
import Vision

/// Finds the query in what is actually drawn on screen, using macOS's built-in text
/// recognition (Vision). This catches text the Accessibility tree doesn't expose: canvases,
/// images, terminals, and web pages that don't label their controls.
enum ScreenText {
    /// The pixels on one display, with the global point coordinates used when capturing them.
    struct Frame {
        let displayID: CGDirectDisplayID
        let bounds: CGRect
        let image: CGImage
        private let data: CFData?

        init(displayID: CGDirectDisplayID, bounds: CGRect, image: CGImage) {
            self.displayID = displayID
            self.bounds = bounds
            self.image = image
            data = image.dataProvider?.data
        }

        /// Compare the visible pixels, excluding row padding. Include the capture geometry so
        /// identical content on a moved or rescaled window can't reuse the old coordinates.
        func fingerprint(in region: CGRect) -> Int? {
            guard let data, let bytes = CFDataGetBytePtr(data), !bounds.isEmpty,
                  image.bitsPerPixel > 0, image.bitsPerPixel % 8 == 0,
                  CFDataGetLength(data) >= image.height * image.bytesPerRow else { return nil }
            let pixels = region.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
                .applying(CGAffineTransform(scaleX: CGFloat(image.width) / bounds.width,
                                            y: CGFloat(image.height) / bounds.height))
                .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard !pixels.isEmpty else { return nil }
            let stride = image.bitsPerPixel / 8
            var hash = Hasher()
            hash.combine(bounds)
            hash.combine(image.width)
            hash.combine(image.height)
            hash.combine(pixels)
            for y in Int(pixels.minY)..<Int(pixels.maxY) {
                let row = bytes + y * image.bytesPerRow + Int(pixels.minX) * stride
                hash.combine(bytes: UnsafeRawBufferPointer(start: row, count: Int(pixels.width) * stride))
            }
            return hash.finalize()
        }

        /// Vision reports normalized rectangles with a bottom-left origin. AX uses global
        /// points with a top-left origin, even on a display to the left of the primary one.
        static func rect(for box: CGRect, in bounds: CGRect) -> CGRect {
            CGRect(x: bounds.minX + box.minX * bounds.width,
                   y: bounds.minY + (1 - box.maxY) * bounds.height,
                   width: box.width * bounds.width, height: box.height * bounds.height)
        }

        /// Keep Vision's candidates so each query can ask for its own substring boxes.
        /// A failed request is distinct from a successful scan of a blank page.
        func recognize() -> [VNRecognizedText]? {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            guard !Task.isCancelled,
                  (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return nil }
            return request.results?.compactMap { $0.topCandidates(1).first }
        }
    }

    /// Recheck just the word's pixels in the original coordinate space. Changes elsewhere
    /// (a blinking cursor, for example) shouldn't prevent a click on unchanged text.
    struct Word {
        let displayID: CGDirectDisplayID
        let bounds: CGRect
        let rect: CGRect
        let fingerprint: Int

        init?(_ rect: CGRect, in frame: Frame) {
            guard let fingerprint = frame.fingerprint(in: rect) else { return nil }
            self.displayID = frame.displayID
            self.bounds = frame.bounds
            self.rect = rect
            self.fingerprint = fingerprint
        }

        func matches(_ frame: Frame) -> Bool {
            frame.displayID == displayID && frame.bounds == bounds && frame.fingerprint(in: rect) == fingerprint
        }

        func isVisible() async -> Bool {
            guard !Task.isCancelled, CGPreflightScreenCaptureAccess(),
                  let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  let display = content.displays.first(where: { $0.displayID == displayID }),
                  CGDisplayBounds(displayID).contains(bounds) else { return false }
            let mine = content.applications.filter { $0.processID == getpid() }
            guard let current = await capture(display, area: bounds, excluding: mine) else { return false }
            return matches(current)
        }
    }

    /// A nil query warms the cache without hit-testing or constructing targets. On Return
    /// capture again to detect even in-place changes (a new tab, animation or edited text).
    static func find(_ query: String?, windows: [Walker.Window], region: CGRect? = nil,
                     cache: OCRCache? = nil) async -> [Target] {
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        else { return [] }
        // Leave Hawkeye's own bubble out of the picture.
        let mine = content.applications.filter { $0.processID == getpid() }
        return await withTaskGroup(of: [Target].self) { group in
            for display in content.displays {
                let bounds = CGDisplayBounds(display.displayID)
                let area = region.map { $0.intersection(bounds) } ?? bounds
                guard !area.isNull, area.width >= 8, area.height >= 8 else { continue }
                group.addTask {
                    guard let frame = await capture(display, area: area, excluding: mine),
                          !Task.isCancelled else { return [] }
                    let lines: [VNRecognizedText]?
                    if let cache, let fingerprint = frame.fingerprint(in: area) {
                        lines = await cache.lines(on: frame.displayID, fingerprint: fingerprint) { frame.recognize() }
                    } else {
                        lines = query == nil ? nil : frame.recognize()
                    }
                    guard let query, let lines else { return [] }
                    return matches(query, in: lines, frame: frame, windows: windows)
                }
            }
            var all: [Target] = []
            for await hits in group { all += hits }
            return all
        }
    }

    /// One thumbnail of the selected control, excluding Hawkeye's own panels.
    /// Use the display containing its center and keep only the hue after sampling.
    static func selectionHue(in rect: CGRect) async -> Double? {
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: {
                  CGDisplayBounds($0.displayID).contains(CGPoint(x: rect.midX, y: rect.midY))
              }) else { return nil }
        let area = rect.intersection(CGDisplayBounds(display.displayID))
        guard area.width >= 2, area.height >= 2 else { return nil }
        let mine = content.applications.filter { $0.processID == getpid() }
        guard let sample = await capture(display, area: area, excluding: mine, maxDimension: 96),
              !Task.isCancelled else { return nil }
        return dominantHue(in: sample.image)
    }

    /// Count chromatic pixels by hue so a small colored icon can stand out
    /// against a neutral row. Weight vivid pixels above near-gray text edges.
    static func dominantHue(in image: CGImage) -> Double? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(context) {} }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var votes = [Double](repeating: 0, count: 36)
        for i in stride(from: 0, to: image.width * image.height * 4, by: 4) {
            let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
            let peak = max(r, g, b)
            let chroma = peak - min(r, g, b)
            guard chroma >= 24, peak >= 48 else { continue }
            let hue: Double
            if peak == r { hue = (g - b) / chroma }
            else if peak == g { hue = 2 + (b - r) / chroma }
            else { hue = 4 + (r - g) / chroma }
            let bin = (Int((hue * 6).rounded()) + 36) % 36
            votes[bin] += chroma * chroma
        }
        guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[best] > 0 else { return nil }
        return Double(best) / 36
    }

    /// Reads `bounds`, a part of the display in global coordinates (top-left origin).
    private static func capture(_ display: SCDisplay, area bounds: CGRect,
                                excluding mine: [SCRunningApplication], maxDimension: CGFloat? = nil) async -> Frame? {
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let config = SCStreamConfiguration()
        var scale = CGFloat(filter.pointPixelScale)
        if let maxDimension { scale = min(scale, maxDimension / max(bounds.width, bounds.height)) }
        let origin = CGDisplayBounds(display.displayID).origin
        config.sourceRect = bounds.offsetBy(dx: -origin.x, dy: -origin.y)
        config.width = max(1, Int(bounds.width * scale))
        config.height = max(1, Int(bounds.height * scale))
        config.showsCursor = false
        guard !Task.isCancelled,
              let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        else { return nil }
        return Frame(displayID: display.displayID, bounds: bounds, image: image)
    }

    /// Resolve ownership and AX hit tests against the windows at query time.
    private static func matches(_ query: String, in lines: [VNRecognizedText], frame: Frame,
                                windows: [Walker.Window]) -> [Target] {
        let front = NSWorkspace.shared.frontmostApplication
        var found: [Target] = []
        for candidate in lines {
            guard !Task.isCancelled else { return [] }
            let line = candidate.string
            for hit in Match.occurrences(of: query, in: line) {
                guard let box = (try? candidate.boundingBox(for: hit.range))??.boundingBox else { continue }
                let rect = Frame.rect(for: box, in: frame.bounds)
                let center = CGPoint(x: rect.midX, y: rect.midY)
                // The frontmost window under the text is the one showing it.
                let owner = windows.filter { $0.frame.contains(center) }.min { $0.cgIndex < $1.cgIndex }
                let name = owner?.appName ?? front?.localizedName ?? "Screen"
                let text = line.trimmingCharacters(in: .whitespaces)
                // Text on a button, link or row becomes that control, so it is pressed (not just
                // clicked) and the arrow keys can move on from it.
                if found.count < 40, let control = control(at: center, word: rect) {
                    found.append(Target(element: control.element, window: owner?.element,
                                        pid: owner?.pid ?? control.pid, appName: name, label: text,
                                        role: control.role, frame: control.frame, rank: owner?.rank ?? 1_000_000,
                                        quality: hit.quality, kind: .control, tier: .text))
                    continue
                }
                guard let word = Word(rect, in: frame) else { continue }
                found.append(Target(element: nil, window: owner?.element,
                                    pid: owner?.pid ?? front?.processIdentifier ?? 0, appName: name,
                                    label: text, role: "Text",
                                    frame: rect.insetBy(dx: -3, dy: -2), rank: owner?.rank ?? 1_000_000,
                                    quality: hit.quality, kind: .text, tier: .text,
                                    detail: "Text on screen · \(name)", word: word))
            }
        }
        return found
    }

    private static let stopRoles: Set<String> = ["AXWindow", "AXApplication", "AXWebArea", "AXScrollArea",
                                                 "AXTable", "AXOutline", "AXList", "AXSplitGroup"]

    /// The control drawn under a word: the element there, or the nearest pressable ancestor that
    /// still hugs the word (one line tall, not a whole panel).
    private static func control(at point: CGPoint, word: CGRect) -> (element: AXUIElement, role: String, frame: CGRect, pid: pid_t)? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              var node = hit else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(node, &pid)
        guard pid != getpid() else { return nil }
        for _ in 0..<6 {
            let role = Walker.attribute(node, "AXRole") as? String ?? ""
            if stopRoles.contains(role) { return nil }
            guard let frame = Walker.frame(node) else { return nil }
            // Some apps (Dia's sidebar, for one) answer a hit test with a neighbouring element.
            // Only a control actually drawn around the word counts.
            guard frame.insetBy(dx: -4, dy: -4).contains(point) else {
                guard let parent = Walker.element(Walker.attribute(node, "AXParent")) else { return nil }
                node = parent
                continue
            }
            let tight = frame.height <= max(word.height * 3, 64) && frame.width <= 700
            if !tight { return nil }
            var names: CFArray?
            let pressable = AXUIElementCopyActionNames(node, &names) == .success
                && (names as? [String] ?? []).contains("AXPress")
            if Walker.controlRoles.contains(role) || Walker.rowRoles.contains(role) || pressable && role != "AXStaticText" {
                return (node, role.isEmpty ? "AXGroup" : role, frame, pid)
            }
            guard let parent = Walker.element(Walker.attribute(node, "AXParent")) else { return nil }
            node = parent
        }
        return nil
    }
}

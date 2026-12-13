import AppKit
import ScreenCaptureKit
import Vision

/// Finds the query in what is actually drawn on screen, using macOS's built-in text
/// recognition (Vision). This catches text the Accessibility tree doesn't expose: canvases,
/// images, terminals, and web pages that don't label their controls.
enum ScreenText {
    static func find(_ query: String, windows: [Walker.Window]) async -> [Target] {
        guard CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        else { return [] }
        // Leave Hawkeye's own bubble out of the picture.
        let mine = content.applications.filter { $0.processID == getpid() }
        return await withTaskGroup(of: [Target].self) { group in
            for display in content.displays {
                group.addTask { await scan(display, excluding: mine, query: query, windows: windows) }
            }
            var all: [Target] = []
            for await hits in group { all += hits }
            return all
        }
    }

    private static func scan(_ display: SCDisplay, excluding mine: [SCRunningApplication], query: String,
                             windows: [Walker.Window]) async -> [Target] {
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(CGFloat(display.width) * scale)
        config.height = Int(CGFloat(display.height) * scale)
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        else { return [] }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }

        let bounds = CGDisplayBounds(display.displayID) // global, top-left origin
        let front = NSWorkspace.shared.frontmostApplication
        var found: [Target] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let line = candidate.string
            for hit in Match.occurrences(of: query, in: line) {
                guard let box = (try? candidate.boundingBox(for: hit.range))??.boundingBox else { continue }
                // Vision boxes are normalized with a bottom-left origin.
                let rect = CGRect(x: bounds.minX + box.minX * bounds.width,
                                  y: bounds.minY + (1 - box.maxY) * bounds.height,
                                  width: box.width * bounds.width, height: box.height * bounds.height)
                let center = CGPoint(x: rect.midX, y: rect.midY)
                // The frontmost window under the text is the one showing it.
                let owner = windows.filter { $0.frame.contains(center) }.min { $0.cgIndex < $1.cgIndex }
                let name = owner?.appName ?? front?.localizedName ?? "Screen"
                found.append(Target(element: nil, window: owner?.element,
                                    pid: owner?.pid ?? front?.processIdentifier ?? 0, appName: name,
                                    label: line.trimmingCharacters(in: .whitespaces), role: "Text",
                                    frame: rect.insetBy(dx: -3, dy: -2), rank: owner?.rank ?? 1_000_000,
                                    quality: hit.quality, kind: .text, detail: "Text on screen · \(name)"))
            }
        }
        return found
    }
}

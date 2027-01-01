import Foundation

/// The same read-only page operations as the extension, on a private app pipe.
/// Only a PID launched by Hawkeye can have an entry, and it expires on exit.
final class DesktopReader {
    typealias Object = [String: Any]
    private static let registry = NSLock()
    private static var readers: [pid_t: DesktopReader] = [:]

    static func reader(for pid: pid_t) -> DesktopReader? { registry.withLock { readers[pid] } }
    func register() { Self.registry.withLock { Self.readers[pipe.pid] = self } }
    func unregister() {
        Self.registry.withLock {
            if Self.readers[pipe.pid] === self { Self.readers[pipe.pid] = nil }
        }
    }

    private static let script: String? = {
        var url = Bundle.main.url(forResource: "page", withExtension: "js")
        #if DEBUG
        if url == nil {
            url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Extension/page.js")
        }
        #endif
        guard let url, let source = try? String(contentsOf: url, encoding: .utf8),
              let start = source.range(of: "export function read(") else { return nil }
        // Queries and IDs are passed as data. Only the bundled function runs, in a separate world.
        return """
        function (op, args) {
            if (document.visibilityState !== 'visible' || !document.documentElement) return null;
            if (!document.hasFocus()) return null;
            function read(\(source[start.upperBound...])
            const result = read(op, args);
            result.outer = {x: screenX, y: screenY, w: outerWidth, h: outerHeight};
            return result;
        }
        """
    }()

    let pipe: AppPipe
    /// Delivered on the main queue after a snapshot maps to visible controls.
    var onControls: (() -> Void)?
    private let lock = NSLock()
    private var sessions: [String: String] = [:]

    init(pipe: AppPipe) { self.pipe = pipe }

    func request(_ body: Object, timeout: TimeInterval) -> Object? {
        let end = ProcessInfo.processInfo.systemUptime + timeout
        guard let op = body["op"] as? String, ["snapshot", "find", "frames"].contains(op),
              let script = Self.script, lock.lock(before: Date().addingTimeInterval(timeout)) else { return nil }
        defer { lock.unlock() }
        guard let targets = pipe.call("Target.getTargets", until: end)?["targetInfos"] as? [Object] else { return nil }
        let ids = targets.compactMap { $0["type"] as? String == "page" ? $0["targetId"] as? String : nil }
        sessions = sessions.filter { ids.contains($0.key) }
        for id in ids {
            if sessions[id] == nil {
                sessions[id] = pipe.call("Target.attachToTarget", ["targetId": id, "flatten": true],
                                         until: end)?["sessionId"] as? String
            }
            guard let session = sessions[id] else { continue }
            guard let tree = pipe.call("Page.getFrameTree", session: session, until: end)?["frameTree"] as? Object,
                  let frame = tree["frame"] as? Object, let frameID = frame["id"] as? String else {
                sessions[id] = nil
                continue
            }
            let world: Object = ["frameId": frameID, "worldName": "Hawkeye Page Reader"]
            guard let context = pipe.call("Page.createIsolatedWorld", world, session: session, until: end)?["executionContextId"] as? Int else { continue }
            let params: Object = ["executionContextId": context, "functionDeclaration": script,
                                  "arguments": [["value": op], ["value": body]] as [Object],
                                  "returnByValue": true, "silent": true]
            let result = pipe.call("Runtime.callFunctionOn", params, session: session, until: end)?["result"] as? Object
            if let value = result?["value"] as? Object { return value }
        }
        return nil
    }
}

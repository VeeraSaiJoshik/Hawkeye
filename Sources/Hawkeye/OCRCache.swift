import CoreGraphics
import Vision

/// One set of Vision candidates per display for the current search session. Store the
/// task itself so Return can join recognition that started while the user was typing.
/// The task releases its screenshot when it finishes. No AX elements are cached here.
actor OCRCache {
    private struct Entry {
        let fingerprint: Int
        let task: Task<[VNRecognizedText]?, Never>
    }

    private var entries: [CGDirectDisplayID: Entry] = [:]

    func lines(on display: CGDirectDisplayID, fingerprint: Int,
               recognize: @escaping @Sendable () -> [VNRecognizedText]?) async -> [VNRecognizedText]? {
        guard !Task.isCancelled else { return nil }
        if let entry = entries[display], entry.fingerprint == fingerprint {
            return await entry.task.value
        }
        let task = Task.detached(priority: .userInitiated) { recognize() }
        entries[display] = Entry(fingerprint: fingerprint, task: task)
        let result = await task.value
        // Don't cache a failed Vision request or evict a newer capture that replaced this one.
        if result == nil, entries[display]?.task == task { entries[display] = nil }
        return result
    }
}

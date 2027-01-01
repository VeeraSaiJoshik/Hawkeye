import Foundation
import Darwin

/// A private pair of inherited pipes for one app launched from the menu.
/// No network listener, process search or connection to an existing debugger.
final class AppPipe {
    let pid: pid_t
    private let input: FileHandle
    private let output: FileHandle
    private var pending = Data()
    private var nextID = 0
    private let lock = NSLock()
    private var closed = false

    init(executable: URL, arguments: [String]) throws {
        let commands = Pipe(), replies = Pipe()
        input = commands.fileHandleForWriting
        output = replies.fileHandleForReading
        // Move the sources above Chromium's descriptors so dup2 never clobbers the other source.
        let readFD = fcntl(commands.fileHandleForReading.fileDescriptor, F_DUPFD_CLOEXEC, 5)
        let writeFD = fcntl(replies.fileHandleForWriting.fileDescriptor, F_DUPFD_CLOEXEC, 5)
        defer { if readFD >= 0 { close(readFD) }; if writeFD >= 0 { close(writeFD) } }
        guard readFD >= 0, writeFD >= 0 else { throw POSIXError(.EMFILE) }
        var actions: posix_spawn_file_actions_t?
        var attrs: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0, posix_spawnattr_init(&attrs) == 0 else {
            throw POSIXError(.ENOMEM)
        }
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attrs) }
        guard posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, 1, 2) == 0,
              posix_spawn_file_actions_adddup2(&actions, readFD, 3) == 0,
              posix_spawn_file_actions_adddup2(&actions, writeFD, 4) == 0 else { throw POSIXError(.EINVAL) }
        var args = ([executable.path, "--remote-debugging-pipe", "--force-renderer-accessibility=complete"] + arguments)
            .map { strdup($0) } + [nil]
        defer { args.forEach { free($0) } }
        var child: pid_t = 0
        let error = posix_spawn(&child, executable.path, &actions, &attrs, &args, environ)
        guard error == 0 else { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
        pid = child
        try? commands.fileHandleForReading.close()
        try? replies.fileHandleForWriting.close()
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        _ = fcntl(input.fileDescriptor, F_SETFL, O_NONBLOCK)
    }

    /// Chromium/Electron can quit when their command pipe closes. A passive helper
    /// keeps the write end open if Hawkeye quits or updates before the app does.
    func preserveApp() throws {
        let keeper = Process()
        keeper.executableURL = Bundle.main.executableURL
        keeper.arguments = ["--hold-app-pipe", String(pid)]
        keeper.standardInput = output
        keeper.standardOutput = input
        keeper.standardError = FileHandle.nullDevice
        try keeper.run()
    }

    static func hold(until pid: pid_t) -> Never {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { exit(0) }
        source.resume()
        if kill(pid, 0) != 0 { exit(0) }
        let parent = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .global())
        parent.setEventHandler {
            // Only drain output once the real reader is gone.
            while !FileHandle.standardInput.availableData.isEmpty {}
            exit(0)
        }
        parent.resume()
        withExtendedLifetime((source, parent)) { dispatchMain() }
    }

    /// Serialized, bounded request/response. Chromium separates JSON messages with NUL.
    /// Unsolicited events and late replies to timed-out requests are discarded.
    func call(_ method: String, _ params: [String: Any] = [:], session: String? = nil,
              until deadline: TimeInterval) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return nil }
        nextID += 1
        var body: [String: Any] = ["id": nextID, "method": method, "params": params]
        if let session { body["sessionId"] = session }
        guard var bytes = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        bytes.append(0)
        func ready(_ fd: Int32, _ events: Int32) -> Bool {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return false }
            var item = pollfd(fd: fd, events: Int16(events), revents: 0)
            guard poll(&item, 1, Int32(remaining * 1000)) > 0 else { return false }
            if item.revents & Int16(events) != 0 { return true }
            closed = true
            return false
        }
        var sent = 0
        while sent < bytes.count {
            guard ready(input.fileDescriptor, POLLOUT) else {
                if sent > 0 { closed = true }
                return nil
            }
            let count = bytes.withUnsafeBytes { write(input.fileDescriptor, $0.baseAddress! + sent, bytes.count - sent) }
            if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard count > 0 else { closed = true; return nil }
            sent += count
        }
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let end = pending.firstIndex(of: 0) {
                let frame = pending.prefix(upTo: end)
                pending.removeSubrange(...end)
                guard let reply = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
                      reply["id"] as? Int == nextID else { continue }
                return reply["result"] as? [String: Any]
            }
            guard pending.count < 8 << 20 else { closed = true; return nil }
            guard ready(output.fileDescriptor, POLLIN) else { return nil }
            let chunk = output.availableData
            guard !chunk.isEmpty else { closed = true; return nil }
            pending.append(chunk)
        }
        return nil
    }
}

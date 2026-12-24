import Foundation
import Darwin

/// The link to the Hawkeye Page Reader extension in Chromium browsers (Dia, Chrome).
///
/// The browser starts Hawkeye's own binary as its native messaging host ("helper"): messages
/// arrive on stdin and leave on stdout, each a 4-byte length (native byte order) and JSON. The
/// helper listens on a Unix socket named after the browser's process, which is the process that
/// owns its windows, so Hawkeye knows which browser a window's page reader is in. Hawkeye (the app,
/// or a command such as `--dom`) connects, sends a request with an `id`, and the helper hands the
/// answer with that `id` back to whoever asked. Sockets use the same framing as native messaging.
enum PageLink {
    static let hostName = "local.hawkeye.page"
    static let extensionID = "janmmocoagebllgpfinbihecnjjpbeke"

    static var directory: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Hawkeye/pages").path
    }

    static func socketPath(for browser: pid_t) -> String { "\(directory)/\(browser).sock" }

    /// Whether a page reader is connected for this app's process.
    static func available(for pid: pid_t) -> Bool { FileManager.default.fileExists(atPath: socketPath(for: pid)) }

    // MARK: Asking a page

    /// Sends a request to the page reader in the browser with this process and waits for its
    /// answer. Nil when there is no reader, or no answer in time.
    static func request(_ browser: pid_t, _ body: [String: Any], timeout: TimeInterval) -> [String: Any]? {
        let path = socketPath(for: browser)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        guard withAddress(path, { connect(fd, $0, $1) }) == 0 else { return nil }
        var limit = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        let id = UUID().uuidString
        var body = body
        body["id"] = id
        guard let data = try? JSONSerialization.data(withJSONObject: body), writeFrame(fd, data) else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, let frame = readFrame(fd) {
            if let reply = try? JSONSerialization.jsonObject(with: frame) as? [String: Any], reply["id"] as? String == id {
                return reply
            }
        }
        return nil
    }

    // MARK: The helper

    /// Runs as the browser's native messaging host until the browser closes the connection.
    /// Started with the extension's origin as the first argument; never returns.
    static func serve() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let browser = getppid()
        mkdir(directory, 0o700)
        let path = socketPath(for: browser)
        unlink(path)
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        guard server >= 0, withAddress(path, { bind(server, $0, $1) }) == 0, listen(server, 8) == 0 else {
            FileHandle.standardError.write("Hawkeye page helper: can't listen at \(path)\n".data(using: .utf8)!)
            exit(1)
        }
        chmod(path, 0o600)

        // Guards stdout and `waiting`, and closing clients, so an answer never goes to a socket
        // that was closed and reused meanwhile.
        let lock = NSLock()
        var waiting: [String: Int32] = [:]

        // Answers from the extension go back to whoever asked.
        Thread.detachNewThread {
            while let frame = readFrame(STDIN_FILENO) {
                guard let id = (try? JSONSerialization.jsonObject(with: frame) as? [String: Any])?["id"] as? String else { continue }
                lock.lock()
                if let client = waiting.removeValue(forKey: id) { _ = writeFrame(client, frame) }
                lock.unlock()
            }
            // The browser closed the connection (it quit, or the extension was turned off).
            unlink(path)
            exit(0)
        }

        while true {
            let client = accept(server, nil, nil)
            guard client >= 0 else { continue }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); continue }
            var limit = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            var noSignal: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread {
                while let frame = readFrame(client) {
                    guard let id = (try? JSONSerialization.jsonObject(with: frame) as? [String: Any])?["id"] as? String else { break }
                    lock.lock()
                    waiting[id] = client
                    let sent = writeFrame(STDOUT_FILENO, frame)
                    lock.unlock()
                    if !sent { unlink(path); exit(0) }
                }
                lock.lock()
                waiting = waiting.filter { $0.value != client }
                close(client)
                lock.unlock()
            }
        }
    }

    // MARK: Framing

    static func readFrame(_ fd: Int32) -> Data? {
        guard let header = readExactly(fd, 4) else { return nil }
        let length = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        guard length <= 64 << 20 else { return nil }
        return length == 0 ? Data() : readExactly(fd, Int(length))
    }

    static func writeFrame(_ fd: Int32, _ data: Data) -> Bool {
        var length = UInt32(data.count)
        let header = Data(bytes: &length, count: 4)
        return writeAll(fd, header + data)
    }

    private static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var got = 0
        while got < count {
            let n = data.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, count - got) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return nil }
            got += n
        }
        return data
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes { write(fd, $0.baseAddress! + sent, data.count - sent) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return false }
            sent += n
        }
        return true
    }

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}

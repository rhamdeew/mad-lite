#if os(macOS)
import Darwin
import Foundation
import VazCore

/// TCP connection to a Wi-Fi ELM327. The Mac has to be joined to the adapter's own network.
public actor TCPELMLink: ELMLink {
    private var fd: Int32

    /// Blocks up to `timeout`: call off the main actor.
    public init(host: String, port: Int, timeout: Duration = .seconds(4)) throws {
        fd = try Self.connect(host: host, port: port, timeout: timeout)
    }

    deinit {
        if fd >= 0 { Darwin.close(fd) }
    }

    private static func failure(_ host: String, _ port: Int, _ reason: String) -> ELMError {
        .adapter("нет соединения с \(host):\(port) (\(reason)). Mac подключён к сети Wi-Fi адаптера?")
    }

    private static func connect(host: String, port: Int, timeout: Duration) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        let resolved = getaddrinfo(host, String(port), &hints, &list)
        guard resolved == 0, let address = list else {
            throw failure(host, port, String(cString: gai_strerror(resolved)))
        }
        defer { freeaddrinfo(list) }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure(host, port, String(cString: strerror(errno))) }
        do {
            var on: Int32 = 1
            let size = socklen_t(MemoryLayout<Int32>.size)
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, size) // a dropped adapter must not kill the app
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, size) // commands are a few bytes each
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            if Darwin.connect(fd, address.pointee.ai_addr, address.pointee.ai_addrlen) != 0 {
                guard errno == EINPROGRESS else { throw failure(host, port, String(cString: strerror(errno))) }
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ms = Int32(timeout.components.seconds * 1000)
                guard poll(&p, 1, ms) > 0 else { throw failure(host, port, "адаптер не отвечает") }
                var problem: Int32 = 0
                var length = size
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &problem, &length)
                guard problem == 0 else { throw failure(host, port, String(cString: strerror(problem))) }
            }
            return fd
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    public func close() {
        guard fd >= 0 else { return }
        Darwin.close(fd)
        fd = -1
    }

    private static let dropped = ELMError.adapter("соединение Wi-Fi разорвано")

    public func write(_ bytes: [UInt8]) async throws {
        guard fd >= 0 else { throw Self.dropped }
        var offset = 0
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                guard errno == EAGAIN else { throw Self.dropped }
                try await Task.sleep(for: .milliseconds(1))
                continue
            }
            offset += n
        }
    }

    public func read(count: Int, timeout: Duration) async throws -> [UInt8] {
        var result: [UInt8] = []
        let deadline = ContinuousClock.now + timeout
        var buffer = [UInt8](repeating: 0, count: 256)
        while result.count < count {
            guard fd >= 0 else { throw Self.dropped }
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { throw KLineError.timeout(expected: count, received: result.count) }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ms = Int32(min(remaining.components.seconds * 1000 + remaining.components.attoseconds / 1_000_000_000_000_000, 50))
            if poll(&p, 1, max(ms, 1)) > 0 {
                let want = min(buffer.count, count - result.count)
                let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, want) }
                if n == 0 || (n < 0 && errno != EAGAIN) { throw Self.dropped }
                if n > 0 { result += buffer[0..<n] }
            }
            try Task.checkCancellation()
        }
        return result
    }

    public func flush() async throws {
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 256)
        while buffer.withUnsafeMutableBytes({ Darwin.read(fd, $0.baseAddress, 256) }) > 0 {}
    }
}
#endif

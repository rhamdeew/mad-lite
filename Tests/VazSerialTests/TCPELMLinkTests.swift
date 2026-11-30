import Darwin
import Foundation
import Testing
import VazCore
@testable import VazSerial

/// A one-client-at-a-time ELM327 on a real loopback socket.
private final class LoopbackAdapter: @unchecked Sendable {
    private let listener: Int32
    let port: Int

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard bind(fd, raw, size) == 0, listen(fd, 1) == 0,
                      getsockname(fd, raw, &size) == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
            }
        }
        listener = fd
        port = Int(UInt16(bigEndian: address.sin_port))
        Thread.detachNewThread { [self] in serve() }
    }

    /// A port nothing listens on: bound to get a number, then released.
    static func unusedPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard bind(fd, raw, size) == 0, getsockname(fd, raw, &size) == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
            }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private func serve() {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            var line: [UInt8] = []
            var byte: UInt8 = 0
            while read(client, &byte, 1) == 1 {
                guard byte == 13 else { line.append(byte); continue }
                let text = String(decoding: line, as: UTF8.self) == "ATZ" ? "ELM327 v2.1" : "12.1V"
                let answer = Array((text + "\r\r>").utf8)
                _ = write(client, answer, answer.count)
                line = []
            }
            close(client)
        }
    }
}

@Suite struct TCPELMLinkTests {
    @Test func probeOverARealSocketAndReconnect() async throws {
        let adapter = try LoopbackAdapter()
        // The second round only works if the first connection was really released.
        for _ in 0..<2 {
            let link = try TCPELMLink(host: "127.0.0.1", port: adapter.port)
            let line = ELM327Transport(link: link)
            let probe = try await line.probe()
            #expect(probe.version == "ELM327 v2.1")
            #expect(probe.voltage == "12.1V")
            await line.close()
        }
    }

    @Test func refusedConnectionExplainsWhatToCheck() throws {
        let port = try LoopbackAdapter.unusedPort()
        #expect(throws: ELMError.self) { try TCPELMLink(host: "127.0.0.1", port: port, timeout: .seconds(1)) }
    }

    @Test func sourceStringsRoundTrip() {
        for endpoint in [ELMEndpoint.serial(path: "/dev/cu.OBDII"), .tcp(host: "192.168.0.10", port: 35000)] {
            #expect(ELMEndpoint(source: endpoint.source) == endpoint)
        }
        #expect(ELMEndpoint(wifiAddress: " 192.168.0.74:23 ") == .tcp(host: "192.168.0.74", port: 23))
        #expect(ELMEndpoint(wifiAddress: "10.0.0.1") == .tcp(host: "10.0.0.1", port: 35000))
        #expect(ELMEndpoint(source: "emulator") == nil)
        #expect(ELMEndpoint(source: "/dev/cu.usbserial-1") == nil)
    }
}

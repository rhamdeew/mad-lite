import Darwin
import Testing
import VazCore
@testable import VazSerial

@Suite struct SerialELMLinkTests {
    @Test func opensVirtualSerialPortAtELMRate() async throws {
        var master: Int32 = -1
        var slave: Int32 = -1
        try #require(openpty(&master, &slave, nil, nil, nil) == 0)
        defer { Darwin.close(master); Darwin.close(slave) }
        let path = String(cString: try #require(ttyname(slave)))
        let serial = try SerialKLineTransport(path: path, baud: 38400)
        let link: any ELMLink = serial
        do {
            // On macOS a PTY's tcdrain waits for its master to consume the output.
            let readerFD = master
            let reader = Task.detached {
                var pollState = pollfd(fd: readerFD, events: Int16(POLLIN), revents: 0)
                guard poll(&pollState, 1, 1000) > 0 else { return [UInt8]() }
                var request = [UInt8](repeating: 0, count: 4)
                let count = request.withUnsafeMutableBytes { Darwin.read(readerFD, $0.baseAddress, $0.count) }
                return Array(request.prefix(max(count, 0)))
            }
            try await link.write([0x41, 0x54, 0x5A, 0x0D])
            #expect(await reader.value == [0x41, 0x54, 0x5A, 0x0D])
            let reply: [UInt8] = [0x4F, 0x4B, 0x0D, 0x3E]
            #expect(Darwin.write(master, reply, reply.count) == reply.count)
            #expect(try await link.read(count: reply.count, timeout: .seconds(1)) == reply)
        } catch {
            await link.close()
            throw error
        }
        await link.close()
    }

    /// poll() reports a dead port as ready forever: the read used to spin until its deadline and
    /// then blame the ECU for not answering.
    @Test func hangupIsReportedAtOnceAsALostPort() async throws {
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        _ = fcntl(pair[0], F_SETFL, O_NONBLOCK)
        var on: Int32 = 1 // sockets only: writing to a gone serial port is an error, not a signal
        setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let serial = SerialKLineTransport(path: "test", ownedDescriptor: pair[0])
        Darwin.close(pair[1])
        await #expect(throws: SerialKLineTransport.OpenError.self) {
            try await serial.read(count: 1, timeout: .seconds(600))
        }
        // The adapter layer keeps the cause instead of «адаптер не ответил».
        await #expect(throws: SerialKLineTransport.OpenError.self) {
            try await ELM327Transport(link: serial).probe()
        }
    }

    @Test func closeReleasesTheDescriptorWhileTheTransportIsRetained() async throws {
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { Darwin.close(pair[1]) }
        let serial = SerialKLineTransport(path: "test", ownedDescriptor: pair[0])
        let link: any ELMLink = serial
        await link.close()
        var byte: UInt8 = 0
        #expect(recv(pair[1], &byte, 1, MSG_DONTWAIT) == 0)
        await #expect(throws: KLineError.notConnected) { try await serial.write([0x41]) }
        await #expect(throws: KLineError.notConnected) { try await serial.read(count: 1, timeout: .milliseconds(10)) }
        await #expect(throws: KLineError.notConnected) { try await serial.fastInit() }
        // Closing an already closed link is harmless.
        await link.close()
    }
}

import Foundation
import Testing
import VazCore
@testable import VazEmu

/// An ELM327 model in front of real firmware: frames are built as the data sheet says
/// (length goes into the `81` header byte, `AT FI` keeps the init answer to itself).
private actor SimulatedELM: ELMLink {
    private let line: EmulatorTransport
    private var out: [UInt8] = []

    init(line: EmulatorTransport) { self.line = line }

    func write(_ bytes: [UInt8]) async throws {
        let command = String(decoding: bytes.dropLast(), as: UTF8.self)
        out += Array((try await answer(command) + "\r\r>").utf8)
    }

    private func answer(_ command: String) async throws -> String {
        if command == "ATZ" { return "ELM327 v1.5" }
        if command == "ATFI" {
            try await line.fastInit()
            _ = try await exchange([0x81])
            return "BUS INIT: OK"
        }
        if command.hasPrefix("AT") { return "OK" }
        // The odd last digit is the response count.
        let digits = command.count.isMultiple(of: 2) ? command : String(command.dropLast())
        let data = stride(from: 0, to: digits.count, by: 2).map { i -> UInt8 in
            let start = digits.index(digits.startIndex, offsetBy: i)
            return UInt8(digits[start..<digits.index(start, offsetBy: 2)], radix: 16)!
        }
        return try await exchange(data).map { String(format: "%02X", $0) }.joined()
    }

    private func exchange(_ data: [UInt8]) async throws -> [UInt8] {
        var frame: [UInt8] = [0x80 | UInt8(data.count), 0x10, 0xF1] + data
        frame.append(KWPFrame.checksum(frame))
        try await line.write(frame)
        var bytes = try await line.read(count: 1, timeout: .milliseconds(500))
        while true {
            if let total = try KWPFrame.totalLength(prefix: bytes) {
                if bytes.count < total { bytes += try await line.read(count: total - bytes.count, timeout: .milliseconds(500)) }
                return bytes
            }
            bytes += try await line.read(count: 1, timeout: .milliseconds(500))
        }
    }

    func read(count: Int, timeout: Duration) async throws -> [UInt8] {
        guard out.count >= count else { throw KLineError.timeout(expected: count, received: out.count) }
        defer { out.removeFirst(count) }
        return Array(out.prefix(count))
    }

    func flush() async throws {}
}

@Suite(.serialized) struct ELM327EmulatorTests {
    private func session(_ path: String) async throws -> KWPClient {
        let line = EmulatorTransport(rom: Array(try Data(contentsOf: firmwareDir.appendingPathComponent(path))))
        try await line.boot()
        let client = KWPClient(transport: ELM327Transport(link: SimulatedELM(line: line)))
        try await client.connect()
        return client
    }

    @Test func stockFirmwareThroughTheAdapter() async throws {
        let client = try await session("j5/j5v05l19/J5V05L19.BIN")
        let live = try await client.readLiveData()
        #expect(live.coolantTemp > -40)
        _ = try await client.readDTCs()
        #expect(try await client.detectExtendedRecord() == nil)
        #expect(await client.truncatedRecords.isEmpty)
    }

    @Test(.enabled(if: hasFirmware("j5ls/J5LS_N35.BIN"))) func extendedRecordThroughTheAdapter() async throws {
        let client = try await session("j5ls/J5LS_N35.BIN")
        let id = try #require(try await client.detectExtendedRecord())
        _ = try await client.readExtended(record: id)
    }
}

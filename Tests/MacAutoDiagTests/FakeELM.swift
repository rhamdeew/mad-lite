import Foundation
import VazCore

/// An ELM327 with an ECU behind it: answers AT commands and hex requests, and refuses
/// everything once closed, as a dropped Bluetooth or Wi-Fi connection does.
actor FakeELM: ELMLink {
    private var out: [UInt8] = []
    private(set) var commands: [String] = []
    private(set) var closed = false

    func write(_ bytes: [UInt8]) async throws {
        guard !closed else { throw KLineError.notConnected }
        let line = String(decoding: bytes.dropLast(), as: UTF8.self)
        commands.append(line)
        out += Array((answer(line) + "\r\r>").utf8)
    }

    func read(count: Int, timeout: Duration) async throws -> [UInt8] {
        guard !closed, out.count >= count else { throw KLineError.timeout(expected: count, received: out.count) }
        defer { out.removeFirst(count) }
        return Array(out.prefix(count))
    }

    func flush() async throws {}

    func close() async { closed = true }

    private func answer(_ line: String) -> String {
        if line == "ATZ" { return "ELM327 v1.5" }
        if line == "ATFI" { return "BUS INIT: OK" }
        return line.hasPrefix("AT") ? "OK" : Self.ecuAnswer(line)
    }

    /// The ECU's frame for a hex request, as the adapter prints it.
    static func ecuAnswer(_ line: String) -> String {
        // `ELM327Transport` adds the expected number of answers as one more digit.
        let digits = Array(line.dropLast())
        let data = stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...($0 + 1)]), radix: 16)! }
        let reply: [UInt8] = switch data[0] {
        case 0x21: data[1] == 0x01 ? [0x61, 0x01] + Array(repeating: 0, count: 60) : [0x7F, 0x21, 0x12]
        case 0x18: [0x58, 0x00]
        default: [data[0] | 0x40] + data.dropFirst()
        }
        let frame = (try? KWPFrame.encode(KWPMessage(target: 0xF1, source: 0x10, data: reply))) ?? []
        return frame.map { String(format: "%02X", $0) }.joined()
    }
}

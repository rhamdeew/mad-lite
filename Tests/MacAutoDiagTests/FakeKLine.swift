import Foundation
import VazCore

/// A half-duplex K-line with an ECU on it. Like the serial transport, `read` holds the actor
/// while it waits; the ECU answers 30 ms after a request, 1 ms per byte.
actor FakeKLine: KLineTransport {
    nonisolated var echoesWrites: Bool { false }

    private var answer: [UInt8] = []
    private var answerStart = Date.distantFuture
    private var delivered = 0
    private var received: [UInt8] = []
    private var rejected: [UInt8: UInt8] = [:]
    /// Lets a test make every read fail, as a transport does when the ECU falls silent.
    private var silent = false
    private var stalled = false

    /// Requests written while the previous answer was still on the line.
    private(set) var collisions = 0
    private(set) var requests: [[UInt8]] = []

    func reject(service: UInt8, code: UInt8) { rejected[service] = code }
    func goSilent() { silent = true }
    /// Reads hang from now on, until `goSilent` makes them fail.
    func stall() { stalled = true }
    private(set) var stalledReads = 0
    func count(service: UInt8) -> Int { requests.filter { $0.first == service }.count }

    func fastInit() async throws {}

    func flush() async throws {
        pump()
        received = []
    }

    func write(_ bytes: [UInt8]) async throws {
        pump()
        if delivered < answer.count { collisions += 1 }
        let data = try KWPFrame.decode(bytes).data
        requests.append(data)
        answer = try KWPFrame.encode(KWPMessage(target: 0xF1, source: 0x10, data: reply(to: data)))
        delivered = 0
        answerStart = Date().addingTimeInterval(0.030)
    }

    func read(count: Int, timeout: Duration) async throws -> [UInt8] {
        // The client's own timeout is ignored: the suite runs next to emulator tests that take
        // every core, and an answer late by wall clock must not look like a lost link.
        if stalled {
            stalledReads += 1
            while !silent {
                await Task.yield() // lets `goSilent` in; a cancelled read still hangs, then fails
                usleep(500)
            }
        }
        let end = Date().addingTimeInterval(silent ? 0 : 600)
        repeat {
            pump()
            if received.count >= count {
                defer { received.removeFirst(count) }
                return Array(received.prefix(count))
            }
            usleep(500)
        } while Date() < end
        throw KLineError.timeout(expected: count, received: received.count)
    }

    private func pump() {
        let due = min(answer.count, max(0, Int(Date().timeIntervalSince(answerStart) * 1000)))
        if due > delivered {
            received += answer[delivered..<due]
            delivered = due
        }
    }

    private func reply(to data: [UInt8]) -> [UInt8] {
        let service = data[0]
        if let code = rejected[service] { return [0x7F, service, code] }
        switch service {
        case 0x81: return [0xC1, 0x6B, 0x8F]
        case 0x21: return data[1] == 0x01 ? [0x61, 0x01] + Array(repeating: 0, count: 60) : [0x7F, 0x21, 0x12]
        case 0x18: return [0x58, 0x00]
        default: return [service | 0x40] + data.dropFirst()
        }
    }
}

/// Polls `condition` every 5 ms; false when it did not come true in time. The limit is the length
/// of a whole `swift test`: emulator suites hold every pool thread for minutes, and the client runs on that pool.
@MainActor
func eventually(within limit: Duration = .seconds(600), _ condition: @MainActor () async -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if await condition() { return true }
        try await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

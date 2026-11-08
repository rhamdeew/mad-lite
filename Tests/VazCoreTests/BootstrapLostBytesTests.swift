import Testing
@testable import VazCore

/// A loader still waiting for `missing` bytes of a packet: answers only after they arrive.
private actor WaitingLoader: KLineTransport {
    nonisolated let echoesWrites = true
    private var missing: Int
    private let reply: UInt8?
    private var queue: [UInt8] = []

    init(missing: Int, reply: UInt8?) {
        self.missing = missing
        self.reply = reply
    }

    func fastInit() async throws {}
    func flush() async throws { queue = [] }

    func write(_ bytes: [UInt8]) async throws {
        queue += bytes // adapter echo
        for _ in bytes {
            missing -= 1
            if missing == 0, let reply { queue.append(reply) }
        }
    }

    func read(count: Int, timeout: Duration) async throws -> [UInt8] {
        guard queue.count >= count else { throw KLineError.timeout(expected: count, received: queue.count) }
        defer { queue.removeFirst(count) }
        return Array(queue.prefix(count))
    }
}

@Suite struct BootstrapLostBytesTests {
    @Test func countsBytesUntilTheLoaderAnswers() async {
        let client = BootstrapClient(transport: WaitingLoader(missing: 3, reply: 0xAA))
        let result = await client.probeLostBytes(limit: 10, wait: .zero)
        #expect(result.sent == 3)
        #expect(result.reply == 0xAA)
    }

    @Test func stopsAtTheLimitWhenTheLoaderStaysSilent() async {
        let client = BootstrapClient(transport: WaitingLoader(missing: 100, reply: nil))
        let result = await client.probeLostBytes(limit: 5, wait: .zero)
        #expect(result.sent == 5)
        #expect(result.reply == nil)
    }
}

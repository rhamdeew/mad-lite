import Foundation
import Testing
@testable import VazCore

/// A scripted adapter: answers each command line with the given text, records what it was sent.
private actor FakeELM: ELMLink {
    private var out: [UInt8] = []
    private(set) var commands: [String] = []
    private let answer: @Sendable (String) -> String

    init(answer: @escaping @Sendable (String) -> String) { self.answer = answer }

    func write(_ bytes: [UInt8]) async throws {
        let line = String(decoding: bytes.dropLast(), as: UTF8.self)
        commands.append(line)
        out += Array((answer(line) + "\r\r>").utf8)
    }

    func read(count: Int, timeout: Duration) async throws -> [UInt8] {
        guard out.count >= count else { throw KLineError.timeout(expected: count, received: out.count) }
        defer { out.removeFirst(count) }
        return Array(out.prefix(count))
    }

    func flush() async throws {}
}

private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

/// A J5-style long-header frame from the ECU.
private func ecuFrame(_ data: [UInt8]) -> [UInt8] {
    var frame: [UInt8] = [0x80, 0xF1, 0x10, UInt8(data.count)] + data
    frame.append(KWPFrame.checksum(frame))
    return frame
}

private func adapter(_ custom: @escaping @Sendable (String) -> String? = { _ in nil }) -> FakeELM {
    FakeELM { line in
        if let text = custom(line) { return text }
        if line == "ATZ" { return "ELM327 v1.5" }
        if line == "ATFI" { return "BUS INIT: OK" }
        return "OK"
    }
}

@Suite struct ELM327TransportTests {
    @Test func setupThenFastInitWithoutInventedKeyBytes() async throws {
        let elm = adapter()
        let client = KWPClient(transport: ELM327Transport(link: elm))
        #expect(try await client.connect() == [])
        let sent = await elm.commands
        #expect(sent.first == "ATZ")
        #expect(sent.suffix(2) == ["ATFI", "ATSW00"])
        for required in ["ATH1", "ATAL", "ATSP5", "ATSH8110F1", "ATKW0", "ATSW00"] { #expect(sent.contains(required)) }
    }

    @Test func longFrameComesThroughAndIsValidated() async throws {
        let data: [UInt8] = [0x61, 0x8C] + Array(repeating: 0x5A, count: 90)
        let elm = adapter { $0 == "218C1" ? hex(ecuFrame(data)) : nil }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        try await client.connect()
        #expect(try await client.request([0x21, 0x8C]) == data)
    }

    @Test func cloneThatCutsLongFramesFallsBackToShortRecords() async throws {
        let cut = hex(Array(ecuFrame([0x61, 0x8C] + Array(repeating: 1, count: 90)).prefix(40)))
        let elm = adapter { line in
            switch line {
            case "218C1": cut
            case "210D1", "210F1": hex(ecuFrame([0x7F, 0x21, 0x12]))
            default: nil
            }
        }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        try await client.connect()
        #expect(try await client.detectExtendedRecord() == nil)
        #expect(await client.truncatedRecords == [0x8C])
    }

    @Test func clonesWithoutResponseCountOrFastInitStillWork() async throws {
        let answer = ecuFrame([0x7E, 0x01])
        let elm = adapter { line in
            switch line {
            case "ATFI", "3E011": "?"
            case "3E01": hex(answer)
            default: nil
            }
        }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        try await client.connect()
        try await client.testerPresent()
        try await client.testerPresent()
        let commands = await elm.commands
        let firstRequest = try #require(commands.firstIndex(of: "3E01"))
        let wakeupOff = try #require(commands.firstIndex(of: "ATSW00"))
        #expect(wakeupOff > firstRequest)
        #expect(commands.filter { $0 == "ATSW00" }.count == 1)
        // The digit is tried once, then dropped for the session.
        #expect(await elm.commands.filter { $0 == "3E011" }.count == 1)
    }

    @Test func spacesEchoAndCarriageNoiseAreTolerated() async throws {
        let frame = hex(ecuFrame([0x7E, 0x01]))
        let elm = adapter { $0 == "3E011" ? "3E011\r" + frame : nil }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        try await client.connect()
        try await client.testerPresent()
    }

    @Test func noDataIsATimeoutForTheClient() async throws {
        let elm = adapter { $0 == "21011" ? "NO DATA" : nil }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        try await client.connect()
        await #expect(throws: KLineError.self) { try await client.request([0x21, 0x01]) }
    }

    @Test func busErrorIsReported() async throws {
        let elm = adapter { $0 == "21011" ? "BUS ERROR" : nil }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        try await client.connect()
        await #expect(throws: ELMError.adapter("BUS ERROR")) { try await client.request([0x21, 0x01]) }
    }

    @Test func failedInitNamesWhatTheAdapterSaid() async throws {
        let elm = adapter { $0 == "ATFI" ? "BUS INIT: ...ERROR" : nil }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        await #expect(throws: ELMError.initFailed("BUS INIT: ...ERROR")) { try await client.connect() }
    }

    @Test func adapterWithoutLongMessagesIsRefused() async throws {
        let elm = adapter { $0 == "ATAL" ? "?" : nil }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        await #expect(throws: ELMError.unsupported(command: "ATAL")) { try await client.connect() }
    }

    @Test(arguments: ["ATKW0", "ATSW00"])
    func incompatibleKeywordOrWakeupSettingsAreRefused(command: String) async throws {
        let elm = adapter { $0 == command ? "?" : nil }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        await #expect(throws: ELMError.unsupported(command: command)) { try await client.connect() }
        #expect(await elm.commands.contains("ATFI") == (command == "ATSW00"))
    }

    @Test func requiredSettingMustActuallyBeAcknowledged() async throws {
        let elm = adapter { $0 == "ATH1" ? "BUS ERROR" : nil }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        await #expect(throws: ELMError.adapter("BUS ERROR")) { try await client.connect() }
        #expect(await !elm.commands.contains("ATFI"))
    }

    @Test func probeDoesNotTouchTheECU() async throws {
        let elm = adapter { $0 == "ATRV" ? "12.4V" : nil }
        let probe = try await ELM327Transport(link: elm).probe()
        #expect(probe == .init(version: "ELM327 v1.5", voltage: "12.4V"))
        #expect(await elm.commands == ["ATZ", "ATRV"])
    }

    @Test func stopCommunicationClosesTheAdapterProtocol() async throws {
        let elm = adapter { $0 == "821" ? hex(ecuFrame([0xC2])) : nil }
        let client = KWPClient(transport: ELM327Transport(link: elm))
        try await client.connect()
        try await client.disconnect()
        #expect(await elm.commands.suffix(2) == ["821", "ATPC"])
    }
}

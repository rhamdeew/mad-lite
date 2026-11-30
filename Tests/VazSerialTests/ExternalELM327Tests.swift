import Foundation
import Testing
import VazCore
import VazSerial

/// Opt-in integration against Ircama/ELM327-emulator's unmodified `mt05` scenario.
/// The peer generates its own KWP headers and checksum; no response bytes are supplied here.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["MAD_EXTERNAL_ELM_PORT"] != nil ||
                   ProcessInfo.processInfo.environment["MAD_EXTERNAL_ELM_SERIAL"] != nil))
struct ExternalELM327Tests {
    private func openLink() async throws -> any ELMLink {
        if let path = ProcessInfo.processInfo.environment["MAD_EXTERNAL_ELM_SERIAL"] {
            return try await ELMEndpoint.serial(path: path).open()
        }
        let value = try #require(ProcessInfo.processInfo.environment["MAD_EXTERNAL_ELM_PORT"])
        let port = try #require(Int(value))
        try #require((1...65535).contains(port))
        return try TCPELMLink(host: "127.0.0.1", port: port)
    }

    @Test func builtinKWPScenarioOverLink() async throws {
        let line = ELM327Transport(link: try await openLink())
        do {
            let client = KWPClient(transport: line)
            #expect(try await client.connect() == [])
            // This is Delphi MT05 data, not a Январь sensor record. Check transport only.
            let first = try await client.request([0x21, 0x01])
            let second = try await client.request([0x21, 0x01])
            #expect(first.count == 102)
            #expect(second.count == 102)
            #expect(first.prefix(2) == [0x61, 0x01])
            #expect(second.prefix(2) == [0x61, 0x01])
            #expect(first != second)
            // The upstream scenario rejects the count digit on this request with `?`;
            // our transport must retry without it, and keep that mode for later requests.
            let codes = try await client.readDTCs()
            #expect(codes.map(\.raw) == [0x0701, 0x0801, 0x1201, 0x1301])
            #expect(try await client.request([0x21, 0x01]).count == 102)
            try await client.disconnect()
        } catch {
            await line.close()
            throw error
        }
        await line.close()
        // The link must be usable again after the first session releases it.
        let next = ELM327Transport(link: try await openLink())
        do {
            #expect(try await next.probe().version.contains("ELM327"))
        } catch {
            await next.close()
            throw error
        }
        await next.close()
    }
}

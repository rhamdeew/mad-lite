import Foundation

/// The byte pipe to an ELM327: a Bluetooth serial port or a Wi-Fi socket.
public protocol ELMLink: Sendable {
    func write(_ bytes: [UInt8]) async throws
    /// Reads exactly `count` bytes or throws `KLineError.timeout`.
    func read(count: Int, timeout: Duration) async throws -> [UInt8]
    func flush() async throws
    /// Releases the connection now: Wi-Fi adapters accept a single client.
    func close() async
}

public extension ELMLink {
    func close() async {}
}

public enum ELMError: Error, Equatable, LocalizedError {
    /// No `>` prompt in time: the adapter is off, out of range or not an ELM327.
    case noPrompt(command: String)
    /// A required AT command was answered with `?`.
    case unsupported(command: String)
    /// Fast init failed: the text is what the adapter printed.
    case initFailed(String)
    /// The adapter printed something other than data (BUS ERROR, BUFFER FULL, a reset banner…).
    case adapter(String)
    /// The adapter sends at most 8 data bytes (`AT AL`).
    case requestTooLong(Int)

    public var errorDescription: String? {
        switch self {
        case .noPrompt(let c): "Адаптер ELM327 не ответил на \(c). Он включён, вставлен в колодку и на связи?"
        case .unsupported(let c): "Адаптер не поддерживает команду \(c): для Января такой адаптер не подходит"
        case .initFailed(let t): "ЭБУ не ответил на инициализацию через ELM327 (\(t)). Зажигание включено? Подождите 3–5 с и повторите"
        case .adapter(let t): "Ошибка адаптера ELM327: \(t)"
        case .requestTooLong(let n): "Запрос из \(n) байт длиннее предела адаптера ELM327 (8 байт)"
        }
    }
}

/// K-line through an ELM327. The adapter owns the line: it builds frames from a header and hex
/// data, does the fast init itself and prints the answers as text. `KWPClient` still sees a byte
/// stream: `write` runs a whole exchange and `read` hands out the answer from a buffer.
///
/// Settings follow the ELM327 data sheet (rev. J), and what the Январь needs:
/// - `AT KW0`: the ECU's key bytes `6B 8F` are not OBD ones, the adapter would reject the init;
/// - `AT AL`: J5LS frames are far above the 7 bytes the adapter allows by default;
/// - `AT SH 81 10 F1`: physical address of the ECU; the adapter inserts the length in `81`;
/// - `AT H1`: full frames with the checksum, so `KWPFrame` validates them as for a cable;
/// - `AT SW 00`: no wakeups (default `C1 33 F1 3E` is not addressed to this ECU), the poll is enough.
///
/// Not checked on a real adapter yet (emulated adapter over real firmware only).
public actor ELM327Transport: KLineTransport {
    public nonisolated let echoesWrites = false

    public struct Probe: Equatable, Sendable {
        public var version: String
        /// `AT RV`: voltage on the OBD socket as the adapter measures it.
        public var voltage: String?
    }

    private let link: any ELMLink
    private var rx: [UInt8] = []
    private var truncation: (declared: Int, received: Int)?
    private var configured = false
    /// `SW00` only disables wakeups for the current protocol initialization.
    private var disableWakeupsAfterExchange = false
    /// A digit after the request makes the adapter return at the first answer instead of
    /// waiting out its timeout (200 ms per request). Some clones answer `?` to it.
    private var usesResponseCount = true
    /// A command was sent and its `>` has not been read: the poll was stopped mid-exchange.
    private var awaitingPrompt = false

    public private(set) var version: String?

    public init(link: any ELMLink) {
        self.link = link
    }

    public func close() async {
        await link.close()
    }

    public func fastInit() async throws {
        // The init itself goes out with `81` (see `write`), as `KWPClient` sends it next.
        guard !configured else { return }
        try await configure()
    }

    public func write(_ bytes: [UInt8]) async throws {
        rx = []
        truncation = nil
        let message = try KWPFrame.decode(bytes)
        if message.data == [KWPClient.Service.startCommunication.rawValue] {
            if !configured { try await configure() }
            try await startCommunication(to: message)
            return
        }
        guard message.data.count <= 8 else { throw ELMError.requestTooLong(message.data.count) }
        try await exchange(hex: message.data.map { String(format: "%02X", $0) }.joined())
        if message.data == [KWPClient.Service.stopCommunication.rawValue] {
            // Otherwise the adapter believes the session is alive and skips the next init.
            _ = try? await command("ATPC")
        }
    }

    public func read(count: Int, timeout: Duration) async throws -> [UInt8] {
        guard rx.count >= count else {
            if let truncation {
                throw KLineError.truncatedByAdapter(declared: truncation.declared, received: truncation.received)
            }
            throw KLineError.timeout(expected: count, received: rx.count)
        }
        defer { rx.removeFirst(count) }
        return Array(rx.prefix(count))
    }

    public func flush() async throws {
        rx = []
        truncation = nil
    }

    /// Resets the adapter and reads its version and the socket voltage. Does not touch the ECU.
    public func probe() async throws -> Probe {
        let version = try await reset()
        let voltage = try? await command("ATRV").first
        return Probe(version: version, voltage: voltage)
    }

    // MARK: - Adapter setup

    @discardableResult
    private func reset() async throws -> String {
        configured = false
        disableWakeupsAfterExchange = false
        let lines = try await command("ATZ", timeout: .seconds(4))
        guard let banner = lines.first(where: { $0.uppercased().contains("ELM") }) else {
            throw ELMError.adapter(lines.joined(separator: " "))
        }
        version = banner
        return banner
    }

    private func configure() async throws {
        try await reset()
        // Echo and spaces are tolerated by the parser. Keyword checks and wakeups must be disabled.
        for optional in ["ATE0", "ATL0", "ATS0"] {
            _ = try await command(optional)
        }
        for required in ["ATKW0", "ATH1", "ATAL", "ATSP5", "ATSH8110F1"] {
            try await requireOK(required)
        }
        configured = true
    }

    /// `AT FI` does fast init + startCommunication and keeps the answer to itself, so the key
    /// bytes are unknown here: the reply handed to `KWPClient` carries none rather than made-up ones.
    private func startCommunication(to message: KWPMessage) async throws {
        let lines = try await command("ATFI", timeout: .seconds(6))
        // Older clones have no AT FI: the adapter then does the init before the first request.
        if lines != ["?"] {
            let text = lines.joined(separator: " ")
            guard Self.compact(text).hasSuffix("OK") else { throw ELMError.initFailed(text) }
            try await requireOK("ATSW00")
        } else {
            // Its first data request performs the init, which restores the wakeup interval.
            disableWakeupsAfterExchange = true
        }
        rx = try KWPFrame.encode(KWPMessage(target: message.source, source: message.target, data: [0xC1]))
    }

    // MARK: - Exchanges

    private func exchange(hex: String) async throws {
        var lines = try await command(hex + (usesResponseCount ? "1" : ""))
        if lines == ["?"], usesResponseCount {
            usesResponseCount = false
            lines = try await command(hex)
        }
        if disableWakeupsAfterExchange {
            try await requireOK("ATSW00")
            disableWakeupsAfterExchange = false
        }
        rx = try Self.parse(lines)
        // A clone that cuts long answers shows up here: the frame says how long it should be.
        if let total = try? KWPFrame.totalLength(prefix: rx), rx.count < total {
            truncation = (total, rx.count)
        }
    }

    private func requireOK(_ text: String) async throws {
        let reply = try await command(text)
        if reply == ["?"] { throw ELMError.unsupported(command: text) }
        guard reply == ["OK"] else { throw ELMError.adapter(reply.joined(separator: " ")) }
    }

    /// Sends one line, returns the answer lines up to the `>` prompt.
    private func command(_ text: String, timeout: Duration = .seconds(2)) async throws -> [String] {
        try Task.checkCancellation()
        try await interruptUnfinishedCommand()
        try await link.flush()
        awaitingPrompt = true
        try await link.write(Array((text + "\r").utf8))
        let answer: [UInt8]
        do {
            answer = try await readToPrompt(timeout: timeout)
        } catch KLineError.timeout {
            throw ELMError.noPrompt(command: text)
        }
        return String(decoding: answer.dropLast().filter { $0 != 0 }, as: UTF8.self)
            .split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && Self.compact($0) != Self.compact(text) } // echo
    }

    /// A character sent while the adapter works stops that work and is discarded together with
    /// whatever follows it before the prompt (data sheet, "Communicating with the ELM327"), so the
    /// next command would be lost. A space does the stopping and is ignored by an idle adapter;
    /// a bare CR would repeat the last command.
    private func interruptUnfinishedCommand() async throws {
        guard awaitingPrompt else { return }
        try await link.write([UInt8(ascii: " ")])
        do {
            _ = try await readToPrompt(timeout: .seconds(1))
        } catch KLineError.timeout {
            // The prompt itself was lost on the way: go on, the command gets its own timeout.
            awaitingPrompt = false
        }
    }

    /// Everything up to and including `>`. Link errors and cancellation pass through as they are.
    private func readToPrompt(timeout: Duration) async throws -> [UInt8] {
        var answer: [UInt8] = []
        let deadline = ContinuousClock.now + timeout
        while answer.last != UInt8(ascii: ">") {
            let left = deadline - ContinuousClock.now
            guard left > .zero else { throw KLineError.timeout(expected: 1, received: 0) }
            answer += try await link.read(count: 1, timeout: left)
            if answer.last == UInt8(ascii: ">") { awaitingPrompt = false }
            try Task.checkCancellation()
        }
        return answer
    }

    private static func compact(_ line: String) -> String {
        line.uppercased().filter { $0 != " " }
    }

    /// All frames of one exchange as bytes. Status lines are skipped, `NO DATA` leaves nothing
    /// to read (a timeout for `KWPClient`), anything else is an adapter error.
    static func parse(_ lines: [String]) throws -> [UInt8] {
        var bytes: [UInt8] = []
        for line in lines {
            let text = compact(line)
            if text == "NODATA" || text.hasPrefix("SEARCHING") || text.hasPrefix("BUSINIT:") && text.hasSuffix("OK") {
                continue
            }
            guard text.count.isMultiple(of: 2), text.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                throw ELMError.adapter(line)
            }
            var index = text.startIndex
            while index < text.endIndex {
                let next = text.index(index, offsetBy: 2)
                bytes.append(UInt8(text[index..<next], radix: 16)!)
                index = next
            }
        }
        return bytes
    }
}

import Foundation
import VazCore

/// An ELM327 that takes time to answer, as a real one does: a character received meanwhile stops
/// the request (`STOPPED`), and the command that character belonged to is lost (data sheet,
/// "Communicating with the ELM327").
actor BusyELM: ELMLink {
    private var out: [UInt8] = []
    private var pending: (at: ContinuousClock.Instant, text: String)?
    private(set) var accepted: [String] = []
    private(set) var lost: [String] = []
    private(set) var closed = false
    private let latency: Duration
    private let failsInit: Bool

    init(latency: Duration = .milliseconds(150), failsInit: Bool = false) {
        self.latency = latency
        self.failsInit = failsInit
    }

    /// A request is on the line and its answer has not come yet.
    var busy: Bool { pending.map { ContinuousClock.now < $0.at } ?? false }

    private func settle() {
        guard let p = pending, ContinuousClock.now >= p.at else { return }
        out += Array(p.text.utf8)
        pending = nil
    }

    func write(_ bytes: [UInt8]) async throws {
        guard !closed else { throw KLineError.notConnected }
        settle()
        let line = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if pending != nil {
            pending = nil
            if !line.isEmpty { lost.append(line) }
            out += Array("STOPPED\r\r>".utf8)
            return
        }
        guard !line.isEmpty else { return } // spaces are ignored
        accepted.append(line)
        pending = (.now + (line.hasPrefix("AT") ? .zero : latency), answer(line) + "\r\r>")
    }

    func read(count: Int, timeout: Duration) async throws -> [UInt8] {
        let end = ContinuousClock.now + timeout
        while true {
            guard !closed else { throw KLineError.notConnected }
            settle()
            if out.count >= count {
                defer { out.removeFirst(count) }
                return Array(out.prefix(count))
            }
            guard ContinuousClock.now < end else { throw KLineError.timeout(expected: count, received: out.count) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    func flush() async throws {
        settle()
        out = []
    }

    func close() async { closed = true }

    private func answer(_ line: String) -> String {
        if line == "ATZ" { return "ELM327 v1.5" }
        if line == "ATFI" { return failsInit ? "BUS INIT: ...ERROR" : "BUS INIT: OK" }
        return line.hasPrefix("AT") ? "OK" : FakeELM.ecuAnswer(line)
    }
}

import Foundation
import Testing
import VazCore
@testable import MacAutoDiag

private let demoFirmware = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("firmware/j5/j5v05l19/J5V05L19.BIN")

@MainActor @Suite(.serialized)
struct DiagnosticsSessionTests {
    private func connected(_ line: FakeKLine) async throws -> DiagnosticsModel {
        let model = DiagnosticsModel()
        model.connectLine(name: "test") { KWPClient(transport: line) }
        try #require(try await eventually { model.state == .connected && model.live != nil })
        return model
    }

    /// The buttons used to start their own task: its request landed on the line during a poll
    /// exchange, in most moments of the poll cycle.
    @Test func troubleCodeButtonsNeverShareTheLineWithThePoll() async throws {
        let line = FakeKLine()
        let model = try await connected(line)
        defer { model.disconnect() }
        for press in 1...12 {
            try await Task.sleep(for: .milliseconds(37))
            model.clearDTCs()
            try #require(try await eventually { await line.count(service: 0x14) == press })
            model.readDTCs()
            #expect(model.state == .connected)
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await line.collisions == 0)
        #expect(model.state == .connected)
    }

    /// `7F 14 ..` is an answer, not a broken link: the session must go on and say why.
    @Test func refusedClearKeepsTheSessionAndSaysWhy() async throws {
        let line = FakeKLine()
        let model = try await connected(line)
        defer { model.disconnect() }
        await line.reject(service: 0x14, code: 0x22)
        model.clearDTCs()
        #expect(try await eventually { model.dtcError != nil })
        #expect(model.state == .connected)
        let polled = await line.count(service: 0x21)
        #expect(try await eventually { await line.count(service: 0x21) > polled })
    }

    private func connectedELM(_ elm: FakeELM) async throws -> DiagnosticsModel {
        let model = DiagnosticsModel()
        model.connectELM(name: "elm") { elm }
        try #require(try await eventually { model.state == .connected && model.live != nil })
        return model
    }

    /// The adapter used to be closed at once, so `30 .. 00` never reached the ECU and the error
    /// was swallowed: the idle speed or the relay stayed under manual control.
    @Test func disconnectReturnsManualControlBeforeClosingTheAdapter() async throws {
        let elm = FakeELM()
        let model = try await connectedELM(elm)
        model.controlEnabled = true
        model.control(.idleRPM(1000))
        try #require(try await eventually { !model.controlled.isEmpty })
        model.disconnect()
        try #require(try await eventually { await elm.closed })
        let returned = String(format: "30%02X00", ActuatorCommand.idleRPMID)
        #expect(await elm.commands.contains { $0.hasPrefix(returned) })
    }

    /// Wi-Fi adapters take a single client: a new session must wait for the old one to let go.
    @Test func newSessionOpensAfterTheOldAdapterHasClosed() async throws {
        let first = FakeELM(), second = FakeELM()
        let model = try await connectedELM(first)
        defer { model.disconnect() }
        var closedWhenOpening = false
        model.connectELM(name: "elm") {
            closedWhenOpening = await first.closed
            return second
        }
        try #require(try await eventually { model.state == .connected && model.live != nil })
        #expect(closedWhenOpening)
    }

    @Test func disconnectWhileOpeningELMClosesTheLateLink() async throws {
        let elm = FakeELM()
        let model = DiagnosticsModel()
        var opening = false
        var finishOpening: CheckedContinuation<Void, Never>?
        model.connectELM(name: "slow elm") {
            opening = true
            await withCheckedContinuation { finishOpening = $0 }
            return elm
        }
        try #require(try await eventually { opening })
        let session = model.pollTask
        model.disconnect()
        finishOpening?.resume()
        await session?.value
        #expect(model.state == .idle)
        #expect(!model.usesELM)
        #expect(await elm.closed)
        #expect(await elm.commands.isEmpty)
    }

    @Test func replacementSessionWaitsForCancelledELMOpen() async throws {
        let first = FakeELM(), second = FakeELM()
        let model = DiagnosticsModel()
        defer { model.disconnect() }
        var opening = false
        var finishOpening: CheckedContinuation<Void, Never>?
        model.connectELM(name: "slow elm") {
            opening = true
            await withCheckedContinuation { finishOpening = $0 }
            return first
        }
        try #require(try await eventually { opening })
        var secondOpened = false
        var firstClosed = false
        model.connectELM(name: "next elm") {
            secondOpened = true
            firstClosed = await first.closed
            return second
        }
        // The old open is still outstanding: neither radio nor socket is available yet.
        try await Task.sleep(for: .milliseconds(30))
        #expect(!secondOpened)
        finishOpening?.resume()
        try #require(try await eventually { model.state == .connected && model.live != nil })
        #expect(firstClosed)
        #expect(await first.commands.isEmpty)
    }

    /// A read that fails just after «Отключить» used to start a reconnect in the stopped session.
    @Test func lateLinkErrorDoesNotReviveAStoppedSession() async throws {
        let line = FakeKLine()
        let model = try await connected(line)
        await line.stall()
        try #require(try await eventually { await line.stalledReads > 0 })
        let session = model.pollTask
        model.disconnect()
        await line.goSilent()
        await session?.value
        #expect(model.state == .idle)
    }

    /// The emulator's boot cannot be interrupted: the state used to move on when it finished.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: demoFirmware.path)))
    func disconnectDuringEmulatorBootStaysIdle() async throws {
        let model = DiagnosticsModel()
        model.connectEmulator(rom: Array(try Data(contentsOf: demoFirmware)), name: "demo")
        let session = model.pollTask
        model.disconnect()
        await session?.value
        #expect(model.state == .idle)
    }
}

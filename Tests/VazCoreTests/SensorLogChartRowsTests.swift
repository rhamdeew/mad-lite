import Foundation
import Testing
@testable import VazCore

@Suite struct SensorLogChartRowsTests {
    func log(_ values: [Double?]) throws -> SensorLog {
        var text = "time_ms,rpm,marker\n"
        for (n, value) in values.enumerated() {
            text += "\(n * 100),\(value.map { String($0) } ?? ""),\n"
        }
        return try SensorLog(csv: text)
    }

    @Test func shortColumnKeepsEveryPresentRow() throws {
        let rows = try log([1, nil, 3, 4]).chartRows("rpm", buckets: 10)
        #expect(rows == [0, 2, 3])
    }

    @Test func longColumnIsReducedAndKeepsItsEnds() throws {
        let values = (0..<5000).map { Double($0 % 7) }
        let rows = try log(values).chartRows("rpm", buckets: 100)
        #expect(rows.count <= 202)
        #expect(rows.first == 0)
        #expect(rows.last == 4999)
        #expect(rows == rows.sorted())
        #expect(Set(rows).count == rows.count)
    }

    @Test func shortSpikeSurvivesReduction() throws {
        var values = [Double](repeating: 1000, count: 5000)
        values[3333] = 7000
        values[1234] = 10
        let rows = try log(values).chartRows("rpm", buckets: 50)
        #expect(rows.contains(3333))
        #expect(rows.contains(1234))
    }

    @Test func unknownChannelHasNoRows() throws {
        #expect(try log([1, 2]).chartRows("nope").isEmpty)
    }

    @Test func nearestRowFindsTheClosestTime() throws {
        let sample = try log([1, 2, 3, 4])
        #expect(sample.nearestRow(toMs: -50) == 0)
        #expect(sample.nearestRow(toMs: 140) == 1)
        #expect(sample.nearestRow(toMs: 160) == 2)
        #expect(sample.nearestRow(toMs: 9000) == 3)
    }
}

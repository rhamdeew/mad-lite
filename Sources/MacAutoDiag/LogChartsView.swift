import Charts
import Observation
import SwiftUI
import VazCore

/// Hover position. Lives apart from the charts so moving the mouse redraws only the cursor lines
/// and the readout, not the plotted data.
@MainActor @Observable
private final class ChartCursor {
    /// `--charts-cursor <seconds>` (development, tutorial screenshots): the cursor without a mouse.
    static let launchTime: Double? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--charts-cursor"), i + 1 < args.count else { return nil }
        return Double(args[i + 1])
    }()

    var time: Double? = launchTime
    let isFrozen = launchTime != nil
}

private struct ChartPoint: Identifiable {
    let id: Int
    let time: Double
    let value: Double
}

/// One log prepared for drawing: everything a chart needs is computed once per channel.
@MainActor
private final class LogChartData {
    static let names: [String: LogChannel] = Dictionary(
        (LogSchema.base + LogSchema.j5ls).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    let log: SensorLog
    let times: [Double]
    let available: [String]
    private let availableSet: Set<String>
    private var points: [String: [ChartPoint]] = [:]

    init(_ log: SensorLog) {
        self.log = log
        times = log.timeMs.map { Double($0) / 1000 }
        available = log.channels.filter { id in log.column(id)?.contains { !$0.isNaN } ?? false }
        availableSet = Set(available)
    }

    var timeDomain: ClosedRange<Double> {
        let first = times.first ?? 0
        return first...max(times.last ?? 1, first + 1)
    }

    func isAvailable(_ id: String) -> Bool { availableSet.contains(id) }

    func points(_ id: String) -> [ChartPoint] {
        if let cached = points[id] { return cached }
        guard let column = log.column(id) else { return [] }
        let result = log.chartRows(id).map { ChartPoint(id: $0, time: times[$0], value: column[$0]) }
        points[id] = result
        return result
    }

    func format(_ value: Double?, id: String) -> String {
        guard let value, !value.isNaN else { return "—" }
        return String(format: "%.\(Self.names[id]?.digits ?? 2)f", value)
    }
}

/// Log channels over time: one small chart per channel on a shared time axis, user markers
/// as vertical lines, and a hover cursor that reads all charts at the same moment.
struct LogChartsView: View {
    @AppStorage("logChartChannels") private var stored = "rpm,throttle,cycle_air,map_kpa,inj_corr,ignition,lambda_v"
    @State private var data: LogChartData
    @State private var cursor = ChartCursor()

    init(log: SensorLog) {
        _data = State(initialValue: LogChartData(log))
    }

    private var selected: [String] {
        stored.split(separator: ",").map(String.init).filter { data.isAvailable($0) }
    }

    var body: some View {
        let shown = selected
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ChartReadout(cursor: cursor, data: data, shown: shown)
                    ForEach(shown, id: \.self) { id in
                        ChannelChart(id: id, data: data, cursor: cursor,
                                     isFirst: id == shown.first, isLast: id == shown.last)
                            .equatable()
                    }
                }
                .padding()
            }
            Divider()
            channelList(Set(shown)).frame(width: 240)
        }
    }

    private func channelList(_ shown: Set<String>) -> some View {
        List {
            Section("Каналы") {
                ForEach(data.available, id: \.self) { id in
                    Toggle(LogChartData.names[id]?.name ?? id, isOn: Binding(
                        get: { shown.contains(id) },
                        set: { on in
                            var ids = stored.split(separator: ",").map(String.init).filter { $0 != id }
                            if on { ids.append(id) }
                            stored = ids.joined(separator: ",")
                        }))
                }
            }
        }
    }
}

/// Values of every shown channel at the hovered moment.
private struct ChartReadout: View {
    let cursor: ChartCursor
    let data: LogChartData
    let shown: [String]

    var body: some View {
        if let t = cursor.time, let row = data.log.nearestRow(toMs: Int(t * 1000)) {
            let parts = shown.map { id in
                "\(LogChartData.names[id]?.name ?? id) \(data.format(data.log.column(id)?[row], id: id))"
            }
            Text(String(format: "%.1f с: ", t) + parts.joined(separator: " · "))
                .font(.caption.monospacedDigit())
                .lineLimit(2)
        } else {
            Text("Наведите курсор на график — значения всех каналов в этот момент. Вертикальные линии — метки.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// One channel. Equatable, so ticking another channel leaves the charts already on screen alone.
private struct ChannelChart: View, @preconcurrency Equatable {
    let id: String
    let data: LogChartData
    let cursor: ChartCursor
    let isFirst: Bool
    let isLast: Bool

    static func == (a: ChannelChart, b: ChannelChart) -> Bool {
        a.id == b.id && a.data === b.data && a.cursor === b.cursor && a.isFirst == b.isFirst && a.isLast == b.isLast
    }

    var body: some View {
        let channel = LogChartData.names[id]
        VStack(alignment: .leading, spacing: 2) {
            Text("\(channel?.name ?? id)\(channel.map { $0.unit.isEmpty || $0.unit == "0/1" ? "" : ", \($0.unit)" } ?? "")")
                .font(.caption.weight(.semibold))
            Chart {
                ForEach(data.points(id)) { point in
                    LineMark(x: .value("Время", point.time), y: .value(id, point.value))
                        .interpolationMethod(id.hasPrefix("f_") ? .stepEnd : .linear)
                }
                ForEach(Array(data.log.markers.enumerated()), id: \.offset) { n, marker in
                    if isFirst {
                        RuleMark(x: .value("Время", data.times[marker.row]))
                            .foregroundStyle(.orange)
                            .annotation(position: .overlay, alignment: .topLeading) {
                                // Labels on the first chart only, staggered over three lines so neighbours don't overlap.
                                Text(marker.text).font(.caption2).foregroundStyle(.orange).lineLimit(1)
                                    .fixedSize()
                                    .padding(.top, CGFloat(n % 3) * 12)
                            }
                    } else {
                        RuleMark(x: .value("Время", data.times[marker.row]))
                            .foregroundStyle(.orange)
                    }
                }
            }
            .chartXScale(domain: data.timeDomain)
            // Small swings (correction 0.95…1.05) must stay visible.
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxisLabel(isLast ? "время, с" : "")
            .frame(height: isFirst ? 150 : 110)
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    let plot = proxy.plotFrame.map { geometry[$0] } ?? geometry.frame(in: .local)
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                guard !cursor.isFrozen else { return }
                                switch phase {
                                case .active(let location):
                                    cursor.time = proxy.value(atX: location.x - plot.minX, as: Double.self)
                                case .ended:
                                    cursor.time = nil
                                }
                            }
                        CursorLine(cursor: cursor, proxy: proxy, plot: plot)
                    }
                }
            }
        }
    }
}

/// The vertical hover line, drawn over the chart instead of inside it.
private struct CursorLine: View {
    let cursor: ChartCursor
    let proxy: ChartProxy
    let plot: CGRect

    var body: some View {
        if let t = cursor.time, let x = proxy.position(forX: t) {
            Rectangle()
                .fill(.secondary)
                .frame(width: 1, height: plot.height)
                .position(x: plot.minX + x, y: plot.midY)
                .allowsHitTesting(false)
        }
    }
}

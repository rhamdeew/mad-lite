import Foundation

public extension SensorLog {
    /// Rows to draw for a channel. Long columns are reduced to the lowest and highest value of each
    /// of `buckets` equal runs of rows, so a chart gets a few hundred points and keeps short spikes.
    /// Empty cells are skipped; rows come back in ascending order, first and last present row included.
    func chartRows(_ id: String, buckets: Int = 300) -> [Int] {
        guard let column = column(id), buckets > 0 else { return [] }
        let present = column.indices.filter { !column[$0].isNaN }
        guard present.count > buckets * 2, let first = present.first, let last = present.last else { return present }

        var rows = [first]
        func add(_ row: Int) {
            if rows.last != row { rows.append(row) }
        }
        for bucket in 0..<buckets {
            let run = present[(bucket * present.count / buckets)..<((bucket + 1) * present.count / buckets)]
            guard var low = run.first else { continue }
            var high = low
            for row in run {
                if column[row] < column[low] { low = row }
                if column[row] > column[high] { high = row }
            }
            add(min(low, high))
            add(max(low, high))
        }
        add(last)
        return rows
    }

    /// Index of the row closest in time to `ms`, or nil for an empty log. `timeMs` is ascending.
    func nearestRow(toMs ms: Int) -> Int? {
        guard !timeMs.isEmpty else { return nil }
        var low = 0
        var high = timeMs.count - 1
        while low < high {
            let middle = (low + high) / 2
            if timeMs[middle] < ms { low = middle + 1 } else { high = middle }
        }
        return low > 0 && ms - timeMs[low - 1] < timeMs[low] - ms ? low - 1 : low
    }
}

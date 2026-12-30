import Foundation

/// 路線記錄的回放：把一趟的定位點換成一條「回放時間」，停等只留幾秒，曲線和播放都用它。
public struct RideReplay: Sendable {
    /// 回放到某一刻的樣子。
    public struct Moment: Equatable, Sendable {
        public var time: Date
        public var point: GeoPoint
        /// 收不到定位的那一段是 nil。
        public var speedKmh: Double?
        public var distanceMeters: Double
        public var lean: LeanTrack.Value?
    }

    /// 曲線上的一點；`x` 是回放時間的比例（0～1）。
    public struct CurvePoint: Equatable, Sendable {
        public var x: Double
        public var value: Double

        public init(x: Double, value: Double) {
            self.x = x
            self.value = value
        }
    }

    /// 路線上某一點附近的平均車速，地圖上色用。
    public struct SpeedStop: Equatable, Sendable {
        public var index: Int
        public var kmh: Double
    }

    /// 停等最多留這麼久。
    static let keptStopSeconds = 3.0

    public let points: [RidePoint]
    public let lean: LeanTrack?
    /// 回放全長（秒），停等已經縮短。
    public let duration: Double
    public let totalMeters: Double
    /// 最高車速和它在回放時間的位置；沒有可靠的車速是 nil。
    public let fastest: (kmh: Double, position: Double)?
    /// 每個點在回放時間的位置（秒），不會往回。
    private let positions: [Double]
    private let distances: [Double]
    /// 第 i 點和前一點之間在移動、但收不到定位（隧道等）。
    private let isLost: [Bool]

    /// 點要依時間排序；少於兩點或整趟沒有動就不能回放。
    public init?(points: [RidePoint], lean: LeanTrack? = nil) {
        guard points.count >= 2 else { return nil }
        var positions = [0.0], distances = [0.0], isLost = [false]
        var stopLeft = Self.keptStopSeconds
        var best: (mps: Double, index: Int)?
        for i in 1..<points.count {
            let step = RideStatistics.step(from: points[i - 1], to: points[i])
            var seconds = max(0, points[i].time.timeIntervalSince(points[i - 1].time))
            if step.isMoving {
                stopLeft = Self.keptStopSeconds
            } else {
                seconds = min(seconds, stopLeft)
                stopLeft -= seconds
            }
            positions.append(positions[i - 1] + seconds)
            distances.append(distances[i - 1] + step.distance)
            isLost.append(step.isMoving && !step.isContinuous)
            if step.confirmsSpeed {
                for j in [i - 1, i] where points[j].speedMps > best?.mps ?? 0 { best = (points[j].speedMps, j) }
            }
        }
        guard let duration = positions.last, duration > 0, let total = distances.last, total > 0 else { return nil }
        self.points = points
        self.lean = lean
        self.duration = duration
        totalMeters = total
        fastest = best.map { (SpeedUnit.kmh(fromMps: $0.mps), positions[$0.index]) }
        self.positions = positions
        self.distances = distances
        self.isLost = isLost
    }

    // MARK: 某一刻

    public func moment(at position: Double) -> Moment {
        let x = max(0, min(duration, position.isFinite ? position : 0))
        let next = min(points.count - 1, max(1, Self.firstIndex(in: positions, after: x)))
        let a = points[next - 1], b = points[next]
        let span = positions[next] - positions[next - 1]
        let f = span > 0 ? min(1, (x - positions[next - 1]) / span) : 1
        func mix(_ from: Double, _ to: Double) -> Double { from + (to - from) * f }
        let time = a.time.addingTimeInterval(b.time.timeIntervalSince(a.time) * f)
        // 剛好在有定位的那一點上，就不算收不到
        let lost = isLost[next] && f > 0 && f < 1
        return Moment(time: time,
                      point: GeoPoint(lat: mix(a.point.lat, b.point.lat), lon: mix(a.point.lon, b.point.lon)),
                      speedKmh: lost ? nil : SpeedUnit.kmh(fromMps: isLost[next] ? (f < 1 ? a : b).speedMps : mix(a.speedMps, b.speedMps)),
                      distanceMeters: mix(distances[next - 1], distances[next]),
                      lean: lost ? nil : lean?.value(at: time))
    }

    /// 某個時間在回放時間的位置；超出範圍就取頭尾。
    public func position(of time: Date) -> Double {
        let times = points.map(\.time)
        guard time > times[0] else { return 0 }
        guard let next = times.firstIndex(where: { $0 >= time }) else { return duration }
        let f = time.timeIntervalSince(times[next - 1]) / max(times[next].timeIntervalSince(times[next - 1]), .leastNonzeroMagnitude)
        return positions[next - 1] + (positions[next] - positions[next - 1]) * min(1, f)
    }

    /// 某一側最大傾角在回放時間的位置。取整秒：每秒一筆的傾角，那一秒存的就是最大值。
    public func position(of peak: LeanAnalysis.Peak) -> Double {
        position(of: Date(timeIntervalSince1970: peak.time.timeIntervalSince1970.rounded()))
    }

    // MARK: 曲線

    /// 車速曲線，每一格留最快的一點；收不到定位的地方斷開。
    public func speedCurve(buckets: Int) -> [[CurvePoint]] {
        curve(buckets: buckets, size: { $0 }) { SpeedUnit.kmh(fromMps: points[$0].speedMps) }
    }

    /// 傾角曲線（右傾為正），每一格留傾得最多的一點；沒有值的地方斷開。
    public func leanCurve(buckets: Int) -> [[CurvePoint]] {
        guard let lean else { return [] }
        return curve(buckets: buckets, size: abs) { lean.value(at: points[$0].time)?.degrees }
    }

    private func curve(buckets: Int, size: (Double) -> Double, read: (Int) -> Double?) -> [[CurvePoint]] {
        var out: [[CurvePoint]] = [[]]
        var bucket = -1
        for i in points.indices {
            guard let value = read(i) else {
                if out[out.count - 1].isEmpty == false { out.append([]) }
                bucket = -1
                continue
            }
            if isLost[i], out[out.count - 1].isEmpty == false {
                out.append([])
                bucket = -1
            }
            let x = positions[i] / duration
            let current = Int(x * Double(max(1, buckets)))
            if current != bucket {
                bucket = current
                out[out.count - 1].append(CurvePoint(x: x, value: value))
            } else if let last = out[out.count - 1].last, size(value) > size(last.value) {
                out[out.count - 1][out[out.count - 1].count - 1] = CurvePoint(x: x, value: value)
            }
        }
        return out.filter { !$0.isEmpty }
    }

    /// 曲線在 `x` 的高度；斷開的地方是 nil。頭尾一格以內的空白用最近的一點。
    public static func height(of curve: [[CurvePoint]], at x: Double, tolerance: Double = 0.01) -> Double? {
        for part in curve {
            guard let first = part.first, let last = part.last, x >= first.x - tolerance, x <= last.x + tolerance else { continue }
            if x <= first.x { return first.value }
            guard let next = part.firstIndex(where: { $0.x >= x }), next > 0 else { return last.value }
            let a = part[next - 1], b = part[next]
            return a.value + (b.value - a.value) * (b.x > a.x ? (x - a.x) / (b.x - a.x) : 1)
        }
        return nil
    }

    // MARK: 地圖

    /// 定位沒有中斷的幾段（點的範圍），中間空著的是收不到定位的地方。
    public var runs: [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0
        for i in points.indices where isLost[i] {
            out.append(start..<i)
            start = i
        }
        out.append(start..<points.count)
        return out
    }

    /// 這一段每隔幾點的平均車速，最多 `limit` 個，頭尾都有。
    public func speedStops(in run: Range<Int>, limit: Int) -> [SpeedStop] {
        guard !run.isEmpty else { return [] }
        let stride = max(1, Int((Double(run.count - 1) / Double(max(1, limit - 1))).rounded(.up)))
        var indices = Array(Swift.stride(from: run.lowerBound, to: run.upperBound - 1, by: stride))
        indices.append(run.upperBound - 1)
        return indices.map { i in
            let near = max(run.lowerBound, i - max(1, stride / 2))...min(run.upperBound - 1, i + max(1, stride / 2))
            let total = near.reduce(0.0) { $0 + points[$1].speedMps }
            return SpeedStop(index: i, kmh: SpeedUnit.kmh(fromMps: total / Double(near.count)))
        }
    }

    /// 漸層的位置：0 最慢、1 是這趟最快。最快不到 40 km/h 的也以 40 當最快，慢慢騎不會整條變成最快的顏色。
    public func speedFraction(_ kmh: Double) -> Double {
        let top = max(40, fastest?.kmh ?? 0)
        return max(0, min(1, (kmh / top - 0.15) / 0.85))
    }

    /// 由小到大排好的 `values` 裡，第一個大於 `x` 的位置。
    private static func firstIndex(in values: [Double], after x: Double) -> Int {
        var low = 0, high = values.count
        while low < high {
            let middle = (low + high) / 2
            if values[middle] > x { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

import Foundation

/// 使用者按「記錄」之後存下的一個定位點。
public struct RidePoint: Equatable, Sendable {
    public var time: Date
    public var point: GeoPoint
    /// 水平精度（公尺）。
    public var accuracy: Double
    public var speedMps: Double
    public var course: Double?
    /// 氣壓計的相對高度（公尺，以這趟開始記錄時為準）；沒有氣壓計、沒允許「動作與健身」或舊紀錄是 nil。
    /// 只用來判斷上下高架，不是海拔。
    public var altitude: Double?

    public init(time: Date, point: GeoPoint, accuracy: Double, speedMps: Double, course: Double?, altitude: Double? = nil) {
        self.time = time
        self.point = point
        self.accuracy = accuracy
        self.speedMps = speedMps
        self.course = course
        self.altitude = altitude
    }

    /// 不可靠的定位（基地台、沒有車速）不列入記錄。
    public init?(fix: VehicleFix) {
        guard fix.isReliable, fix.speedMps.isFinite, fix.point.lat.isFinite, fix.point.lon.isFinite,
              fix.timestamp.timeIntervalSince1970.isFinite else { return nil }
        let course = fix.course.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.init(time: fix.timestamp, point: fix.point, accuracy: fix.horizontalAccuracy,
                  speedMps: fix.speedMps, course: course)
    }
}

/// 路線記錄的檔案格式：每點一列 CSV，邊騎邊附加，App 中途被結束也只會少最後幾秒。
/// 2026-12-22 起多第 7 欄氣壓相對高度；之前的檔案只有 6 欄，照樣讀得到。
public enum RideLog {
    public static let header = "time,lat,lon,accuracy,speed,course,alt"

    public static func row(_ p: RidePoint) -> String {
        let course = p.course.map { String(format: "%.1f", $0) } ?? ""
        let altitude = p.altitude.flatMap { $0.isFinite ? String(format: "%.2f", $0) : nil } ?? ""
        return String(format: "%.2f,%.6f,%.6f,%.1f,%.2f,", p.time.timeIntervalSince1970,
                      p.point.lat, p.point.lon, p.accuracy, p.speedMps) + course + "," + altitude
    }

    /// 標頭、壞列、最後被截斷的列和時間沒有往前的列都跳過。
    public static func points(from text: String) -> [RidePoint] {
        var out: [RidePoint] = []
        // 每列都以換行結束；最後沒有換行的那一列可能只寫到一半，不採用。
        let complete = text.lastIndex(where: \.isNewline).map { text[..<$0] } ?? ""
        for line in complete.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: ",", omittingEmptySubsequences: false)
            guard f.count == 6 || f.count == 7 else { continue }
            let n = f.prefix(5).compactMap { Double($0) }
            guard n.count == 5, n.allSatisfy(\.isFinite), abs(n[1]) <= 90, abs(n[2]) <= 180, n[4] >= 0 else { continue }
            let course = Double(f[5])
            guard f[5].isEmpty || course?.isFinite == true else { continue }
            let altitude = f.count == 7 ? Double(f[6]) : nil
            guard f.count == 6 || f[6].isEmpty || altitude?.isFinite == true else { continue }
            let time = Date(timeIntervalSince1970: n[0])
            if let last = out.last, time <= last.time { continue }
            out.append(RidePoint(time: time, point: GeoPoint(lat: n[1], lon: n[2]),
                                 accuracy: n[3], speedMps: n[4], course: course, altitude: altitude))
        }
        return out
    }

    /// 經過時間：「12:34」，超過一小時「1:02:03」。
    /// 路線在 `from`～`to` 之間的那一段，頭尾依時間內插，地圖畫快速道路・高架用。
    /// 點要依時間排序；區間和路線沒有重疊時回傳空陣列。
    public static func slice(_ points: [RidePoint], from: Date, to: Date) -> [GeoPoint] {
        guard from <= to, let first = points.first, let last = points.last,
              from <= last.time, to >= first.time else { return [] }
        func position(at time: Date) -> GeoPoint {
            guard let after = points.firstIndex(where: { $0.time >= time }) else { return last.point }
            guard after > 0 else { return points[after].point }
            let a = points[after - 1], b = points[after]
            let span = b.time.timeIntervalSince(a.time)
            let f = span > 0 ? time.timeIntervalSince(a.time) / span : 1
            return GeoPoint(lat: a.point.lat + (b.point.lat - a.point.lat) * f,
                            lon: a.point.lon + (b.point.lon - a.point.lon) * f)
        }
        let start = max(from, first.time), end = min(to, last.time)
        var result = [position(at: start)]
        result += points.filter { $0.time > start && $0.time < end }.map(\.point)
        if end > start { result.append(position(at: end)) }
        return result
    }

    public static func clock(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(min(seconds, 359_999))) : 0
        let (h, m, s) = (total / 3_600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// 一趟記錄的結果。
public struct RideSummary: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var distanceMeters: Double
    /// 真的在走的時間，不含停等。
    public var movingSeconds: Double
    public var maxSpeedKmh: Double
    /// G 值由 GPS 推算，約 3 秒平均；nil 表示可用的定位不夠。
    public var maxAccelerationG: Double?
    public var maxBrakingG: Double?
    public var maxCorneringG: Double?
    /// 走在國道／快速道路／高架上的幾段；騎完後在背景算，還沒算（或舊版算的）是 nil 或版本不符。
    public var expressways: ExpresswayAnalysis?
    /// 結束記錄時選的車種；2026-12-28 之前的紀錄沒有存。
    public var vehicle: VehicleMode?
    /// 機車的最大傾角，算的時機和 `expressways` 相同；汽車和舊紀錄沒有。
    public var lean: LeanAnalysis?

    public init(start: Date, end: Date, distanceMeters: Double, movingSeconds: Double, maxSpeedKmh: Double,
                maxAccelerationG: Double? = nil, maxBrakingG: Double? = nil, maxCorneringG: Double? = nil,
                expressways: ExpresswayAnalysis? = nil, vehicle: VehicleMode? = nil, lean: LeanAnalysis? = nil) {
        self.start = start
        self.end = end
        self.distanceMeters = distanceMeters
        self.movingSeconds = movingSeconds
        self.maxSpeedKmh = maxSpeedKmh
        self.maxAccelerationG = maxAccelerationG
        self.maxBrakingG = maxBrakingG
        self.maxCorneringG = maxCorneringG
        self.expressways = expressways
        self.vehicle = vehicle
        self.lean = lean
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    /// 行進中的平均車速，停等不算。
    public var averageMovingSpeedKmh: Double? {
        movingSeconds > 0 ? SpeedUnit.kmh(fromMps: distanceMeters / movingSeconds) : nil
    }
}

/// 逐點累計一趟的統計。
///
/// G 值不用加速度計：機車震動大，手機放口袋時方向也不固定。改由車速變化（加速、煞車）和
/// 車速 × 轉向速度（過彎）推算，和手機怎麼擺無關。2026-12-05～06 兩支手機同趟核對，加速、煞車、過彎最大值都相差 0.1 G 以內；
/// 取約 3 秒平均可濾掉 GPS 單點跳動，代價是瞬間急煞會偏低。
public struct RideStatistics: Sendable {
    /// 定位約每秒一筆；相鄰超過這個間隔就當作中斷（隧道等）。
    private static let maximumInterval: TimeInterval = 2.6
    /// 兩點都低於這個車速當作停著，距離和行進時間都不算。
    private static let movingMps = 1.0
    private static let corneringMps = SpeedUnit.mps(fromKmh: 20)
    private static let maximumAccuracyForG = 20.0
    /// 一秒內車速變化超過這個 G 值不是真的加減速，是 GPS 跳動。
    private static let implausibleG = 1.2
    private static let standardGravity = 9.80665

    private let start: Date
    private var recent: [RidePoint] = []
    private var distance = 0.0
    private var moving: TimeInterval = 0
    private var maxSpeed = 0.0
    private var longitudinal = SmoothedPeak()
    private var lateral = SmoothedPeak()

    public init(start: Date) {
        self.start = start
    }

    public mutating func add(_ point: RidePoint) {
        guard let last = recent.last else {
            recent = [point]
            return
        }
        guard point.time > last.time else { return }
        let step = Self.step(from: last, to: point)
        distance += step.distance
        if step.isMoving { moving += point.time.timeIntervalSince(last.time) }
        if step.confirmsSpeed { maxSpeed = max(maxSpeed, last.speedMps, point.speedMps) }
        recent.append(point)
        if recent.count > 3 { recent.removeFirst() }
        if recent.count == 3 { addForces(recent[0], recent[1], recent[2]) }
    }

    /// 相鄰兩點之間；回放用同一套規則，里程和最高車速才會和摘要一樣。
    struct Step {
        var distance = 0.0
        /// 算進行進時間。
        var isMoving = false
        /// 定位沒有中斷。
        var isContinuous: Bool
        /// 最高車速要有相鄰的點佐證，避免單點跳動。
        var confirmsSpeed: Bool
    }

    static func step(from last: RidePoint, to point: RidePoint) -> Step {
        let interval = point.time.timeIntervalSince(last.time)
        let distance = GeoMath.distance(last.point, point.point)
        let continuous = interval <= maximumInterval
        let rolling = max(last.speedMps, point.speedMps) >= movingMps
        var step = Step(isContinuous: continuous,
                        confirmsSpeed: continuous && abs(point.speedMps - last.speedMps) <= SpeedUnit.mps(fromKmh: 15))
        if continuous {
            // 停等時定位會漂移，兩點都幾乎不動就不算。
            if rolling {
                step.distance = distance
                step.isMoving = true
            }
        } else if rolling || distance > max(100, last.accuracy + point.accuracy) {
            // 隧道等失聯後補上直線距離；前後都停著、只差幾十公尺是漂移。
            step.distance = distance
            step.isMoving = distance / interval >= movingMps
        }
        return step
    }

    private mutating func addForces(_ a: RidePoint, _ m: RidePoint, _ b: RidePoint) {
        let interval = b.time.timeIntervalSince(a.time)
        guard interval > 1.5, interval < Self.maximumInterval,
              max(a.accuracy, m.accuracy, b.accuracy) <= Self.maximumAccuracyForG,
              Self.isPlausible(a, m), Self.isPlausible(m, b) else { return }
        longitudinal.add((b.speedMps - a.speedMps) / interval / Self.standardGravity, at: m.time)
        // 低速時 GPS 的行進方向不準，不算過彎。
        guard min(a.speedMps, m.speedMps, b.speedMps) > Self.corneringMps,
              let from = a.course, m.course != nil, let to = b.course else { return }
        let turn = GeoMath.normalize(to - from + 180) - 180
        lateral.add(m.speedMps * GeoMath.rad(turn) / interval / Self.standardGravity, at: m.time)
    }

    private static func isPlausible(_ a: RidePoint, _ b: RidePoint) -> Bool {
        abs(b.speedMps - a.speedMps) <= implausibleG * standardGravity * b.time.timeIntervalSince(a.time)
    }

    public func summary(end: Date) -> RideSummary {
        RideSummary(start: start, end: end, distanceMeters: distance, movingSeconds: moving,
                    maxSpeedKmh: SpeedUnit.kmh(fromMps: maxSpeed),
                    maxAccelerationG: longitudinal.maximum.map { max(0, $0) },
                    maxBrakingG: longitudinal.minimum.map { max(0, -$0) },
                    maxCorneringG: lateral.maximum.flatMap { high in lateral.minimum.map { max(abs(high), abs($0)) } })
    }

    /// 連續三個值的平均，記住最大和最小。
    private struct SmoothedPeak: Sendable {
        private var values: [Double] = []
        private var lastTime: Date?
        private(set) var maximum: Double?
        private(set) var minimum: Double?

        mutating func add(_ value: Double, at time: Date) {
            if let lastTime, time.timeIntervalSince(lastTime) > 1.6 { values.removeAll() }
            lastTime = time
            values.append(value)
            if values.count > 3 { values.removeFirst() }
            guard values.count == 3 else { return }
            let mean = values.reduce(0, +) / 3
            maximum = max(maximum ?? mean, mean)
            minimum = min(minimum ?? mean, mean)
        }
    }
}

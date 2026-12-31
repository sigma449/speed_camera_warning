import Foundation

/// 一趟的最大傾角（只有機車才算），存在路線記錄的摘要 JSON 裡。
public struct LeanAnalysis: Codable, Equatable, Sendable {
    /// 算法或門檻改了就加一；原始感測器資料還在的紀錄會重算。
    /// 2：加上每秒一筆的傾角（回放用），最大傾角的算法沒變。
    /// 3：第一次用實車資料修正：停著裝卸手機不再當成口袋、GPS 忽快忽慢不再當成對不上、慢速也算。
    public static let currentVersion = 3

    /// 數字怎麼來的，畫面照這個說明。
    public enum Method: String, Codable, Sendable {
        /// 手機固定在車上，用陀螺儀。
        case gyroscope
        /// 有幾段手機可能在口袋，那幾段用 GPS。
        case mixed
        /// 有幾段陀螺儀資料不夠，那幾段用 GPS。
        case partial
        /// 手機可能放在口袋，全部用 GPS。
        case pocket
        /// 直行的時間太短，來不及校正，用 GPS。
        case tooShort
        /// 沒有陀螺儀資料，用 GPS。
        case noSensor
    }

    /// 某一側傾角最大的那一刻。
    public struct Peak: Codable, Equatable, Sendable {
        public var degrees: Double
        public var time: Date
        public var speedKmh: Double
        public var point: GeoPoint
        public var course: Double?
        /// 由 GPS 估計，畫面要寫「約」。
        public var isEstimate: Bool

        public init(degrees: Double, time: Date, speedKmh: Double, point: GeoPoint, course: Double?, isEstimate: Bool) {
            self.degrees = degrees
            self.time = time
            self.speedKmh = speedKmh
            self.point = point
            self.course = course
            self.isEstimate = isEstimate
        }
    }

    public var version: Int
    public var method: Method
    /// nil 表示那一側沒有明顯的彎。
    public var left: Peak?
    public var right: Peak?
    /// 每秒一筆，回放用；第 1 版算的結果沒有。
    public var track: LeanTrack?

    public init(version: Int = LeanAnalysis.currentVersion, method: Method, left: Peak?, right: Peak?, track: LeanTrack? = nil) {
        self.version = version
        self.method = method
        self.left = left
        self.right = right
        self.track = track
    }

    public var isCurrent: Bool { version == Self.currentVersion }
}

/// 整趟每秒一筆的傾角，跟著摘要存；一筆一個位元組，兩小時約 7 KB。
public struct LeanTrack: Codable, Equatable, Sendable {
    public struct Value: Equatable, Sendable {
        /// 右傾為正。
        public var degrees: Double
        /// 由 GPS 估計，畫面要寫「約」。
        public var isEstimate: Bool

        public init(degrees: Double, isEstimate: Bool) {
            self.degrees = degrees
            self.isEstimate = isEstimate
        }
    }

    /// 第一筆的時間，整秒。
    public private(set) var start: Date
    /// 低 7 位是角度＋64，最高位 1 表示 GPS 估計；255 是沒有值（停著、低速、收不到定位）。
    private var samples: Data
    private static let missing: UInt8 = 255

    public init(start: Date, values: [Value?]) {
        self.start = start
        samples = Data(values.map { value -> UInt8 in
            guard let value, value.degrees.isFinite else { return Self.missing }
            let degrees = UInt8(max(-63, min(62, value.degrees.rounded())) + 64)
            return value.isEstimate ? degrees | 0x80 : degrees
        })
    }

    public var count: Int { samples.count }

    public subscript(second: Int) -> Value? {
        guard second >= 0, second < samples.count else { return nil }
        let byte = samples[samples.startIndex + second]
        guard byte != Self.missing else { return nil }
        return Value(degrees: Double(byte & 0x7F) - 64, isEstimate: byte & 0x80 != 0)
    }

    /// 前後兩秒內插；只有一邊有值時，用離得比較近的那一秒。
    public func value(at time: Date) -> Value? {
        let x = time.timeIntervalSince(start)
        guard x > -1, x < Double(samples.count) else { return nil }
        let second = Int(x.rounded(.down)), f = x - x.rounded(.down)
        guard let a = self[second], let b = self[second + 1] else { return self[Int(x.rounded())] }
        return Value(degrees: a.degrees + (b.degrees - a.degrees) * f, isEstimate: f < 0.5 ? a.isEstimate : b.isEstimate)
    }
}

/// 騎完之後算傾角：手機固定在車上用陀螺儀，偵測到可能放口袋的那幾段改用 GPS（2026-12-28 使用者選定）。
///
/// - 手機裝的方向不用設定：直行時的重力是「上」，加減速和側傾的方向是「前」。
/// - 傾角：陀螺儀的側傾轉速積分（短時間準），加上「車速 × 轉向速度」在穩定過彎時的關係（長時間準），往前、往後各濾一次再平均。
/// - 固定或口袋：車身過彎、停車時，跟著車的手機看到的重力幾乎不變；放口袋會跟著身體動。
///   以固定為主：有明確跡象才當作口袋，資料不夠的項目不判。
/// - 手機中途裝上手機架時，直行的重力方向會變，分成前後兩種安裝狀態各自校正、各自判斷。
///
/// 門檻先用模擬資料調（2026-12-28），再用一趟兩支手機的實車資料修正（2026-12-31）：兩支的陀螺儀傾角差中位數 0.7 度。
/// 測試用合成騎乘核對和 Python 試算一致。
public enum LeanEstimator {
    typealias Vector = SIMD3<Double>

    static let gravity = 9.80665
    /// 輪胎有寬度，車身要比理論值多傾一點，重機約一成。
    static let tyre = 1.1
    /// 低於這個車速 GPS 的方向不準，不用來估計傾角，也不拿來判斷手機有沒有固定。
    static let ridingMps = SpeedUnit.mps(fromKmh: 20)
    /// 陀螺儀可以算到更慢（路口轉彎）；再慢就分不出是轉龍頭還是傾斜。
    static let slowMps = SpeedUnit.mps(fromKmh: 10)
    /// 相鄰定位超過這個間隔就當作中斷，和 `RideStatistics` 相同。
    static let maximumInterval = 2.6
    /// 積分與穩定過彎關係各占一半的時間（秒）。
    static let blendSeconds = 1.5
    /// 這個角度以下看不出來，不列為最大傾角。
    static let minimumPeakDegrees = 10.0
    /// 另一種算法超過這個秒數才在說明裡提到。
    static let mentionSeconds = 30

    /// 一種安裝狀態的判斷結果。
    enum Verdict: String {
        case fixed, tooShort, gpsMismatch, axisMismatch, movesInCorners, movesWhenStopped, seatChanges, severalSigns
    }

    /// 一種安裝狀態的校正與檢查數字；測試拿來和 Python 試算逐項核對。
    struct Stage {
        /// 這種安裝狀態的時間範圍（從 `Result.origin` 起算的整數秒）。
        var seconds: Range<Int>
        var straightSeconds = 0
        var up: Vector?
        var forward: Vector?
        var forwardError = 99.0
        var axisSpread = 0.0
        /// 傾角夠大、能和 GPS 比的秒數，以及差多少（度）、比例。
        var comparedSeconds = 0
        var gpsDifference = 0.0
        var gpsSlope = 1.0
        /// 過彎時手機看到的重力跟著傾角轉的比例，和扣掉固定比例後剩下的晃動（度）。
        var bendSeconds = 0
        var follow = 0.0
        var cornerMotion = 0.0
        /// 途中停車時手機轉了幾度；每次停車之後左右方向差多少度。
        var stops = 0
        var stopTurn = 0.0
        var seats = 0
        var seatSpread = 0.0
        var verdict = Verdict.tooShort
    }

    struct Result {
        var origin = 0.0
        var delay = 0.0
        var stages: [Stage] = []
        /// 每筆動作資料的傾角（弧度，右傾為正）；沒有值是 nan。
        var lean: [Double] = []
        var analysis: LeanAnalysis
    }

    public static func analyse(points: [RidePoint], motion: [MotionSample]) -> LeanAnalysis {
        run(points: points, motion: motion).analysis
    }

    static func run(points: [RidePoint], motion: [MotionSample]) -> Result {
        let origin = (min(points.first?.time ?? .distantFuture, motion.first?.time ?? .distantFuture)).timeIntervalSince1970.rounded(.down)
        let track = Track(points: points, origin: origin)
        // 手機時間中途被改掉時，太遠的動作資料不用，否則每秒一格會長到放不下
        let start = points.first?.time ?? .distantPast
        let end = min(points.last?.time ?? .distantPast, start.addingTimeInterval(86_400))
        let motion = motion.filter { $0.time >= start.addingTimeInterval(-60) && $0.time <= end.addingTimeInterval(60) }
        guard motion.count >= 10, points.count >= 3 else {
            let estimate = smoothed(track.lean)
            return Result(origin: origin, analysis: analysis(.noSensor, gyroscope: [], estimate: estimate, points: points, track: track))
        }
        return Calculation(points: points, track: track, motion: motion, origin: origin).result()
    }

    // MARK: 結果

    /// 陀螺儀算出的一個傾角，時間已換成 GPS 的時間軸。
    struct Reading {
        var time: Double
        var lean: Double
        var speed: Double
    }

    static func analysis(_ method: LeanAnalysis.Method, gyroscope: [Reading], estimate: [Double], points: [RidePoint],
                         track: Track) -> LeanAnalysis {
        let left = peak(side: -1, gyroscope: gyroscope, estimate: estimate, points: points, track: track)
        let right = peak(side: 1, gyroscope: gyroscope, estimate: estimate, points: points, track: track)
        return LeanAnalysis(method: method, left: left, right: right,
                            track: timeline(gyroscope: gyroscope, estimate: estimate, track: track, left: left, right: right))
    }

    /// 每秒一筆：有陀螺儀就取最接近整秒的那一刻，沒有才用 GPS。
    /// 最大的那一秒改放最大值，回放跳過去時數字才和摘要一樣。
    static func timeline(gyroscope: [Reading], estimate: [Double], track: Track,
                         left: LeanAnalysis.Peak?, right: LeanAnalysis.Peak?) -> LeanTrack? {
        guard let first = track.time.first, let last = track.time.last, last - first <= 86_400 else { return nil }
        let base = first.rounded(.down)
        var values = [LeanTrack.Value?](repeating: nil, count: Int(last.rounded(.up) - base) + 1)
        func slot(_ time: Double) -> Int? {
            let i = Int((time - base).rounded())
            return values.indices.contains(i) ? i : nil
        }
        for i in estimate.indices where estimate[i].isFinite {
            guard let s = slot(track.time[i]) else { continue }
            values[s] = LeanTrack.Value(degrees: GeoMath.deg(estimate[i]), isEstimate: true)
        }
        var nearest = [Double](repeating: .infinity, count: values.count)
        for r in gyroscope where r.lean.isFinite {
            guard let s = slot(r.time) else { continue }
            let offset = abs(r.time - r.time.rounded())
            guard offset < nearest[s] else { continue }
            nearest[s] = offset
            values[s] = LeanTrack.Value(degrees: GeoMath.deg(r.lean), isEstimate: false)
        }
        for (peak, side) in [(left, -1.0), (right, 1.0)] {
            guard let peak, let s = slot(peak.time.timeIntervalSince1970 - track.origin) else { continue }
            values[s] = LeanTrack.Value(degrees: side * peak.degrees, isEstimate: peak.isEstimate)
        }
        return LeanTrack(start: Date(timeIntervalSince1970: track.origin + base), values: values)
    }

    /// 左（side = −1）或右（1）最大的一刻；太小就沒有。
    static func peak(side: Double, gyroscope: [Reading], estimate: [Double], points: [RidePoint], track: Track) -> LeanAnalysis.Peak? {
        var best: (value: Double, time: Double, speed: Double, isEstimate: Bool)?
        for r in gyroscope where r.lean.isFinite && r.lean * side > best?.value ?? 0 {
            best = (r.lean * side, r.time, r.speed, false)
        }
        for i in estimate.indices where estimate[i].isFinite && estimate[i] * side > best?.value ?? 0 {
            best = (estimate[i] * side, track.time[i], track.speed[i], true)
        }
        guard let best, GeoMath.deg(best.value) >= minimumPeakDegrees else { return nil }
        let time = Date(timeIntervalSince1970: track.origin + best.time)
        guard let point = RideLog.slice(points, from: time, to: time).first else { return nil }
        let nearest = points.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
        return LeanAnalysis.Peak(degrees: GeoMath.deg(best.value), time: time, speedKmh: SpeedUnit.kmh(fromMps: best.speed),
                                 point: point, course: nearest?.course, isEstimate: best.isEstimate)
    }

    // MARK: GPS

    /// 每秒一筆的 GPS：車速、前後兩秒的轉向速度與換算的傾角（右為正）；沒有值是 nan。
    struct Track {
        let origin: Double
        var time: [Double] = []
        var speed: [Double] = []
        var turn: [Double] = []
        var lean: [Double] = []

        init(points: [RidePoint], origin: Double) {
            self.origin = origin
            time = points.map { $0.time.timeIntervalSince1970 - origin }
            speed = points.map(\.speedMps)
            turn = points.indices.map { Self.turnRate(points, at: $0) }
            lean = zip(speed, turn).map { atan($0 * $1 / LeanEstimator.gravity) * LeanEstimator.tyre }
        }

        /// 條件和 `RideStatistics` 的 G 值相同：連續、夠準、夠快、車速沒有跳動。
        private static func turnRate(_ p: [RidePoint], at i: Int) -> Double {
            guard i > 0, i + 1 < p.count else { return .nan }
            let (a, m, b) = (p[i - 1], p[i], p[i + 1])
            let interval = b.time.timeIntervalSince(a.time)
            func isPlausible(_ x: RidePoint, _ y: RidePoint) -> Bool {
                abs(y.speedMps - x.speedMps) <= 1.2 * LeanEstimator.gravity * y.time.timeIntervalSince(x.time)
            }
            guard interval > 1.5, interval < LeanEstimator.maximumInterval,
                  max(a.accuracy, m.accuracy, b.accuracy) <= 20,
                  min(a.speedMps, m.speedMps, b.speedMps) > LeanEstimator.ridingMps,
                  isPlausible(a, m), isPlausible(m, b),
                  let from = a.course, m.course != nil, let to = b.course else { return .nan }
            return GeoMath.rad(GeoMath.normalize(to - from + 180) - 180) / interval
        }

        /// 依時間內插（`times` 要由小到大）；前後兩點有一個沒有值、相隔太久或超出範圍就是 nan。
        func sample(_ values: [Double], at times: [Double]) -> [Double] {
            guard time.count >= 2 else { return times.map { _ in .nan } }
            var next = 1
            return times.map { x -> Double in
                while next < time.count - 1, time[next] <= x { next += 1 }
                let i = next - 1
                guard x >= time[0], x <= time[time.count - 1], time[next] - time[i] <= LeanEstimator.maximumInterval else { return .nan }
                return values[i] + (values[next] - values[i]) * (x - time[i]) / (time[next] - time[i])
            }
        }
    }

    // MARK: 小工具

    static func unit(_ v: Vector) -> Vector { v / max((v * v).sum().squareRoot(), 1e-12) }
    static func dot(_ a: Vector, _ b: Vector) -> Double { (a * b).sum() }
    static func length(_ v: Vector) -> Double { (v * v).sum().squareRoot() }
    static func cross(_ a: Vector, _ b: Vector) -> Vector {
        Vector(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
    /// 兩個單位向量的夾角（度）。
    static func angle(_ a: Vector, _ b: Vector) -> Double { GeoMath.deg(acos(max(-1, min(1, dot(a, b))))) }

    static func mean(_ x: [Double]) -> Double { x.isEmpty ? 0 : x.reduce(0, +) / Double(x.count) }
    static func deviation(_ x: [Double]) -> Double {
        let m = mean(x)
        return mean(x.map { ($0 - m) * ($0 - m) }).squareRoot()
    }
    static func median(_ x: [Double]) -> Double {
        guard !x.isEmpty else { return 0 }
        let s = x.sorted()
        return (s[(s.count - 1) / 2] + s[s.count / 2]) / 2
    }
    static func average(_ v: [Vector]) -> Vector { v.isEmpty ? .zero : v.reduce(Vector.zero, +) / Double(v.count) }

    /// 前後各一筆、1:2:1 加權：濾掉單點跳動。缺任何一筆就是 nan。
    static func smoothed(_ x: [Double]) -> [Double] {
        x.indices.map { i -> Double in
            i > 0 && i + 1 < x.count ? (x[i - 1] + 2 * x[i] + x[i + 1]) / 4 : .nan
        }
    }

    /// 只知道車身垂直軸的轉速時：v × ω ÷ g = tan(φ ÷ 1.1) × cos φ，反查傾角 φ；最多 60 度。
    static func steadyLean(_ value: Double) -> Double {
        let size = abs(value)
        guard let next = steadyTable.firstIndex(where: { size <= $0 }) else { return copysign(GeoMath.rad(60), value) }
        guard next > 0 else { return 0 }
        let low = steadyTable[next - 1]
        return copysign(GeoMath.rad(Double(next - 1) + (size - low) / (steadyTable[next] - low)), value)
    }
    private static let steadyTable: [Double] = (0...60).map {
        let lean = GeoMath.rad(Double($0))
        return tan(lean / tyre) * cos(lean)
    }
}

private extension Double {
    /// nan 當作沒有值，換成 `other`。
    func or(_ other: Double) -> Double { isNaN ? other : self }
}

// MARK: 計算過程

private extension LeanEstimator {
    struct Calculation {
        let points: [RidePoint]
        let track: Track
        let motion: [MotionSample]
        let origin: Double
        /// 每筆動作資料的時間（從 origin 起算的秒數）。
        let time: [Double]
        /// 以下每秒一格，第 0 格是 `firstSecond`。資料不到 6 筆的那一秒是 nan。
        let firstSecond: Int
        let rotation: [Vector]
        let acceleration: [Vector]
        let isFull: [Bool]
        let spin: [Double]
        let centers: [Double]

        init(points: [RidePoint], track: Track, motion: [MotionSample], origin: Double) {
            self.points = points
            self.track = track
            self.motion = motion
            self.origin = origin
            let time = motion.map { $0.time.timeIntervalSince1970 - origin }
            let first = Int(time[0].rounded(.down))
            let count = Int(time[time.count - 1].rounded(.down)) - first + 1
            var w = [Vector](repeating: .zero, count: count)
            var a = w
            var n = [Double](repeating: 0, count: count)
            for (sample, t) in zip(motion, time) {
                let i = Int(t.rounded(.down)) - first
                w[i] += sample.rotation
                a[i] += sample.acceleration
                n[i] += 1
            }
            let missing = Vector(repeating: .nan)
            let rotation = zip(w, n).map { total, count -> Vector in count >= 6 ? total / count : missing }
            self.time = time
            self.rotation = rotation
            firstSecond = first
            isFull = n.map { $0 >= 6 }
            acceleration = zip(a, n).map { total, count -> Vector in count >= 6 ? total / count : missing }
            spin = rotation.map(LeanEstimator.length)
            centers = (0..<count).map { Double(first + $0) + 0.5 }
        }

        var count: Int { centers.count }

        /// 每秒的騎乘狀態，以及依停車和手機方向切出的安裝狀態。
        struct Layout {
            /// GPS 比實際慢幾秒。
            var delay = 0.0
            var speed: [Double] = []
            var lean: [Double] = []
            var acceleration: [Double] = []
            /// 直行（可以在加減速）。
            var isStraight: [Bool] = []
            var isStopped: [Bool] = []
            /// 每次停車（或資料中斷）滿 3 秒就分段。
            var parts: [Range<Int>] = []
            /// 每段裡等速直行的那幾秒。
            var calm: [[Int]] = []
            var stages: [Group] = []
        }

        struct Group {
            /// 有足夠直行可以認方向的分段。
            var parts: [Int] = []
            var sum = Vector.zero
            var first = 0
            var last = 0
        }

        /// `delay`：GPS 比實際慢幾秒。
        func layout(delay: Double) -> Layout {
            var out = Layout(delay: delay)
            let shifted = centers.map { $0 + delay }
            out.speed = track.sample(track.speed, at: shifted)
            out.lean = track.sample(track.lean, at: shifted)
            let (v, lean) = (out.speed, out.lean)
            out.acceleration = v.indices.map { i -> Double in i > 0 && i + 1 < count ? (v[i + 1] - v[i - 1]) / 2 : .nan }
            let level = GeoMath.rad(3), near = GeoMath.rad(5)
            let base = (0..<count).map { i -> Bool in
                isFull[i] && v[i].or(0) > LeanEstimator.ridingMps && abs(lean[i].or(9)) < level
            }
            // 震動大的手機架，直行時的轉速本來就比較大
            let usual = LeanEstimator.median(spin.indices.filter { base[$0] }.map { spin[$0] })
            let quiet = max(0.10, 1.5 * usual)
            out.isStraight = (0..<count).map { i -> Bool in
                guard base[i], spin[i] < quiet, abs(out.acceleration[i].or(99)) < 6 else { return false }
                let before = i == 0 ? 0 : lean[i - 1].or(0)
                let after = i + 1 == count ? 0 : lean[i + 1].or(0)
                return abs(before) < near && abs(after) < near
            }
            out.isStopped = (0..<count).map { i -> Bool in isFull[i] && v[i].or(9) < 1 }
            var start = 0, run = 0
            for i in 0..<count {
                run = out.isStopped[i] || !isFull[i] ? run + 1 : 0
                if run == 3 {
                    out.parts.append(start..<i)
                    start = i
                }
            }
            out.parts.append(start..<count)
            let cruising = SpeedUnit.mps(fromKmh: 30)
            out.calm = out.parts.map { part -> [Int] in
                part.filter { i -> Bool in out.isStraight[i] && v[i] > cruising && abs(out.acceleration[i]) < 0.5 }
            }
            // 直行時手機看到的重力方向換過 12 度以上，就是換了位置
            for (index, seconds) in out.calm.enumerated() where seconds.count >= 5 {
                let sum = seconds.reduce(Vector.zero) { $0 + acceleration[$1] }
                if let last = out.stages.last, LeanEstimator.angle(LeanEstimator.unit(sum), LeanEstimator.unit(last.sum)) <= 12 {
                    out.stages[out.stages.count - 1].parts.append(index)
                    out.stages[out.stages.count - 1].sum += sum
                } else {
                    out.stages.append(Group(parts: [index], sum: sum))
                }
            }
            if out.stages.isEmpty { out.stages = [Group()] }
            for i in out.stages.indices {
                out.stages[i].first = i == 0 ? 0 : out.stages[i].parts[0]
                out.stages[i].last = i + 1 == out.stages.count ? out.parts.count - 1 : out.stages[i + 1].parts[0] - 1
            }
            return out
        }

        func seconds(of group: Group, in layout: Layout) -> Range<Int> {
            layout.parts[group.first].lowerBound..<layout.parts[group.last].upperBound
        }

        /// 三個軸各自取中位數：直行時的轉速就是陀螺儀的零點誤差。
        func bias(_ seconds: [Int]) -> Vector {
            Vector(LeanEstimator.median(seconds.map { rotation[$0].x }), LeanEstimator.median(seconds.map { rotation[$0].y }),
                   LeanEstimator.median(seconds.map { rotation[$0].z }))
        }

        /// GPS 的方向比陀螺儀慢多少：0.25 秒一格，找轉向速度最吻合的；彎不夠多就用常見的 0.5 秒。
        func gpsDelay(_ layout: Layout) -> Double {
            var yaw = [Double](repeating: .nan, count: count)
            for group in layout.stages {
                let range = seconds(of: group, in: layout)
                let straight = range.filter { layout.isStraight[$0] }
                guard straight.count >= 15 else { continue }
                let up = -LeanEstimator.unit(LeanEstimator.average(straight.map { acceleration[$0] }))
                let zero = bias(straight)
                let turn = range.map { -LeanEstimator.dot(rotation[$0] - zero, up) }
                for (i, value) in zip(range, LeanEstimator.smoothed(turn)) { yaw[i] = value }
            }
            var best: (error: Double, delay: Double)?
            for step in -2...8 {
                let delay = Double(step) * 0.25
                let gps = track.sample(track.turn, at: centers.map { $0 + delay })
                let usable = gps.indices.filter { gps[$0].isFinite && yaw[$0].isFinite }
                guard usable.count >= 20, usable.filter({ abs(gps[$0]) > 0.1 }).count >= 10 else { continue }
                let error = LeanEstimator.mean(usable.map { abs(gps[$0] - yaw[$0]) })
                if error < best?.error ?? .infinity { best = (error, delay) }
            }
            return best?.delay ?? 0.5
        }

        func result() -> Result {
            var layout = self.layout(delay: 0.5)
            let delay = gpsDelay(layout)
            if delay != 0.5 { layout = self.layout(delay: delay) }
            let speed = track.sample(track.speed, at: time.map { $0 + delay })
            var lean = [Double](repeating: .nan, count: time.count)
            var steady = lean
            let stages = layout.stages.map { self.stage($0, layout, speed: speed, lean: &lean, steady: &steady) }

            let readings = self.readings(stages, lean: lean, steady: steady, speed: speed, delay: delay)
            var estimate = LeanEstimator.smoothed(track.lean)
            var used: (gyroscope: Int, pocket: Int, short: Int, missing: Int) = (0, 0, 0, 0)
            for i in track.time.indices {
                let second = Int((track.time[i] - delay).rounded(.down))
                let slot = second - firstSecond
                let riding = track.speed[i] > LeanEstimator.ridingMps
                guard isFull.indices.contains(slot), isFull[slot], let stage = stages.first(where: { $0.seconds.contains(second) }) else {
                    if riding { used.missing += 1 }
                    continue
                }
                switch stage.verdict {
                case .fixed:
                    estimate[i] = .nan
                    if riding { used.gyroscope += 1 }
                case .tooShort: if riding { used.short += 1 }
                default: if riding { used.pocket += 1 }
                }
            }
            let method: LeanAnalysis.Method
            if used.gyroscope > 0 {
                method = used.pocket >= LeanEstimator.mentionSeconds ? .mixed
                    : used.missing + used.short >= LeanEstimator.mentionSeconds ? .partial : .gyroscope
            } else if used.pocket > 0 {
                method = .pocket
            } else {
                method = used.short > 0 && used.short >= used.missing ? .tooShort : .noSensor
            }
            return Result(origin: origin, delay: delay, stages: stages, lean: lean,
                          analysis: LeanEstimator.analysis(method, gyroscope: readings, estimate: estimate, points: points, track: track))
        }

        // MARK: 一種安裝狀態

        /// 校正手機方向、算出這段的傾角（寫進 `lean`；只看轉向速度的寫進 `steady`），並檢查手機有沒有自己在動。
        func stage(_ group: Group, _ layout: Layout, speed: [Double], lean: inout [Double], steady: inout [Double]) -> Stage {
            let range = seconds(of: group, in: layout)
            var out = Stage(seconds: (firstSecond + range.lowerBound)..<(firstSecond + range.upperBound))
            let straight = range.filter { layout.isStraight[$0] }
            out.straightSeconds = straight.count
            guard straight.count >= 15 else { return out }

            // 直行時：加速度 = −上 −（加速 ÷ g）× 前。對加速做迴歸，截距是「上」、斜率是「前」
            let push = straight.map { layout.acceleration[$0] / LeanEstimator.gravity }
            let meanPush = LeanEstimator.mean(push)
            let meanPull = LeanEstimator.average(straight.map { acceleration[$0] })
            let variance = LeanEstimator.mean(push.map { ($0 - meanPush) * ($0 - meanPush) })
            var slope = Vector.zero
            for (i, p) in zip(straight, push) { slope += (acceleration[i] - meanPull) * (p - meanPush) }
            slope /= Double(straight.count) * max(variance, 1e-9)
            let up = -LeanEstimator.unit(variance > 0.03 * 0.03 ? meanPull - slope * meanPush : meanPull)
            let zero = bias(straight)

            var candidates: [(axis: Vector, error: Double)] = []
            // 一、加減速的方向
            let forward = -(slope - LeanEstimator.dot(slope, up) * up)
            let strength = LeanEstimator.length(forward)
            if strength > 0.35 {
                let side = LeanEstimator.cross(up, LeanEstimator.unit(forward))
                let left = zip(straight, push).map { i, p in
                    LeanEstimator.dot(acceleration[i] - meanPull - slope * (p - meanPush), side)
                }
                let error = LeanEstimator.deviation(left) / (Double(straight.count) / 3 * variance).squareRoot() / strength
                candidates.append((LeanEstimator.unit(forward), max(error, GeoMath.rad(2))))
            }
            // 水平面上的轉速（扣掉轉向）
            func level(_ i: Int) -> Vector {
                let w = rotation[i] - zero
                return w - LeanEstimator.dot(w, up) * up
            }
            // 二、側傾時繞著「前」轉：和 GPS 傾角的變化對
            var rolling: [(rate: Double, spin: Vector)] = []
            for i in range where isFull[i] && i > 0 && i + 1 < count {
                let rate = (layout.lean[i + 1] - layout.lean[i - 1]) / 2
                if abs(rate) >= GeoMath.rad(4) { rolling.append((rate: rate, spin: level(i))) }
            }
            if rolling.count >= 10 {
                var total = 0.0, fit = Vector.zero, left = 0.0
                for r in rolling {
                    total += r.rate * r.rate
                    fit += r.spin * r.rate
                }
                fit /= total
                for r in rolling {
                    let d = r.spin - fit * r.rate
                    left += LeanEstimator.dot(d, d)
                }
                let error = (left / Double(rolling.count) / total).squareRoot() / max(LeanEstimator.length(fit), 1e-6)
                candidates.append((LeanEstimator.unit(fit), max(error, GeoMath.rad(4))))
            }
            // 三、過彎時傾著轉，轉速有一部分落在橫軸
            let turning = range.filter { isFull[$0] && abs(layout.lean[$0].or(0)) > GeoMath.rad(10) }.map(level)
            if turning.count >= 10 {
                let side = -turning.reduce(Vector.zero, +)
                let axis = LeanEstimator.cross(LeanEstimator.unit(side), up)
                let spread = LeanEstimator.deviation(turning.map { LeanEstimator.dot($0, axis) })
                let error = spread / (Double(turning.count) / 2).squareRoot()
                    / max(LeanEstimator.length(side) / Double(turning.count), 1e-6)
                candidates.append((LeanEstimator.unit(axis), max(error, GeoMath.rad(6))))
            }
            candidates.removeAll { $0.error >= GeoMath.rad(30) }
            out.up = up
            if !candidates.isEmpty {
                // 越準的方法權重越大
                var sum = Vector.zero, weights = 0.0
                for c in candidates {
                    let weight = 1 / (c.error * c.error)
                    sum += c.axis * weight
                    weights += weight
                }
                let axis = LeanEstimator.unit(sum)
                out.forward = axis
                out.forwardError = GeoMath.deg(1 / weights.squareRoot())
                out.axisSpread = candidates.filter { $0.error < GeoMath.rad(15) }.map { LeanEstimator.angle($0.axis, axis) }.max() ?? 0
            }
            // 「前」不夠準時只用穩定過彎的關係，不積分
            let axis = out.forwardError < 20 ? out.forward : nil

            let low = index(of: Double(out.seconds.lowerBound)), high = index(of: Double(out.seconds.upperBound))
            for i in low..<high {
                let turn = LeanEstimator.dot(motion[i].rotation - zero, up)
                steady[i] = LeanEstimator.steadyLean(-speed[i].or(0) * turn / LeanEstimator.gravity)
            }
            let phi = solve(low..<high, up: up, forward: axis, zero: zero, speed: speed, steady: Array(steady[low..<high]))
            for i in low..<high { lean[i] = speed[i].isFinite ? phi[i - low] : .nan }

            check(&out, group, layout, range: range, straight: straight, axis: axis, lean: lean, samples: low..<high)
            out.verdict = LeanEstimator.verdict(out)
            return out
        }

        /// 第一筆時間不早於 `second` 的動作資料。
        private func index(of second: Double) -> Int {
            var low = 0, high = time.count
            while low < high {
                let middle = (low + high) / 2
                if time[middle] < second { low = middle + 1 } else { high = middle }
            }
            return low
        }

        /// 一段動作資料的傾角（弧度）。`forward` 是 nil 時只用穩定過彎的關係。
        private func solve(_ range: Range<Int>, up: Vector, forward: Vector?, zero: Vector, speed: [Double],
                           steady: [Double]) -> [Double] {
            guard let forward else { return moving(steady) }
            let spin = range.map { motion[$0].rotation - zero }
            let v = range.map { speed[$0].or(0) }
            let turn = spin.map { LeanEstimator.dot($0, up) }
            let roll = spin.map { LeanEstimator.dot($0, forward) }
            let side = LeanEstimator.cross(up, forward)
            let steps = range.map { i -> Double in i == range.lowerBound ? 0 : time[i] - time[i - 1] }
            let rough = fuse(steady, roll, steps)
            // 知道大概的傾角後，把兩個軸的轉速合成真正的轉向速度，傾角大時才不會放大誤差
            let better = rough.indices.map { i -> Double in
                let rate = -(turn[i] * cos(rough[i]) + LeanEstimator.dot(spin[i], side) * sin(rough[i]))
                return atan(v[i] * rate / LeanEstimator.gravity) * LeanEstimator.tyre
            }
            return fuse(better, roll, steps)
        }

        /// 側傾轉速積分（短時間準）加上穩定過彎的關係（長時間準），往前、往後各濾一次再平均。資料中斷超過 1 秒就重來。
        private func fuse(_ steady: [Double], _ roll: [Double], _ steps: [Double]) -> [Double] {
            var forward = steady, backward = steady
            func weight(_ step: Double) -> Double { LeanEstimator.blendSeconds / (LeanEstimator.blendSeconds + max(step, 0.1)) }
            for i in steady.indices.dropFirst() where steps[i] <= 1 {
                let k = weight(steps[i])
                forward[i] = k * (forward[i - 1] + roll[i] * steps[i]) + (1 - k) * steady[i]
            }
            for i in steady.indices.dropLast().reversed() where steps[i + 1] <= 1 {
                let k = weight(steps[i + 1])
                backward[i] = k * (backward[i + 1] - roll[i + 1] * steps[i + 1]) + (1 - k) * steady[i]
            }
            return zip(forward, backward).map { ($0 + $1) / 2 }
        }

        private func moving(_ x: [Double]) -> [Double] {
            x.indices.map { i -> Double in LeanEstimator.mean(Array(x[max(0, i - 2)...min(x.count - 1, i + 2)])) }
        }

        // MARK: 手機有沒有自己在動

        private func check(_ out: inout Stage, _ group: Group, _ layout: Layout, range: Range<Int>, straight: [Int],
                           axis: Vector?, lean: [Double], samples: Range<Int>) {
            guard let up = out.up else { return }
            // 每秒平均的傾角；下標從 range 的第一秒起算
            var sum = [Double](repeating: 0, count: range.count), n = sum
            for i in samples where lean[i].isFinite {
                let slot = Int(time[i].rounded(.down)) - firstSecond - range.lowerBound
                sum[slot] += lean[i]
                n[slot] += 1
            }
            let phi = LeanEstimator.smoothed(zip(sum, n).map { total, count -> Double in count >= 6 ? total / count : .nan })
            func phiAt(_ second: Int) -> Double { phi[second - range.lowerBound] }

            // 有的手機 GPS 方向忽快忽慢（iPhone 7 高速時慢 1～2 秒）：往後挪著比，取最吻合的那個
            for step in 0..<5 {
                let gps = step == 0 ? layout.lean : track.sample(track.lean, at: centers.map { $0 + layout.delay + Double(step) * 0.5 })
                let compared = range.filter { i -> Bool in
                    let own = phiAt(i)
                    guard gps[i].isFinite, own.isFinite, layout.speed[i].or(0) > SpeedUnit.mps(fromKmh: 25) else { return false }
                    return max(abs(gps[i]), abs(own)) > GeoMath.rad(10)
                }
                guard compared.count >= (step == 0 ? 1 : 15) else { continue }
                let difference = GeoMath.deg(LeanEstimator.median(compared.map { abs(phiAt($0) - gps[$0]) }) * 1.48)
                guard out.comparedSeconds == 0 || difference < out.gpsDifference else { continue }
                var product = 0.0, size = 0.0
                for i in compared {
                    product += phiAt(i) * gps[i]
                    size += gps[i] * gps[i]
                }
                out.comparedSeconds = compared.count
                out.gpsDifference = difference
                out.gpsSlope = product / size
            }

            if let axis {
                // 跟著車的手機，過彎時看到的重力（含離心力）幾乎不會往旁邊偏
                let side = LeanEstimator.cross(up, axis)
                let tilt = range.map { i -> Double in
                    atan2(-LeanEstimator.dot(acceleration[i], side), -LeanEstimator.dot(acceleration[i], up))
                }
                let smooth = tilt.indices.map { i -> Double in
                    i > 0 && i + 1 < tilt.count ? (tilt[i - 1] + tilt[i] + tilt[i + 1]) / 3 : .nan
                }
                func tiltAt(_ second: Int) -> Double { smooth[second - range.lowerBound] }
                let still = straight.map(tiltAt).filter(\.isFinite)
                let center = LeanEstimator.median(still)
                let shake = LeanEstimator.median(still.map { abs($0 - center) }) * 1.48
                // 只看騎乘中：停著裝上、拿下手機時晃得很大，不是過彎（2026-12-31 實車因此整趟被當成口袋）
                let bends = range.filter {
                    layout.speed[$0].or(0) > LeanEstimator.ridingMps && tiltAt($0).isFinite && abs(phiAt($0).or(0)) > GeoMath.rad(12)
                }
                out.bendSeconds = bends.count
                if !bends.isEmpty {
                    var product = 0.0, size = 0.0, rest = 0.0
                    for i in bends {
                        product += tiltAt(i) * phiAt(i)
                        size += phiAt(i) * phiAt(i)
                    }
                    let follow = product / size
                    for i in bends { rest += (tiltAt(i) - follow * phiAt(i)) * (tiltAt(i) - follow * phiAt(i)) }
                    rest /= Double(bends.count)
                    out.follow = follow
                    out.cornerMotion = GeoMath.deg(max(0, rest - shake * shake).squareRoot())
                }
                let seats = group.parts.map { part -> Double in
                    GeoMath.deg(LeanEstimator.mean(layout.calm[part].map { tilt[$0 - range.lowerBound] }))
                }
                out.seats = seats.count
                out.seatSpread = LeanEstimator.deviation(seats)
            }

            // 途中停車：前後都要有在騎。出發前才裝上、到了拿下來的那次不算
            func rode(_ part: Int) -> Bool { layout.parts[part].contains { layout.speed[$0].or(0) > LeanEstimator.ridingMps } }
            var turned: [Double] = []
            for part in (group.first..<group.last).map({ $0 + 1 }) where rode(part) && rode(part - 1) {
                let still = layout.parts[part].filter { layout.isStopped[$0] }
                guard still.count >= 3 else { continue }
                turned.append(LeanEstimator.angle(LeanEstimator.unit(LeanEstimator.average(still.map { acceleration[$0] })), -up))
            }
            turned.sort()
            out.stops = turned.count
            out.stopTurn = turned.isEmpty ? 0 : turned[(turned.count - 1) / 2]
        }

        // MARK: 給使用者看的傾角

        /// 固定的那幾段：平均約半秒，超過 15 度的還要 GPS 前後 2 秒內也往同一邊傾（四成以上）才採用；
        /// 20 km/h 以下 GPS 沒有轉向值，改看前後 1 秒自己量到的轉向撐不撐得起這個角度。
        func readings(_ stages: [Stage], lean: [Double], steady: [Double], speed: [Double], delay: Double) -> [Reading] {
            var out: [Reading] = []
            let gps = track.time.indices.filter { track.lean[$0].isFinite }.map { (time: track.time[$0] - delay, lean: track.lean[$0]) }
            var start = 0
            for stage in stages where stage.verdict == .fixed {
                let low = index(of: Double(stage.seconds.lowerBound)), high = index(of: Double(stage.seconds.upperBound))
                guard high - low >= 5 else { continue }
                for i in (low + 2)..<(high - 2) where speed[i] > LeanEstimator.slowMps && time[i + 2] - time[i - 2] < 0.75 {
                    let value = LeanEstimator.mean(Array(lean[(i - 2)...(i + 2)]))
                    guard value.isFinite else { continue }
                    if abs(value) > GeoMath.rad(15) {
                        while start < gps.count, gps[start].time < time[i] - 2 { start += 1 }
                        let near = gps[start...].prefix { $0.time <= time[i] + 2 }.map { copysign(1, value) * $0.lean }.max()
                        let needed = 0.4 * abs(value)
                        if near ?? -.infinity < needed {
                            guard speed[i] <= LeanEstimator.ridingMps else { continue }
                            let around = (index(of: time[i] - 1)..<time.count).prefix { time[$0] <= time[i] + 1 }.map { steady[$0] }
                            guard copysign(1, value) * LeanEstimator.mean(around) >= needed else { continue }
                        }
                    }
                    out.append(Reading(time: time[i] + delay, lean: value, speed: speed[i]))
                }
            }
            return out
        }
    }

    /// 這種安裝狀態，手機是不是跟著車動。
    static func verdict(_ s: Stage) -> Verdict {
        if s.comparedSeconds >= 15, s.gpsDifference > 9 || s.gpsSlope <= 0.45 || s.gpsSlope >= 1.6 { return .gpsMismatch }
        if s.forwardError < 12, s.axisSpread > 30 { return .axisMismatch }
        let bends = s.bendSeconds >= 12, stops = s.stops >= 2, seats = s.seats >= 3
        if bends, s.cornerMotion > 2.5 || s.follow <= -0.08 || s.follow >= 0.30 { return .movesInCorners }
        if stops, s.stopTurn > 10 { return .movesWhenStopped }
        if seats, s.seatSpread > 2 { return .seatChanges }
        // 每一項都不夠明顯，但好幾項同時偏高
        var total = 0.0
        if bends { total += s.cornerMotion / 2.5 }
        if stops { total += s.stopTurn / 10 }
        if seats { total += s.seatSpread / 2 }
        return total > 2.2 ? .severalSigns : .fixed
    }
}

import Foundation

/// 一段快速道路裡，國道和其他快速道路・高架的分界（地圖分色用）。
public struct ExpresswayPart: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var isFreeway: Bool

    public init(start: Date, end: Date, isFreeway: Bool) {
        self.start = start
        self.end = end
        self.isFreeway = isFreeway
    }
}

/// 一次「上去到下來」：走在國道、快速道路或高架上的一段。
public struct ExpresswaySegment: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    /// 最常出現的一兩個路名，例如「水源快速道路」「環東大道、市民大道高架道路」。
    public var name: String
    /// 上去之前、下來之後最近的一般道路名稱；附近沒有有名稱的路時是 nil。
    public var from: String?
    public var to: String?
    public var distanceMeters: Double
    /// 判斷時最近的 X 是橋梁／高架的比例。
    public var elevatedFraction: Double
    public var startPoint: GeoPoint
    public var endPoint: GeoPoint
    public var parts: [ExpresswayPart]

    public init(start: Date, end: Date, name: String, from: String?, to: String?, distanceMeters: Double,
                elevatedFraction: Double, startPoint: GeoPoint, endPoint: GeoPoint, parts: [ExpresswayPart]) {
        self.start = start
        self.end = end
        self.name = name
        self.from = from
        self.to = to
        self.distanceMeters = distanceMeters
        self.elevatedFraction = elevatedFraction
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.parts = parts
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    /// 大部分時間走在國道上。
    public var isFreeway: Bool {
        let freeway = parts.filter(\.isFreeway).reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
        return freeway * 2 > duration
    }

    public var averageSpeedKmh: Double? {
        duration > 0 ? SpeedUnit.kmh(fromMps: distanceMeters / duration) : nil
    }
}

/// 一趟路線記錄的判斷結果，存在路線記錄的摘要 JSON 裡。
public struct ExpresswayAnalysis: Codable, Equatable, Sendable {
    /// 判斷方法或路網改了就加一，舊結果會重算。
    public static let currentVersion = 1

    public var version: Int
    /// 這趟有氣壓高度；沒有時只用 GPS 判斷，疊在平面道路正上方的高架較容易判錯。
    public var usedBarometer: Bool
    public var segments: [ExpresswaySegment]

    public init(version: Int = ExpresswayAnalysis.currentVersion, usedBarometer: Bool, segments: [ExpresswaySegment]) {
        self.version = version
        self.usedBarometer = usedBarometer
        self.segments = segments
    }

    public var totalDistanceMeters: Double { segments.reduce(0) { $0 + $1.distanceMeters } }
    public var isCurrent: Bool { version == Self.currentVersion }
}

/// 騎完之後判斷哪幾段走在國道、快速道路或高架上（2026-12-21 用 12/5–6 實車紀錄試算，使用者核對大部分正確）。
///
/// 兩狀態 Viterbi（S＝一般道路、X＝國道／快速道路／高架與匝道）：
/// - GPS：離 X／一般道路多遠（只算行向相符的路段）；GPS 自己說不準時找路範圍跟著放寬。
/// - 切換只能發生在一般道路與 X 相接的節點附近；入口只能 S→X、出口只能 X→S。
///   經過匝道切換時，軌跡要真的走在同名匝道上（下去前／上來後 20 秒內）。
/// - 氣壓：切換點前後 ±25 秒的高度差（先扣迎風造成的假高度），通往高架的匝道應有明顯升降；
///   主線本身由高架降到地面時，不換路也會有同樣的變化。沒有氣壓時這一項不影響結果
///   （12/5–6 五檔只用 GPS 的結果和有氣壓幾乎一樣）。
/// - 紅燈停車：停在紅綠燈旁，稍微偏向一般道路（高架塞車也會停，所以只給小權重）。
public enum ExpresswayDetector {
    static let searchRadius = 45.0
    static let maximumSearchRadius = 80.0
    /// 沒有經過相接點就切換：只在 GPS 強烈要求時才允許。
    static let noJunctionSwitch = -80.0
    /// 平面路口沒有氣壓可佐證，要 GPS 明顯離開才切換。
    static let atGradeSwitch = -8.0
    static let rampHeight = 9.0
    /// 太短的多半是 GPS 飄到旁邊的匝道。
    static let minimumSegmentMeters = 300.0
    static let maximumAccuracy = 50.0
    /// 國道／快速道路分界短於這個秒數併入前一段，避免交流道附近顏色跳來跳去。
    static let minimumPartSeconds = 20.0

    public static func analyse(points: [RidePoint], network: ExpresswayNetwork) -> ExpresswayAnalysis {
        let altitudes = points.compactMap { p in p.altitude.map { (p.time.timeIntervalSince1970, $0) } }
        let fixes = points.filter { $0.accuracy <= maximumAccuracy }
        guard fixes.count >= 2 else { return ExpresswayAnalysis(usedBarometer: !altitudes.isEmpty, segments: []) }
        let t = fixes.map { $0.time.timeIntervalSince1970 }
        let v = fixes.map { SpeedUnit.kmh(fromMps: $0.speedMps) }
        let projection = Projection(points: fixes.map(\.point))
        let p = fixes.map { projection.xy($0.point) }
        let roads = RoadIndex(network: network, projection: projection, around: fixes.map(\.point))
        let n = fixes.count

        let raw = altitudes.isEmpty ? [Double](repeating: 0, count: n) : smooth(interpolate(altitudes, at: t))
        let c = windCoefficient(t: t, v: v, h: raw)
        let h = zip(raw, v).map { $0 - c * pow($1 / 100, 2) }

        // GPS 離兩種道路多遠
        var info: [Nearest] = []
        info.reserveCapacity(n)
        var eX = [Double](), eS = [Double]()
        for i in 0..<n {
            let course = fixes[i].course.flatMap { v[i] >= 8 ? $0 : nil }
            let r = min(maximumSearchRadius, max(searchRadius, 3 * fixes[i].accuracy))
            let near = roads.nearest(p[i], course: course, radius: r)
            let s = max(6, min(25, fixes[i].accuracy))
            eX.append(near.dX <= r ? -min(30, 0.5 * pow(near.dX / s, 2)) : -12)
            eS.append(near.dS <= r ? -min(30, 0.5 * pow(near.dS / s, 2)) : -4)
            info.append(near)
        }

        // 紅燈停車：每次停在紅綠燈旁扣 X 一次
        var i = 0
        while i < n {
            guard v[i] < 3 else { i += 1; continue }
            var j = i
            while j < n, v[j] < 3 { j += 1 }
            if t[j - 1] - t[i] >= 8, roads.nearSignal(p[i]) { eX[i] -= 3 }
            i = j
        }

        // 切換的代價
        var up = [Double?](repeating: nil, count: n), down = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            let junctions = roads.junctions(near: p[i])
            var before: [Double] = [], after: [Double] = []
            for k in max(0, i - 40)..<i where t[i] - 25 <= t[k] && t[k] <= t[i] - 3 { before.append(h[k]) }
            for k in i..<min(n, i + 40) where t[i] + 3 <= t[k] && t[k] <= t[i] + 25 { after.append(h[k]) }
            let dh = before.isEmpty || after.isEmpty ? 0 : mean(after) - mean(before)
            // 主線本身在這裡由高架降到地面（或反過來）時，不換路也會有同樣的高度變化
            var eb: [Double] = [], ea: [Double] = []
            for k in max(0, i - 40)..<i where t[i] - 25 <= t[k] && t[k] <= t[i] - 5 && info[k].dX <= searchRadius {
                eb.append(info[k].xElevated ? 1 : 0)
            }
            for k in i..<min(n, i + 40) where t[i] + 5 <= t[k] && t[k] <= t[i] + 25 && info[k].dX <= searchRadius {
                ea.append(info[k].xElevated ? 1 : 0)
            }
            let stay = eb.isEmpty || ea.isEmpty ? 0 : rampHeight * (mean(ea) - mean(eb))
            // 經過匝道切換時，軌跡要真的走在那條匝道上
            var rampsBefore = Set<String>(), rampsAfter = Set<String>()
            for k in max(0, i - 30)...i where t[i] - t[k] <= 20 && info[k].xLink && info[k].dX <= 25 {
                rampsBefore.insert(info[k].xName)
            }
            for k in i..<min(n, i + 30) where t[k] - t[i] <= 20 && info[k].xLink && info[k].dX <= 25 {
                rampsAfter.insert(info[k].xName)
            }
            for junction in junctions {
                let way = network.ways[junction.way]
                let name = network.label(of: way)
                if !way.isLink || rampsAfter.contains(name), let value = score(junction, up: true, dh: dh, stay: stay) {
                    up[i] = max(up[i] ?? value, value)
                }
                if !way.isLink || rampsBefore.contains(name), let value = score(junction, up: false, dh: dh, stay: stay) {
                    down[i] = max(down[i] ?? value, value)
                }
            }
            // 隧道等失聯太久：不知道中間怎麼走，允許切換
            if i > 0, t[i] - t[i - 1] > 10 {
                up[i] = max(up[i] ?? -99, -3)
                down[i] = max(down[i] ?? -99, -3)
            }
        }

        let state = viterbi(eS: eS, eX: eX, up: up, down: down)
        var segments: [ExpresswaySegment] = []
        var a = 0
        while a < n {
            var b = a
            while b + 1 < n, state[b + 1] == state[a] { b += 1 }
            defer { a = b + 1 }
            guard state[a] == 1 else { continue }
            var distance = 0.0
            for q in a..<b { distance += p[q].distance(to: p[q + 1]) }
            guard distance >= minimumSegmentMeters else { continue }
            segments.append(segment(a: a, b: b, distance: distance, t: t, fixes: fixes, info: info, network: network))
        }
        return ExpresswayAnalysis(usedBarometer: !altitudes.isEmpty, segments: segments)
    }

    private static func segment(a: Int, b: Int, distance: Double, t: [Double], fixes: [RidePoint], info: [Nearest],
                                network: ExpresswayNetwork) -> ExpresswaySegment {
        // 主線路名，出現最多的在前；次數相同時先出現的在前
        var counts: [String: (count: Int, first: Int)] = [:]
        for q in a...b {
            let near = info[q]
            guard !near.xName.isEmpty, !near.xLink, !near.xName.contains("_"),
                  near.xName != "trunk", near.xName != "motorway" else { continue }
            counts[near.xName, default: (count: 0, first: q)].count += 1
        }
        let names = counts.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.value.first < $1.value.first }
            .prefix(2).map(\.key)
        let from = stride(from: a - 1, to: max(-1, a - 30), by: -1).lazy.map { info[$0].sName }.first { !$0.isEmpty }
        let to = (b + 1 < fixes.count ? Array(b + 1..<min(fixes.count, b + 30)) : []).lazy.map { info[$0].sName }.first { !$0.isEmpty }
        let elevated = (a...b).filter { info[$0].xElevated }.count
        let parts = freewayParts(a: a, b: b, t: t, info: info)
        let freeway = parts.filter(\.isFreeway).reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) } * 2 > t[b] - t[a]
        return ExpresswaySegment(
            start: fixes[a].time, end: fixes[b].time,
            name: names.isEmpty ? (freeway ? "國道" : "快速道路") : names.joined(separator: "、"),
            from: from, to: to, distanceMeters: distance, elevatedFraction: Double(elevated) / Double(b - a + 1),
            startPoint: fixes[a].point, endPoint: fixes[b].point, parts: parts)
    }

    /// 每個點依最近的 X 是不是國道分色；短於 20 秒的分界併入前一段。
    static func freewayParts(a: Int, b: Int, t: [Double], info: [Nearest]) -> [ExpresswayPart] {
        var flags = (a...b).map { info[$0].xFreeway }
        // 附近找不到 X 的點沿用前一點
        var last: Bool?
        for q in flags.indices {
            if let f = flags[q] { last = f } else { flags[q] = last }
        }
        let firstKnown = flags.compactMap { $0 }.first ?? false
        var runs: [(start: Int, isFreeway: Bool)] = []
        for (q, f) in flags.enumerated() {
            let value = f ?? firstKnown
            if runs.last?.isFreeway != value { runs.append((a + q, value)) }
        }
        func end(_ r: Int) -> Double { r + 1 < runs.count ? t[runs[r + 1].start] : t[b] }
        var merged = true
        while merged, runs.count > 1 {
            merged = false
            for r in runs.indices where end(r) - t[runs[r].start] < minimumPartSeconds {
                if r == 0 { runs[1].start = runs[0].start }
                runs.remove(at: r)
                // 相鄰兩段變成同色就合併
                var k = 1
                while k < runs.count {
                    if runs[k].isFreeway == runs[k - 1].isFreeway { runs.remove(at: k) } else { k += 1 }
                }
                merged = true
                break
            }
        }
        return runs.indices.map { r in
            ExpresswayPart(start: Date(timeIntervalSince1970: t[runs[r].start]), end: Date(timeIntervalSince1970: end(r)),
                           isFreeway: runs[r].isFreeway)
        }
    }

    // MARK: 計算

    static func score(_ j: ExpresswayNetwork.Junction, up: Bool, dh: Double, stay: Double) -> Double? {
        if up, j.kind == .off { return nil }
        if !up, j.kind == .on { return nil }
        guard j.leadsToElevated else { return atGradeSwitch }
        return -1 + logLikelihoodRatio(dh, expected: up ? rampHeight : -rampHeight, stay: stay)
    }

    /// 高度差 dh 比較像「上下匝道」（期望 ±9 m）還是「留在原路」（期望 stay）。
    static func logLikelihoodRatio(_ dh: Double, expected: Double, stay: Double) -> Double {
        func lg(_ x: Double, _ m: Double, _ s: Double) -> Double { -0.5 * pow((x - m) / s, 2) - log(s) }
        let s0 = stay == 0 ? 2.5 : 4.5
        return max(-12, min(12, lg(dh, expected, 4.5) - lg(dh, stay, s0)))
    }

    static func viterbi(eS: [Double], eX: [Double], up: [Double?], down: [Double?]) -> [Int] {
        let n = eS.count
        var score = (s: eS[0], x: eX[0])
        var back: [(s: Int, x: Int)] = []
        back.reserveCapacity(n)
        for i in 1..<max(1, n) {
            let sFromS = score.s, sFromX = score.x + (down[i] ?? noJunctionSwitch)
            let xFromX = score.x, xFromS = score.s + (up[i] ?? noJunctionSwitch)
            back.append((sFromS >= sFromX ? 0 : 1, xFromX >= xFromS ? 1 : 0))
            score = (max(sFromS, sFromX) + eS[i], max(xFromX, xFromS) + eX[i])
        }
        var state = [Int](repeating: 0, count: n)
        state[n - 1] = score.s >= score.x ? 0 : 1
        var i = n - 1
        while i > 0 {
            state[i - 1] = state[i] == 0 ? back[i - 1].s : back[i - 1].x
            i -= 1
        }
        return state
    }

    /// 用停車／起步前後的高度變化估迎風假高度係數 c：量到的高度 ≈ 真高度 + c ×（車速/100）²。
    /// 12/5–6 實測約 8～10；可用的停車少於 6 次就不扣。
    static func windCoefficient(t: [Double], v: [Double], h: [Double]) -> Double {
        let n = t.count
        var samples: [Double] = []
        var i = 0
        while i < n {
            guard v[i] < 3, i == 0 || v[i - 1] >= 3 else { i += 1; continue }
            var j = i
            while j < n, v[j] < 3 { j += 1 }
            if t[j - 1] - t[i] >= 6 {
                let still = (i..<j).filter { t[i] + 3 <= t[$0] && t[$0] <= t[i] + 12 }
                if !still.isEmpty {
                    let hs = median(still.map { h[$0] })
                    let before = (0..<n).filter { t[i] - 30 <= t[$0] && t[$0] <= t[i] - 8 && v[$0] >= 25 }
                    let after = j < n ? (j..<n).filter { t[j] + 8 <= t[$0] && t[$0] <= t[j] + 30 && v[$0] >= 25 } : []
                    for side in [before, after] where side.count >= 5 {
                        let vs = median(side.map { v[$0] })
                        if vs >= 30 { samples.append((median(side.map { h[$0] }) - hs) / pow(vs / 100, 2)) }
                    }
                }
            }
            i = j
        }
        return samples.count >= 6 ? median(samples) : 0
    }

    static func interpolate(_ series: [(Double, Double)], at times: [Double]) -> [Double] {
        let s = series.sorted { $0.0 < $1.0 }
        return times.map { x in
            var lo = 0, hi = s.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if s[mid].0 < x { lo = mid + 1 } else { hi = mid }
            }
            if lo == 0 { return s[0].1 }
            if lo >= s.count { return s[s.count - 1].1 }
            let (t0, v0) = s[lo - 1], (t1, v1) = s[lo]
            return t1 > t0 ? v0 + (v1 - v0) * (x - t0) / (t1 - t0) : v1
        }
    }

    /// 前後各 2 點的移動平均。
    static func smooth(_ v: [Double]) -> [Double] {
        v.indices.map { i in
            let window = v[max(0, i - 2)..<min(v.count, i + 3)]
            return window.reduce(0, +) / Double(window.count)
        }
    }

    static func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(v.count) }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        let m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    // MARK: 路網索引

    struct XY {
        var x: Double
        var y: Double

        func distance(to o: XY) -> Double { hypot(o.x - x, o.y - y) }
    }

    /// 以這趟範圍中心為原點的平面座標（公尺）。
    struct Projection {
        let lat0: Double, lon0: Double, kx: Double
        static let ky = 110_540.0

        init(points: [GeoPoint]) {
            let lats = points.map(\.lat), lons = points.map(\.lon)
            lat0 = ((lats.min() ?? 0) + (lats.max() ?? 0)) / 2
            lon0 = ((lons.min() ?? 0) + (lons.max() ?? 0)) / 2
            kx = cos(GeoMath.rad(lat0)) * 111_320
        }

        func xy(_ p: GeoPoint) -> XY { XY(x: (p.lon - lon0) * kx, y: (p.lat - lat0) * Self.ky) }
    }

    struct Nearest {
        var dX = Double.greatestFiniteMagnitude
        var xName = ""
        var xElevated = false
        var xLink = false
        /// nil：附近沒有 X。
        var xFreeway: Bool?
        var dS = Double.greatestFiniteMagnitude
        var sName = ""
    }

    struct CellKey: Hashable {
        let x: Int
        let y: Int
    }

    final class RoadIndex {
        static let cellSize = 60.0
        let network: ExpresswayNetwork
        private var segmentWay: [Int] = []
        private var segmentA: [XY] = []
        private var segmentB: [XY] = []
        private var grid: [CellKey: [Int]] = [:]
        private var junctionGrid: [CellKey: [(XY, ExpresswayNetwork.Junction)]] = [:]
        private var signalGrid: [CellKey: [XY]] = [:]
        private var seen: [Int] = []
        private var query = 0

        /// 只收這趟範圍（外加約 300 m）內的路段，全台路網不必整份建索引。
        init(network: ExpresswayNetwork, projection: Projection, around points: [GeoPoint]) {
            self.network = network
            let margin = 0.004
            let south = (points.map(\.lat).min() ?? 0) - margin, north = (points.map(\.lat).max() ?? 0) + margin
            let west = (points.map(\.lon).min() ?? 0) - margin, east = (points.map(\.lon).max() ?? 0) + margin
            func inside(_ p: GeoPoint) -> Bool { p.lat >= south && p.lat <= north && p.lon >= west && p.lon <= east }
            for (wi, way) in network.ways.enumerated() {
                let pts = way.points
                guard pts.count >= 2 else { continue }
                let crosses = zip(pts, pts.dropFirst()).contains { a, b in
                    max(a.lat, b.lat) >= south && min(a.lat, b.lat) <= north && max(a.lon, b.lon) >= west && min(a.lon, b.lon) <= east
                }
                guard crosses else { continue }
                let xy = pts.map(projection.xy)
                for (a, b) in zip(xy, xy.dropFirst()) {
                    let index = segmentWay.count
                    segmentWay.append(wi)
                    segmentA.append(a)
                    segmentB.append(b)
                    for cx in Self.cell(min(a.x, b.x))...Self.cell(max(a.x, b.x)) {
                        for cy in Self.cell(min(a.y, b.y))...Self.cell(max(a.y, b.y)) {
                            grid[CellKey(x: cx, y: cy), default: []].append(index)
                        }
                    }
                }
            }
            seen = [Int](repeating: -1, count: segmentWay.count)
            for junction in network.junctions where inside(junction.point) {
                let xy = projection.xy(junction.point)
                junctionGrid[Self.key(xy), default: []].append((xy, junction))
            }
            for signal in network.signals where inside(signal) {
                let xy = projection.xy(signal)
                signalGrid[Self.key(xy), default: []].append(xy)
            }
        }

        static func cell(_ v: Double) -> Int { Int(floor(v / cellSize)) }
        static func key(_ p: XY) -> CellKey { CellKey(x: cell(p.x), y: cell(p.y)) }

        /// 最近的 X 與一般道路（只算行向相符的路段）。
        func nearest(_ p: XY, course: Double?, radius r: Double) -> Nearest {
            var out = Nearest()
            query += 1
            let (cx, cy) = (Self.cell(p.x), Self.cell(p.y))
            let range = Int(r / Self.cellSize) + 1
            for dx in -range...range {
                for dy in -range...range {
                    for s in grid[CellKey(x: cx + dx, y: cy + dy)] ?? [] where seen[s] != query {
                        seen[s] = query
                        let way = network.ways[segmentWay[s]]
                        let d = Self.distance(p, segmentA[s], segmentB[s])
                        let isX = way.isExpressway
                        if d >= (isX ? out.dX : out.dS) || d > r { continue }
                        if let course, !Self.headingMatches(segmentA[s], segmentB[s], oneway: way.oneway, course: course) { continue }
                        if isX {
                            out.dX = d
                            out.xName = network.label(of: way)
                            out.xElevated = way.isElevated
                            out.xLink = way.isLink
                            out.xFreeway = way.isFreeway
                        } else {
                            out.dS = d
                            out.sName = network.label(of: way)
                        }
                    }
                }
            }
            return out
        }

        func junctions(near p: XY, radius: Double = 40) -> [ExpresswayNetwork.Junction] {
            let (cx, cy) = (Self.cell(p.x), Self.cell(p.y))
            var out: [ExpresswayNetwork.Junction] = []
            for dx in -1...1 {
                for dy in -1...1 {
                    for (xy, j) in junctionGrid[CellKey(x: cx + dx, y: cy + dy)] ?? [] where p.distance(to: xy) <= radius {
                        out.append(j)
                    }
                }
            }
            return out
        }

        func nearSignal(_ p: XY, radius: Double = 30) -> Bool {
            let (cx, cy) = (Self.cell(p.x), Self.cell(p.y))
            for dx in -1...1 {
                for dy in -1...1 where (signalGrid[CellKey(x: cx + dx, y: cy + dy)] ?? []).contains(where: { p.distance(to: $0) <= radius }) {
                    return true
                }
            }
            return false
        }

        static func distance(_ p: XY, _ a: XY, _ b: XY) -> Double {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            guard length > 0 else { return p.distance(to: a) }
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
            return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
        }

        /// 行進方向和路段方向相差 50° 內；雙向道路兩個方向都可以。
        static func headingMatches(_ a: XY, _ b: XY, oneway: Int, course: Double, tolerance: Double = 50) -> Bool {
            let bearing = positiveModulo(GeoMath.deg(atan2(b.x - a.x, b.y - a.y)), 360)
            let diff = abs(positiveModulo(course - bearing + 180, 360) - 180)
            switch oneway {
            case 1: return diff <= tolerance
            case -1: return 180 - diff <= tolerance
            default: return min(diff, 180 - diff) <= tolerance
            }
        }

        static func positiveModulo(_ x: Double, _ m: Double) -> Double { x - m * floor(x / m) }
    }
}

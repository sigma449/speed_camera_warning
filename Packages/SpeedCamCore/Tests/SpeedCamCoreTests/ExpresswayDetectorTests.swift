import XCTest
@testable import SpeedCamCore

/// 合成的路網與軌跡（不用使用者的實際路線）。
final class ExpresswayDetectorTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// 以 (25, 121.5) 為原點的公尺座標。
    private func pt(_ x: Double, _ y: Double) -> GeoPoint {
        GeoPoint(lat: 25 + y / 110_540, lon: 121.5 + x / (cos(GeoMath.rad(25)) * 111_320))
    }

    private enum Flag {
        static let x = 1, link = 2, elevated = 4, oneway = 8, freeway = 32
    }

    /// 東西向的一般道路「測試路」在 y=0；北邊 80 m 的 y=80 是往東單行的高架快速道路，
    /// x=0 有入口匝道上去、x=2000 有出口匝道下來。`freewayFrom` 之後的主線是國道。
    private func network(freewayFrom: Double? = nil) -> ExpresswayNetwork {
        let labels = ["測試路", "測試快速道路", "測試入口匝道", "測試出口匝道", "國道1號"]
        // 主線後半是國道時，出口匝道也是國道匝道
        let exit = Flag.x | Flag.link | Flag.oneway | (freewayFrom == nil ? 0 : Flag.freeway)
        var ways = [
            ExpresswayNetwork.Way(label: 0, flags: 0, points: [pt(-1_500, 0), pt(0, 0), pt(2_000, 0), pt(3_500, 0)]),
            ExpresswayNetwork.Way(label: 2, flags: Flag.x | Flag.link | Flag.oneway, points: [pt(0, 0), pt(150, 50), pt(300, 80)]),
            ExpresswayNetwork.Way(label: 3, flags: exit, points: [pt(1_700, 80), pt(1_850, 50), pt(2_000, 0)]),
        ]
        let main = Flag.x | Flag.elevated | Flag.oneway
        if let split = freewayFrom {
            ways.append(.init(label: 1, flags: main, points: [pt(-500, 80), pt(split, 80)]))
            ways.append(.init(label: 4, flags: main | Flag.freeway, points: [pt(split, 80), pt(2_500, 80)]))
        } else {
            ways.append(.init(label: 1, flags: main, points: [pt(-500, 80), pt(2_500, 80)]))
        }
        let junctions = [
            ExpresswayNetwork.Junction(point: pt(0, 0), way: 1, kind: .on, leadsToElevated: true),
            ExpresswayNetwork.Junction(point: pt(2_000, 0), way: 2, kind: .off, leadsToElevated: true),
        ]
        return ExpresswayNetwork(labels: labels, ways: ways, junctions: junctions, signals: [pt(-1_000, 0)])
    }

    /// 沿折線每秒一點、等速前進；`offset` 可以讓某段 GPS 偏到旁邊。
    private func track(_ path: [(Double, Double)], mps: Double = 15, accuracy: Double = 5,
                       offset: (Double) -> (Double, Double) = { _ in (0, 0) }) -> [RidePoint] {
        var out: [RidePoint] = []
        var leg = 0, along = 0.0, travelled = 0.0
        var second = 0.0
        while leg < path.count - 1 {
            let (ax, ay) = path[leg], (bx, by) = path[leg + 1]
            let length = hypot(bx - ax, by - ay)
            if along > length {
                along -= length
                leg += 1
                continue
            }
            let f = along / length
            let course = GeoMath.normalize(GeoMath.deg(atan2(bx - ax, by - ay)))
            let (ox, oy) = offset(travelled)
            out.append(RidePoint(time: t0.addingTimeInterval(second), point: pt(ax + (bx - ax) * f + ox, ay + (by - ay) * f + oy),
                                 accuracy: accuracy, speedMps: mps, course: course))
            along += mps
            travelled += mps
            second += 1
        }
        return out
    }

    private let upAndDown: [(Double, Double)] = [(-800, 0), (0, 0), (150, 50), (300, 80), (1_700, 80), (1_850, 50), (2_000, 0), (2_800, 0)]

    func testRampUpAndDownIsOneSegment() throws {
        let result = ExpresswayDetector.analyse(points: track(upAndDown), network: network())
        XCTAssertFalse(result.usedBarometer)
        let segment = try XCTUnwrap(result.segments.first)
        XCTAssertEqual(result.segments.count, 1)
        XCTAssertEqual(segment.name, "測試快速道路", "路名不算匝道")
        XCTAssertEqual(segment.from, "測試路")
        XCTAssertEqual(segment.to, "測試路")
        // 上去在 x≈0、下來在 x≈2000：大約 0.8～1 km 一般道路之後開始
        XCTAssertEqual(segment.start.timeIntervalSince(t0), 800 / 15, accuracy: 4)
        XCTAssertEqual(segment.distanceMeters, 2_000 + 2 * 15, accuracy: 120)
        XCTAssertGreaterThan(segment.elevatedFraction, 0.6)
        XCTAssertFalse(segment.isFreeway)
        XCTAssertEqual(segment.parts.count, 1)
        XCTAssertEqual(segment.averageSpeedKmh ?? 0, 54, accuracy: 3)
    }

    func testStayingOnSurfaceRoadFindsNothing() {
        let ride = track([(-800, 0), (2_800, 0)])
        XCTAssertEqual(ExpresswayDetector.analyse(points: ride, network: network()).segments, [])
    }

    func testGpsDriftWithoutRampDoesNotSwitch() {
        // x=500～700 一段 GPS 飄到快速道路下方，但沒有經過匝道
        let ride = track([(-800, 0), (2_800, 0)]) { d in (0, (1_300...1_500).contains(d) ? 75 : 0) }
        XCTAssertEqual(ExpresswayDetector.analyse(points: ride, network: network()).segments, [])
    }

    func testFreewayPartIsColouredSeparately() throws {
        let result = ExpresswayDetector.analyse(points: track(upAndDown), network: network(freewayFrom: 1_000))
        let segment = try XCTUnwrap(result.segments.first)
        XCTAssertEqual(segment.parts.map(\.isFreeway), [false, true])
        // 主線各走約 1000 m；匝道不算路名
        XCTAssertEqual(Set(segment.name.components(separatedBy: "、")), ["測試快速道路", "國道1號"])
        // 一般道路 800 m＋入口匝道約 311 m＋主線 700 m 後換成國道
        XCTAssertEqual(segment.parts[1].start.timeIntervalSince(t0), (800 + 311 + 700) / 15, accuracy: 4)
        XCTAssertEqual(segment.parts[0].end, segment.parts[1].start)
        XCTAssertEqual(segment.parts.last?.end, segment.end)
    }

    func testShortFreewayFlickerIsMerged() {
        let t = (0..<100).map(Double.init)
        func near(_ f: Bool?) -> ExpresswayDetector.Nearest {
            var n = ExpresswayDetector.Nearest()
            n.xFreeway = f
            return n
        }
        // 0～39 快速道路、40～49 國道（10 秒）、50～99 快速道路；找不到 X 的點沿用前一點
        let info = t.map { s -> ExpresswayDetector.Nearest in
            s >= 40 && s < 50 ? near(true) : near(s == 60 ? nil : false)
        }
        XCTAssertEqual(ExpresswayDetector.freewayParts(a: 0, b: 99, t: t, info: info).map(\.isFreeway), [false])
        let long = t.map { near($0 >= 40 && $0 < 70) }
        XCTAssertEqual(ExpresswayDetector.freewayParts(a: 0, b: 99, t: t, info: long).map(\.isFreeway), [false, true, false])
    }

    func testBarometerIsUsedWhenPresent() {
        var ride = track(upAndDown)
        for i in ride.indices { ride[i].altitude = 0 }
        XCTAssertTrue(ExpresswayDetector.analyse(points: ride, network: network()).usedBarometer)
    }

    func testPoorFixesAreIgnored() {
        let ride = track(upAndDown, accuracy: 65)
        XCTAssertEqual(ExpresswayDetector.analyse(points: ride, network: network()).segments, [])
    }

    func testWindCoefficientFromStops() {
        // 8 次：開 40 秒（50 km/h，迎風假高度 +2.5 m）、停 20 秒
        var t: [Double] = [], v: [Double] = [], h: [Double] = []
        for cycle in 0..<9 {
            for s in 0..<60 {
                let moving = s < 40 || cycle == 8
                t.append(Double(cycle * 60 + s))
                v.append(moving ? 50 : 0)
                h.append(moving ? 2.5 : 0)
            }
        }
        XCTAssertEqual(ExpresswayDetector.windCoefficient(t: t, v: v, h: h), 10, accuracy: 1e-9)
        XCTAssertEqual(ExpresswayDetector.windCoefficient(t: Array(t.prefix(120)), v: Array(v.prefix(120)), h: Array(h.prefix(120))), 0,
                       "停車太少不估")
    }

    func testScoresFollowRampDirection() {
        let on = ExpresswayNetwork.Junction(point: pt(0, 0), way: 0, kind: .on, leadsToElevated: true)
        XCTAssertNil(ExpresswayDetector.score(on, up: false, dh: -9, stay: 0))
        XCTAssertEqual(ExpresswayDetector.score(on, up: true, dh: 9, stay: 0) ?? 0, -1 + ExpresswayDetector.logLikelihoodRatio(9, expected: 9, stay: 0))
        XCTAssertGreaterThan(ExpresswayDetector.logLikelihoodRatio(9, expected: 9, stay: 0), 0, "爬升 9 m 像上匝道")
        XCTAssertLessThan(ExpresswayDetector.logLikelihoodRatio(0, expected: 9, stay: 0), 0)
        XCTAssertEqual(ExpresswayDetector.logLikelihoodRatio(100, expected: 9, stay: 0), 12, "限制在 ±12")
        let flat = ExpresswayNetwork.Junction(point: pt(0, 0), way: 0, kind: .both, leadsToElevated: false)
        XCTAssertEqual(ExpresswayDetector.score(flat, up: false, dh: 0, stay: 0), ExpresswayDetector.atGradeSwitch)
    }

    func testHeadingMatchesOneway() {
        typealias Index = ExpresswayDetector.RoadIndex
        let a = ExpresswayDetector.XY(x: 0, y: 0), b = ExpresswayDetector.XY(x: 100, y: 0)
        XCTAssertTrue(Index.headingMatches(a, b, oneway: 1, course: 100))
        XCTAssertFalse(Index.headingMatches(a, b, oneway: 1, course: 270))
        XCTAssertTrue(Index.headingMatches(a, b, oneway: -1, course: 270))
        XCTAssertTrue(Index.headingMatches(a, b, oneway: 0, course: 280))
        XCTAssertFalse(Index.headingMatches(a, b, oneway: 0, course: 0))
    }

    func testNetworkDecode() throws {
        let json = """
        {"version": 1, "generatedAt": "2026-12-22", "source": "t", "attribution": "a",
         "labels": ["測試路", "國道1號"],
         "ways": [[0,0,[2500000,12150000,10,0,10,10]], [1,45,[2500000,12150000,0,100]]],
         "junctions": [[2500000,12150000,1,0,1]],
         "signals": [2500000,12150000,1,1]}
        """
        let net = try ExpresswayNetwork.decode(from: Data(json.utf8))
        XCTAssertEqual(net.ways[0].points.map(\.lat), [25, 25.0001, 25.0002])
        XCTAssertEqual(net.ways[0].points.last?.lon ?? 0, 121.5001, accuracy: 1e-9)
        XCTAssertTrue(net.ways[1].isExpressway && net.ways[1].isElevated && net.ways[1].isFreeway && net.ways[1].oneway == 1)
        XCTAssertFalse(net.ways[1].isLink)
        XCTAssertEqual(net.label(of: net.ways[1]), "國道1號")
        XCTAssertEqual(net.junctions, [.init(point: GeoPoint(lat: 25, lon: 121.5), way: 1, kind: .on, leadsToElevated: true)])
        XCTAssertEqual(net.signals.count, 2)
        let future = json.replacingOccurrences(of: "\"version\": 1", with: "\"version\": 2")
        XCTAssertThrowsError(try ExpresswayNetwork.decode(from: Data(future.utf8))) {
            XCTAssertEqual($0 as? ExpresswayNetwork.DecodeError, .unsupportedVersion(2))
        }
    }
}

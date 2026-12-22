import XCTest
@testable import SpeedCamCore

final class RideLogTests: XCTestCase {
    private func summary(_ points: [RidePoint], end: TimeInterval? = nil) -> RideSummary {
        var statistics = RideStatistics(start: t0)
        for p in points { statistics.add(p) }
        return statistics.summary(end: end.map { t0.addingTimeInterval($0) } ?? points.last?.time ?? t0)
    }

    /// 依每秒車速與方向積分出合理的軌跡。
    private func track(_ samples: [(mps: Double, course: Double)], accuracy: Double = 5) -> [RidePoint] {
        var p = origin
        return samples.enumerated().map { i, s in
            if i > 0 { p = GeoMath.destination(from: p, bearing: s.course, distance: s.mps) }
            return RidePoint(time: t0.addingTimeInterval(Double(i)), point: p, accuracy: accuracy,
                             speedMps: s.mps, course: s.course)
        }
    }

    func testSteadyRideDistanceTimeAndSpeed() throws {
        let points = straightTrack(from: origin, bearing: 90, speedKmh: 72, seconds: 100).compactMap(RidePoint.init(fix:))
        let s = summary(points, end: 130)
        XCTAssertEqual(s.distanceMeters, 2_000, accuracy: 2)
        XCTAssertEqual(s.duration, 130)
        XCTAssertEqual(s.movingSeconds, 100, accuracy: 0.01)
        XCTAssertEqual(s.maxSpeedKmh, 72, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(s.averageMovingSpeedKmh), 72, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(s.maxCorneringG), 0, accuracy: 0.001)
    }

    func testAccelerationAndBrakingG() throws {
        // 每秒加 3 m/s 到 24，再每秒減 4 m/s 到 0
        let speeds = stride(from: 0.0, through: 24, by: 3).map { $0 } + stride(from: 20.0, through: 0, by: -4).map { $0 }
        let s = summary(track(speeds.map { ($0, 0) }))
        XCTAssertEqual(try XCTUnwrap(s.maxAccelerationG), 3 / 9.80665, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(s.maxBrakingG), 4 / 9.80665, accuracy: 0.02)
        XCTAssertEqual(s.maxSpeedKmh, 24 * 3.6, accuracy: 0.01)
    }

    func testCorneringGBothDirectionsAcrossNorth() throws {
        // 15 m/s、每秒轉 10 度：15 × 0.17453 ÷ 9.80665 = 0.267 G
        let right = track((0..<10).map { (15, GeoMath.normalize(330 + Double($0) * 10)) })
        let left = track((0..<10).map { (15, GeoMath.normalize(30 - Double($0) * 10)) })
        for points in [right, left] {
            XCTAssertEqual(try XCTUnwrap(summary(points).maxCorneringG), 0.267, accuracy: 0.02)
        }
    }

    func testGNeedsEnoughAccurateConsecutiveFixes() {
        let turn = (0..<10).map { (mps: 15.0, course: Double($0) * 10) }
        XCTAssertNil(summary(track(turn, accuracy: 30)).maxCorneringG, "誤差大的定位不算 G 值")
        XCTAssertNil(summary(Array(track(turn).prefix(4))).maxAccelerationG, "不足三個連續值")
        XCTAssertNotNil(summary(Array(track(turn).prefix(5))).maxAccelerationG)
        let slow = summary(track((0..<10).map { (mps: 4.0, course: Double($0) * 30) }))
        XCTAssertNil(slow.maxCorneringG, "低速方向不準，不算過彎")
        XCTAssertNotNil(slow.maxAccelerationG)
        // 每 2 秒一筆：兩點間隔 4 秒，不算
        var sparse = track(turn)
        for i in sparse.indices { sparse[i].time = t0.addingTimeInterval(Double(i) * 2) }
        XCTAssertNil(summary(sparse).maxAccelerationG)
    }

    func testSingleSpeedSpikeIsNotTopSpeedOrG() throws {
        var points = track(Array(repeating: (15, 0), count: 20))
        points[10].speedMps = 60
        let s = summary(points)
        XCTAssertEqual(s.maxSpeedKmh, 54, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(s.maxAccelerationG), 0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(s.maxBrakingG), 0, accuracy: 0.001)
    }

    func testDriftWhileStoppedAddsNoDistance() {
        let points = (0..<60).map { i in
            RidePoint(time: t0.addingTimeInterval(Double(i)),
                      point: GeoMath.destination(from: origin, bearing: Double(i * 77 % 360), distance: 6),
                      accuracy: 8, speedMps: 0.2, course: nil)
        }
        let s = summary(points)
        XCTAssertEqual(s.distanceMeters, 0)
        XCTAssertEqual(s.movingSeconds, 0)
        XCTAssertNil(s.averageMovingSpeedKmh)
    }

    func testDriftAfterSignalLossWhileStoppedIsIgnored() {
        func stopped(_ point: GeoPoint, _ t: TimeInterval) -> RidePoint {
            RidePoint(time: t0.addingTimeInterval(t), point: point, accuracy: 10, speedMps: 0, course: nil)
        }
        let drifted = summary([stopped(origin, 0), stopped(GeoMath.destination(from: origin, bearing: 0, distance: 50), 10)])
        XCTAssertEqual(drifted.distanceMeters, 0)
        XCTAssertEqual(drifted.movingSeconds, 0)
        // 失聯前後剛好都停著，但真的移動了 600 公尺
        let moved = summary([stopped(origin, 0), stopped(GeoMath.destination(from: origin, bearing: 0, distance: 600), 60)])
        XCTAssertEqual(moved.distanceMeters, 600, accuracy: 1)
        XCTAssertEqual(moved.movingSeconds, 60, accuracy: 0.01)
    }

    func testSlowTrafficCountsBothDistanceAndTime() throws {
        let samples = (0..<201).map { (mps: $0 <= 100 ? 4 / 3.6 : 20.0, course: 0.0) }
        let s = summary(track(samples))
        XCTAssertEqual(s.movingSeconds, 200, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(s.averageMovingSpeedKmh), (4 + 72) / 2, accuracy: 0.5)
    }

    func testTunnelGapKeepsDistanceAndMovingTime() {
        let before = straightTrack(from: origin, bearing: 90, speedKmh: 72, seconds: 10)
        let exit = GeoMath.destination(from: origin, bearing: 90, distance: 20 * 70)
        let after = straightTrack(from: exit, bearing: 90, speedKmh: 72, seconds: 10, startTime: t0.addingTimeInterval(70))
        let s = summary((before + after).compactMap(RidePoint.init(fix:)))
        XCTAssertEqual(s.distanceMeters, 1_600, accuracy: 2)
        XCTAssertEqual(s.movingSeconds, 80, accuracy: 0.01)
        XCTAssertEqual(s.maxSpeedKmh, 72, accuracy: 0.01)
    }

    func testEmptyAndSinglePoint() {
        let empty = summary([], end: 5)
        XCTAssertEqual(empty.distanceMeters, 0)
        XCTAssertEqual(empty.duration, 5)
        XCTAssertNil(empty.maxAccelerationG)
        XCTAssertEqual(summary(track([(20, 0)])).maxSpeedKmh, 0, "只有一點沒有佐證")
    }

    func testUnreliableFixesAreRejected() {
        XCTAssertNil(RidePoint(fix: VehicleFix(point: origin, speedMps: -1, course: nil, timestamp: t0)))
        XCTAssertNil(RidePoint(fix: VehicleFix(point: origin, speedMps: 10, course: 0, horizontalAccuracy: 500, timestamp: t0)))
        XCTAssertNil(RidePoint(fix: VehicleFix(point: GeoPoint(lat: .nan, lon: 121), speedMps: 10, course: 0, timestamp: t0)))
        XCTAssertNil(RidePoint(fix: VehicleFix(point: origin, speedMps: 10, course: -1, timestamp: t0))?.course)
    }

    func testFileRoundTripGivesTheSameSummary() throws {
        let points = track((0..<60).map { (mps: 12 + 4 * sin(Double($0) / 4), course: GeoMath.normalize(350 + Double($0) * 4)) })
        let text = ([RideLog.header] + points.map(RideLog.row)).joined(separator: "\n") + "\n"
        let loaded = RideLog.points(from: text)
        XCTAssertEqual(loaded.count, points.count)
        let (a, b) = (summary(points), summary(loaded))
        XCTAssertEqual(a.distanceMeters, b.distanceMeters, accuracy: 5)
        XCTAssertEqual(a.movingSeconds, b.movingSeconds, accuracy: 0.1)
        XCTAssertEqual(a.maxSpeedKmh, b.maxSpeedKmh, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(a.maxBrakingG), try XCTUnwrap(b.maxBrakingG), accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(a.maxCorneringG), try XCTUnwrap(b.maxCorneringG), accuracy: 0.01)
    }

    func testBrokenRowsAreSkipped() {
        let good = RideLog.row(RidePoint(time: t0, point: origin, accuracy: 5, speedMps: 10, course: nil))
        let later = RideLog.row(RidePoint(time: t0.addingTimeInterval(1), point: origin, accuracy: 5, speedMps: 11, course: 90))
        let text = [RideLog.header, good, "abc", "1,2,3", good, "nan,25,121,5,10,0", "9999999999,95,121,5,10,0",
                    later, "1800000002.00,25.0300"].joined(separator: "\r\n")
        let points = RideLog.points(from: text)
        XCTAssertEqual(points.map(\.speedMps), [10, 11], "重複時間、壞列和沒寫完的最後一列都跳過")
        XCTAssertNil(points[0].course)
        XCTAssertEqual(points[1].course, 90)
        XCTAssertEqual(RideLog.points(from: ""), [])
        XCTAssertEqual(RideLog.points(from: good), [], "沒有換行代表可能只寫到一半")
    }

    func testAltitudeColumnRoundTripAndOldFilesStillLoad() {
        let withAltitude = RidePoint(time: t0, point: origin, accuracy: 5, speedMps: 10, course: 90, altitude: -3.25)
        let without = RidePoint(time: t0.addingTimeInterval(1), point: origin, accuracy: 5, speedMps: 11, course: nil)
        XCTAssertTrue(RideLog.header.hasSuffix(",alt"))
        XCTAssertTrue(RideLog.row(without).hasSuffix(",,"), "沒有高度時兩個空欄")
        let loaded = RideLog.points(from: [RideLog.header, RideLog.row(withAltitude), RideLog.row(without)].joined(separator: "\n") + "\n")
        XCTAssertEqual(loaded.map(\.altitude), [-3.25, nil])
        // 2026-12-22 之前的檔案只有 6 欄
        let old = "time,lat,lon,accuracy,speed,course\n1800000000.00,25.000000,121.500000,5.0,10.00,90.0\n"
        XCTAssertEqual(RideLog.points(from: old).map(\.speedMps), [10])
        XCTAssertNil(RideLog.points(from: old).first?.altitude)
        XCTAssertEqual(RideLog.points(from: "1800000000.00,25.0,121.5,5.0,10.00,90.0,abc\n"), [], "高度欄壞掉整列跳過")
    }

    func testSummaryWithoutExpresswaysStillDecodes() throws {
        let old = #"{"start":0,"end":60,"distanceMeters":900,"movingSeconds":50,"maxSpeedKmh":88}"#
        XCTAssertNil(try JSONDecoder().decode(RideSummary.self, from: Data(old.utf8)).expressways)
        let segment = ExpresswaySegment(start: t0, end: t0.addingTimeInterval(120), name: "水源快速道路", from: "環河路", to: nil,
                                        distanceMeters: 3_000, elevatedFraction: 0.6, startPoint: origin, endPoint: origin,
                                        parts: [ExpresswayPart(start: t0, end: t0.addingTimeInterval(120), isFreeway: false)])
        let s = RideSummary(start: t0, end: t0.addingTimeInterval(600), distanceMeters: 9_000, movingSeconds: 500, maxSpeedKmh: 88,
                            expressways: ExpresswayAnalysis(usedBarometer: true, segments: [segment]))
        XCTAssertEqual(try JSONDecoder().decode(RideSummary.self, from: JSONEncoder().encode(s)), s)
        XCTAssertEqual(segment.averageSpeedKmh ?? 0, 90, accuracy: 0.01)
    }

    func testClock() {
        XCTAssertEqual(RideLog.clock(0), "0:00")
        XCTAssertEqual(RideLog.clock(754.9), "12:34")
        XCTAssertEqual(RideLog.clock(3_723), "1:02:03")
        XCTAssertEqual(RideLog.clock(-5), "0:00")
        XCTAssertEqual(RideLog.clock(.nan), "0:00")
    }

    func testSummaryCodableRoundTrip() throws {
        let s = RideSummary(start: t0, end: t0.addingTimeInterval(60), distanceMeters: 900, movingSeconds: 50,
                            maxSpeedKmh: 88, maxBrakingG: 0.4)
        XCTAssertEqual(try JSONDecoder().decode(RideSummary.self, from: JSONEncoder().encode(s)), s)
    }

    func testSliceInterpolatesEnds() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let points = (0..<5).map { i in
            RidePoint(time: t0.addingTimeInterval(Double(i) * 10), point: GeoPoint(lat: 25, lon: 121 + Double(i) * 0.001),
                      accuracy: 5, speedMps: 10, course: 90)
        }
        let part = RideLog.slice(points, from: t0.addingTimeInterval(5), to: t0.addingTimeInterval(25))
        XCTAssertEqual(part.count, 4)
        XCTAssertEqual(part[0].lon, 121.0005, accuracy: 1e-9)
        XCTAssertEqual(part[1].lon, 121.001, accuracy: 1e-9)
        XCTAssertEqual(part[3].lon, 121.0025, accuracy: 1e-9)
        // 超出路線的部分只畫到頭尾，完全沒重疊就不畫
        XCTAssertEqual(RideLog.slice(points, from: t0.addingTimeInterval(-50), to: t0.addingTimeInterval(5)).count, 2)
        XCTAssertTrue(RideLog.slice(points, from: t0.addingTimeInterval(60), to: t0.addingTimeInterval(70)).isEmpty)
        XCTAssertTrue(RideLog.slice([], from: t0, to: t0).isEmpty)
    }
}

import XCTest
@testable import SpeedCamCore

final class RideReplayTests: XCTestCase {
    /// 往北走，每秒一點；`gaps` 是這一點之前多隔了幾秒（距離照車速算）。
    private func ride(_ kmh: [Double], gaps: [Int: Double] = [:]) -> [RidePoint] {
        var p = origin, t = 0.0
        return kmh.enumerated().map { i, v in
            if i > 0 {
                let dt = 1 + (gaps[i] ?? 0)
                t += dt
                p = GeoMath.destination(from: p, bearing: 0, distance: SpeedUnit.mps(fromKmh: v) * dt)
            }
            return RidePoint(time: t0.addingTimeInterval(t), point: p, accuracy: 5, speedMps: SpeedUnit.mps(fromKmh: v), course: 0)
        }
    }

    private func replay(_ points: [RidePoint], lean: LeanTrack? = nil) throws -> RideReplay {
        try XCTUnwrap(RideReplay(points: points, lean: lean))
    }

    func testInterpolatesBetweenPoints() throws {
        let points = ride([36, 36, 46])
        let r = try replay(points)
        XCTAssertEqual(r.duration, 2)
        let m = r.moment(at: 1.5)
        XCTAssertEqual(try XCTUnwrap(m.speedKmh), 41, accuracy: 1e-6)
        XCTAssertEqual(m.time, t0.addingTimeInterval(1.5))
        XCTAssertEqual(m.distanceMeters, 10 + 46 / 3.6 / 2, accuracy: 0.05)
        XCTAssertEqual(m.point.lat, (points[1].point.lat + points[2].point.lat) / 2, accuracy: 1e-9)
        XCTAssertNil(m.lean)
    }

    func testClampsOutsideTheRide() throws {
        let points = ride([36, 50])
        let r = try replay(points)
        XCTAssertEqual(r.moment(at: -5).point, points[0].point)
        XCTAssertEqual(r.moment(at: 99).time, points[1].time)
        XCTAssertEqual(try XCTUnwrap(r.moment(at: 99).speedKmh), 50, accuracy: 1e-6)
        XCTAssertEqual(r.moment(at: .nan).time, points[0].time)
    }

    func testStopsAreShortened() throws {
        // 走 10 秒、停 60 秒、再走 10 秒
        let r = try replay(ride(Array(repeating: 36, count: 11) + Array(repeating: 0, count: 60) + Array(repeating: 36, count: 10)))
        // 停下和起步那兩步還算在動
        XCTAssertEqual(r.duration, 11 + RideReplay.keptStopSeconds + 10, accuracy: 1e-9)
        XCTAssertEqual(r.moment(at: 12).speedKmh, 0)
        XCTAssertGreaterThan(r.moment(at: 14.5).time.timeIntervalSince(t0), 70)
        // 第二次停等重新算
        let twice = try replay(ride([36, 36] + Array(repeating: 0, count: 30) + [36, 36] + Array(repeating: 0, count: 30) + [36]))
        XCTAssertEqual(twice.duration, 6 + 2 * RideReplay.keptStopSeconds, accuracy: 1e-9)
    }

    func testPausedLocationWhileParkedIsShortened() throws {
        // 停車時 iOS 會暫停定位：隔了半小時、只漂移幾公尺
        var points = ride([36, 36, 3, 0, 36, 36])
        for i in 4..<points.count { points[i].time.addTimeInterval(1_800) }
        let r = try replay(points)
        XCTAssertLessThan(r.duration, 15)
        XCTAssertEqual(r.runs, [0..<6])
    }

    func testTunnelHasNoSpeedAndBreaksTheCurve() throws {
        let r = try replay(ride(Array(repeating: 72, count: 20), gaps: [10: 30]))
        XCTAssertEqual(r.duration, 49, accuracy: 1e-9)
        XCTAssertNil(r.moment(at: 20).speedKmh)
        XCTAssertNotNil(r.moment(at: 9).speedKmh)
        XCTAssertNotNil(r.moment(at: 40).speedKmh)
        XCTAssertEqual(r.moment(at: 24.5).distanceMeters, 9 * 20 + 31 * 10, accuracy: 1)
        XCTAssertEqual(r.runs, [0..<10, 10..<20])
        let curve = r.speedCurve(buckets: 100)
        XCTAssertEqual(curve.count, 2)
        XCTAssertNil(RideReplay.height(of: curve, at: 0.5))
        XCTAssertEqual(try XCTUnwrap(RideReplay.height(of: curve, at: 0.1)), 72, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(RideReplay.height(of: curve, at: 1)), 72, accuracy: 1e-6)
    }

    func testFastestAndDistanceMatchTheSummary() throws {
        // 第 5 點是單點跳動，不算最快
        let speeds = [30, 40, 50, 48, 120, 48, 55, 66, 60, 0, 0, 20].map(Double.init)
        let points = ride(speeds, gaps: [8: 12])
        var statistics = RideStatistics(start: t0)
        for p in points { statistics.add(p) }
        let summary = statistics.summary(end: points[points.count - 1].time)
        let r = try replay(points)
        let fastest = try XCTUnwrap(r.fastest)
        XCTAssertEqual(fastest.kmh, summary.maxSpeedKmh, accuracy: 1e-9)
        XCTAssertEqual(fastest.kmh, 66, accuracy: 1e-6)
        XCTAssertEqual(fastest.position, 7, accuracy: 1e-9)
        XCTAssertEqual(r.totalMeters, summary.distanceMeters, accuracy: 1e-9)
    }

    func testCurveKeepsThePeakOfEachBucket() throws {
        var speeds = Array(repeating: 40.0, count: 1_000)
        speeds[499] = 50; speeds[500] = 60; speeds[501] = 50
        let curve = try replay(ride(speeds)).speedCurve(buckets: 50)
        XCTAssertEqual(curve.count, 1)
        XCTAssertLessThanOrEqual(curve[0].count, 51)
        XCTAssertEqual(try XCTUnwrap(curve[0].map(\.value).max()), 60, accuracy: 1e-6)
        XCTAssertEqual(curve[0].map(\.x), curve[0].map(\.x).sorted())
    }

    func testLeanFollowsRealTimeAcrossStops() throws {
        let points = ride([36, 36] + Array(repeating: 0, count: 60) + [36, 36, 36])
        var values = [LeanTrack.Value?](repeating: nil, count: points.count)
        values[63] = LeanTrack.Value(degrees: -31, isEstimate: true)
        values[64] = LeanTrack.Value(degrees: 20, isEstimate: false)
        let track = LeanTrack(start: t0, values: values)
        let r = try replay(points, lean: track)
        let peak = LeanAnalysis.Peak(degrees: 31, time: t0.addingTimeInterval(63.3), speedKmh: 36, point: points[63].point,
                                     course: 0, isEstimate: true)
        let m = r.moment(at: r.position(of: peak))
        XCTAssertEqual(m.time.timeIntervalSince(t0), 63, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(m.lean).degrees, -31, accuracy: 1e-3)
        XCTAssertEqual(m.lean?.isEstimate, true)
        XCTAssertNil(r.moment(at: 1).lean)
        XCTAssertEqual(r.leanCurve(buckets: 100).flatMap { $0 }.map(\.value), [-31, 20])
        XCTAssertTrue(try replay(points).leanCurve(buckets: 100).isEmpty)
    }

    func testPositionOfTimeIsTheInverse() throws {
        let r = try replay(ride([36, 40, 50, 60, 50], gaps: [3: 10]))
        for position in [0, 0.5, 2, 6.25, r.duration] {
            XCTAssertEqual(r.position(of: r.moment(at: position).time), position, accuracy: 1e-6)
        }
        XCTAssertEqual(r.position(of: t0.addingTimeInterval(-9)), 0)
        XCTAssertEqual(r.position(of: t0.addingTimeInterval(999)), r.duration)
    }

    func testSpeedStopsCoverBothEnds() throws {
        let r = try replay(ride((0..<500).map { 30 + Double($0 % 7) }))
        let stops = r.speedStops(in: 0..<500, limit: 100)
        XCTAssertLessThanOrEqual(stops.count, 101)
        XCTAssertEqual(stops.first?.index, 0)
        XCTAssertEqual(stops.last?.index, 499)
        XCTAssertTrue(stops.allSatisfy { $0.kmh >= 30 && $0.kmh <= 36 })
        XCTAssertEqual(r.speedStops(in: 7..<8, limit: 100).map(\.index), [7])
    }

    func testSpeedFraction() throws {
        let fast = try replay(ride(Array(repeating: 100, count: 5)))
        XCTAssertEqual(fast.speedFraction(100), 1)
        XCTAssertEqual(fast.speedFraction(0), 0)
        XCTAssertEqual(fast.speedFraction(57.5), 0.5, accuracy: 1e-9)
        // 整趟都很慢時，不會用到最快的顏色
        XCTAssertLessThan(try replay(ride(Array(repeating: 15, count: 5))).speedFraction(15), 0.3)
    }

    func testNothingToReplay() {
        XCTAssertNil(RideReplay(points: []))
        XCTAssertNil(RideReplay(points: ride([30])))
        XCTAssertNil(RideReplay(points: ride([0, 0, 0, 0])))
    }

    // MARK: 每秒的傾角

    func testLeanTrackStoresOneByteAndSurvivesJSON() throws {
        let values: [LeanTrack.Value?] = [nil, LeanTrack.Value(degrees: -43.4, isEstimate: false), LeanTrack.Value(degrees: 43.4, isEstimate: true),
                                          LeanTrack.Value(degrees: 0, isEstimate: false), LeanTrack.Value(degrees: 90, isEstimate: true),
                                          LeanTrack.Value(degrees: -90, isEstimate: false), LeanTrack.Value(degrees: .nan, isEstimate: false)]
        let track = LeanTrack(start: t0, values: values)
        let back = try JSONDecoder().decode(LeanTrack.self, from: JSONEncoder().encode(track))
        XCTAssertEqual(back, track)
        XCTAssertEqual((0..<back.count).map { back[$0]?.degrees }, [nil, -43, 43, 0, 62, -63, nil])
        XCTAssertEqual((0..<back.count).map { back[$0]?.isEstimate }, [nil, false, true, false, true, false, nil])
        XCTAssertNil(back[-1])
        XCTAssertNil(back[7])
        // 內插；旁邊沒有值就用近的那一秒
        XCTAssertEqual(back.value(at: t0.addingTimeInterval(3.25))?.degrees, 15.5)
        XCTAssertEqual(back.value(at: t0.addingTimeInterval(0.8))?.degrees, -43)
        XCTAssertNil(back.value(at: t0.addingTimeInterval(0.3)))
        XCTAssertNil(back.value(at: t0.addingTimeInterval(-30)))
        XCTAssertNil(back.value(at: t0.addingTimeInterval(30)))
    }

    func testOldLeanResultWithoutTrackStillReads() throws {
        let old = try JSONDecoder().decode(LeanAnalysis.self, from: Data(#"{"version":1,"method":"gyroscope"}"#.utf8))
        XCTAssertNil(old.track)
        XCTAssertFalse(old.isCurrent)
    }
}

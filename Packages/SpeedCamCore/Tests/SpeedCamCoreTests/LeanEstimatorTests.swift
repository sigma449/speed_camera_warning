import XCTest
@testable import SpeedCamCore

/// 三趟合成騎乘（隨機產生的車速與彎，不是實際路線），用 App 的檔案格式存；結果要和 Python 試算逐項一致。
final class LeanParityTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Case: Decodable {
            let name: String
            let ride: String
            let motion: Data
            let expected: Expected
        }

        struct Expected: Decodable {
            let method: String
            let delay: Double
            let epochs: [Epoch]
            let left: Peak?
            let right: Peak?
        }

        struct Peak: Decodable {
            let degrees: Double
            let time: Double
            let isEstimate: Bool
        }

        struct Epoch: Decodable {
            let first: Double, last: Double
            let straights: Int
            let verdict: String
            let up: [Double]?, forward: [Double]?
            let forwardError: Double?, axes: Double?, gpsDifference: Double?, slope: Double?, follow: Double?, corner: Double?
            let compared: Int?, bends: Int?, stops: Int?, seats: Int?
            let stopTurn: Double?, seat: Double?
        }

        let cases: [Case]
    }

    private static let start = 1_800_000_000.0

    private func fixture() throws -> Fixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "lean_parity", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    func testMatchesPythonTrial() throws {
        let fixture = try fixture()
        XCTAssertEqual(fixture.cases.map(\.expected.method), ["gyroscope", "mixed", "tooShort"])
        for c in fixture.cases {
            let points = RideLog.points(from: c.ride)
            let motion = try XCTUnwrap(MotionLog.decode(c.motion), c.name)
            XCTAssertEqual(motion.vehicle, .motorcycleRedYellow)
            XCTAssertEqual(motion.start.timeIntervalSince1970, Self.start)
            let result = LeanEstimator.run(points: points, motion: motion.samples)
            XCTAssertEqual(result.origin, Self.start, c.name)
            XCTAssertEqual(result.delay, c.expected.delay, c.name)
            XCTAssertEqual(result.analysis.method.rawValue, c.expected.method, c.name)
            XCTAssertEqual(result.stages.count, c.expected.epochs.count, c.name)
            for (got, want) in zip(result.stages, c.expected.epochs) {
                let name = "\(c.name) \(want.first)"
                XCTAssertEqual(got.seconds, Int(want.first)..<Int(want.last), name)
                XCTAssertEqual(got.straightSeconds, want.straights, name)
                XCTAssertEqual(got.verdict.rawValue, want.verdict, name)
                check(got.up, want.up, name)
                check(got.forward, want.forward, name)
                guard want.verdict != "tooShort" else { continue }
                for (a, b, label) in [(got.forwardError, want.forwardError, "forwardError"), (got.axisSpread, want.axes, "axes"),
                                      (got.gpsDifference, want.gpsDifference, "gpsDifference"), (got.gpsSlope, want.slope, "slope"),
                                      (got.follow, want.follow, "follow"), (got.cornerMotion, want.corner, "corner"),
                                      (got.stopTurn, want.stopTurn, "stopTurn"), (got.seatSpread, want.seat, "seat")] {
                    XCTAssertEqual(a, try XCTUnwrap(b), accuracy: 0.001, "\(name) \(label)")
                }
                XCTAssertEqual([got.comparedSeconds, got.bendSeconds, got.stops, got.seats],
                               [want.compared, want.bends, want.stops, want.seats], name)
            }
            check(result.analysis.left, c.expected.left, delay: result.delay, "\(c.name) 左")
            check(result.analysis.right, c.expected.right, delay: result.delay, "\(c.name) 右")
            try checkTrack(result.analysis, points: points, c.name)
        }
    }

    /// 每秒一筆的傾角：涵蓋整趟，最大的那一秒和摘要相同，其他都不會更大。
    private func checkTrack(_ analysis: LeanAnalysis, points: [RidePoint], _ name: String) throws {
        let track = try XCTUnwrap(analysis.track, name)
        XCTAssertLessThanOrEqual(track.start, points[0].time, name)
        XCTAssertGreaterThanOrEqual(track.start.addingTimeInterval(Double(track.count)), points[points.count - 1].time, name)
        let all = (0..<track.count).compactMap { track[$0] }
        XCTAssertFalse(all.isEmpty, name)
        for (peak, side) in [(analysis.left, -1.0), (analysis.right, 1.0)] {
            guard let peak else { continue }
            let second = Int((peak.time.timeIntervalSince1970 - track.start.timeIntervalSince1970).rounded())
            let stored = try XCTUnwrap(track[second], name)
            XCTAssertEqual(stored.degrees * side, peak.degrees, accuracy: 0.51, name)
            XCTAssertEqual(stored.isEstimate, peak.isEstimate, name)
            XCTAssertLessThanOrEqual(try XCTUnwrap(all.map { $0.degrees * side }.max()), peak.degrees.rounded(), name)
        }
    }

    private func check(_ got: SIMD3<Double>?, _ want: [Double]?, _ name: String) {
        guard let want, want.count == 3 else { return XCTAssertNil(got, name) }
        guard let got else { return XCTFail("\(name) 沒有方向") }
        for (a, b) in zip([got.x, got.y, got.z], want) { XCTAssertEqual(a, b, accuracy: 1e-5, name) }
    }

    private func check(_ got: LeanAnalysis.Peak?, _ want: Fixture.Peak?, delay: Double, _ name: String) {
        guard let want else { return XCTAssertNil(got, name) }
        guard let got else { return XCTFail("\(name) 沒有結果") }
        XCTAssertEqual(got.degrees, want.degrees, accuracy: 0.001, name)
        XCTAssertEqual(got.isEstimate, want.isEstimate, name)
        // 陀螺儀的時間換成 GPS 的時間軸，地圖上的位置才對得到
        XCTAssertEqual(got.time.timeIntervalSince1970 - Self.start, want.time + (want.isEstimate ? 0 : delay), accuracy: 0.001, name)
    }
}

/// 照物理公式直接寫出感測器讀數（和 Python 模擬無關）：確認左右、正負號和各種缺資料的情況。
final class LeanEstimatorTests: XCTestCase {
    private typealias Vector = SIMD3<Double>

    /// 一段騎乘：每 0.1 秒的車速、加速、傾角。右傾為正。
    private struct Ride {
        var speed: [Double] = []
        var lean: [Double] = []

        /// 等速或等加速直行。
        mutating func straight(_ seconds: Double, to mps: Double) {
            let from = speed.last ?? mps, count = Int(seconds * 10)
            for i in 1...count {
                speed.append(from + (mps - from) * Double(i) / Double(count))
                lean.append(0)
            }
        }

        /// 等速過彎，頭尾各 1.5 秒平順地傾下去、扶起來。
        mutating func corner(_ degrees: Double, seconds: Double) {
            let count = Int(seconds * 10), mps = speed.last ?? 15
            for i in 0..<count {
                let edge = min(1, min(Double(i), Double(count - 1 - i)) / 15)
                speed.append(mps)
                lean.append(GeoMath.rad(degrees) * (1 - cos(.pi * edge)) / 2)
            }
        }

        func turnRate(_ i: Int) -> Double {
            speed[i] < 1 ? 0 : LeanEstimator.gravity * tan(lean[i] / LeanEstimator.tyre) / speed[i]
        }
    }

    /// 60 km/h 上下的市區騎乘：起步、加減速、左右彎、兩次停車。
    private func ride(right: Double = 32, left: Double = 24) -> Ride {
        var r = Ride()
        r.straight(5, to: 0.01)
        for _ in 0..<2 {
            r.straight(8, to: 17)
            r.straight(12, to: 17)
            r.corner(right, seconds: 7)
            r.straight(6, to: 13)
            r.straight(5, to: 13)
            r.corner(-left, seconds: 7)
            r.straight(6, to: 17)
            r.straight(6, to: 17)
            r.corner(right * 0.7, seconds: 6)
            r.straight(6, to: 17)
            r.straight(7, to: 0.01)
            r.straight(8, to: 0.01)
        }
        return r
    }

    /// 手機座標＝把車身座標（x 前、y 左、z 上）轉一個固定的角度。
    private struct Mount {
        var x = Vector(0.36, 0.48, -0.8), y = Vector(-0.8, 0.6, 0), z = Vector(0.48, 0.64, 0.6)
        func phone(_ body: Vector) -> Vector { x * body.x + y * body.y + z * body.z }
    }

    /// iOS 的讀數：角速度用右手定則；加速度是「重力＋使用者加速度」，和支撐力相反。
    private func motion(_ r: Ride, mount: Mount = Mount(), pocket: (Int, Double) -> Double = { _, _ in 0 }) -> [MotionSample] {
        r.speed.indices.map { i in
            let last = r.speed.count - 1, a = max(0, i - 1), b = min(last, i + 1), dt = Double(b - a) / 10
            let phi = r.lean[i], turn = r.turnRate(i), v = r.speed[i]
            let roll = (r.lean[b] - r.lean[a]) / dt, push = (r.speed[b] - r.speed[a]) / dt
            var spin = Vector(roll, -turn * sin(phi), -turn * cos(phi))
            // 支撐力：往前是加速，往右是向心力，往上是重力；再轉到傾斜的車身
            let side = -v * turn, up = LeanEstimator.gravity
            var force = Vector(push, side * cos(phi) + up * sin(phi), -side * sin(phi) + up * cos(phi))
            // 放口袋：手機另外繞著「前」晃
            let sway = pocket(i, phi), swayRate = (pocket(b, r.lean[b]) - pocket(a, r.lean[a])) / dt
            func tilted(_ q: Vector) -> Vector {
                Vector(q.x, q.y * cos(sway) + q.z * sin(sway), -q.y * sin(sway) + q.z * cos(sway))
            }
            spin = tilted(spin) + Vector(swayRate, 0, 0)
            force = tilted(force)
            return MotionSample(time: t0.addingTimeInterval(Double(i) / 10), rotation: mount.phone(spin),
                                acceleration: -mount.phone(force) / LeanEstimator.gravity)
        }
    }

    /// 每秒一筆 GPS；`delay` 秒前的車速與方向。
    private func points(_ r: Ride, delay: Double = 0) -> [RidePoint] {
        var course = 80.0, courses: [Double] = [], p = origin
        for i in r.speed.indices {
            course += GeoMath.deg(r.turnRate(i)) / 10
            courses.append(GeoMath.normalize(course))
        }
        return stride(from: 0, to: r.speed.count, by: 10).map { i in
            let j = max(0, i - Int(delay * 10))
            p = GeoMath.destination(from: p, bearing: courses[j], distance: r.speed[j])
            return RidePoint(time: t0.addingTimeInterval(Double(i) / 10), point: p, accuracy: 5, speedMps: r.speed[j],
                             course: r.speed[j] < 1 ? nil : courses[j])
        }
    }

    func testMountedPhoneMeasuresBothSidesInAnyOrientation() throws {
        let r = ride()
        for (delay, mount) in [(0.0, Mount()), (1.0, Mount(x: Vector(0, 0, 1), y: Vector(-1, 0, 0), z: Vector(0, -1, 0)))] {
            let result = LeanEstimator.run(points: points(r, delay: delay), motion: motion(r, mount: mount))
            XCTAssertEqual(result.stages.map(\.verdict), [.fixed])
            XCTAssertEqual(LeanEstimator.angle(try XCTUnwrap(result.stages[0].up), mount.phone(Vector(0, 0, 1))), 0, accuracy: 1)
            XCTAssertEqual(LeanEstimator.angle(try XCTUnwrap(result.stages[0].forward), mount.phone(Vector(1, 0, 0))), 0, accuracy: 3)
            XCTAssertEqual(result.delay, delay, accuracy: 0.3)
            XCTAssertEqual(result.analysis.method, .gyroscope)
            let right = try XCTUnwrap(result.analysis.right), left = try XCTUnwrap(result.analysis.left)
            XCTAssertEqual(right.degrees, 32, accuracy: 1.5)
            XCTAssertEqual(left.degrees, 24, accuracy: 1.5)
            XCTAssertFalse(right.isEstimate)
            XCTAssertEqual(left.speedKmh, 13 * 3.6, accuracy: 2, "寫的是那個彎的車速")
            XCTAssertNotNil(right.course)
        }
    }

    func testHandlingThePhoneWhileStoppedIsStillMounted() throws {
        // 2026-12-31 實車：出發前裝上、到了拿下來晃得很大，整趟被當成口袋
        var r = Ride()
        r.straight(20, to: 0.01)
        let city = ride()
        r.speed += city.speed
        r.lean += city.lean
        r.straight(20, to: 0.01)
        let count = r.speed.count
        let hand: (Int, Double) -> Double = { i, _ in i < 180 || i >= count - 180 ? GeoMath.rad(50) * sin(Double(i) / 6) : 0 }
        let result = LeanEstimator.run(points: points(r), motion: motion(r, pocket: hand))
        XCTAssertEqual(result.stages.map(\.verdict), [.fixed])
        XCTAssertEqual(result.analysis.method, .gyroscope)
        XCTAssertEqual(try XCTUnwrap(result.analysis.right).degrees, 32, accuracy: 1.5)
        XCTAssertEqual(try XCTUnwrap(result.analysis.left).degrees, 24, accuracy: 1.5)
    }

    func testUnevenGPSDelayIsNotAMismatch() throws {
        // iPhone 7 的 GPS 忽快忽慢：前半趟準時、後半趟慢 2.5 秒
        let r = ride(), onTime = points(r), late = points(r, delay: 2.5), half = onTime.count / 2
        let mixed = onTime.indices.map { i -> RidePoint in
            var p = onTime[i]
            if i >= half {
                p.speedMps = late[i].speedMps
                p.course = late[i].course
            }
            return p
        }
        let result = LeanEstimator.run(points: mixed, motion: motion(r))
        XCTAssertEqual(result.stages.map(\.verdict), [.fixed])
        XCTAssertFalse(try XCTUnwrap(result.analysis.right).isEstimate)
        XCTAssertEqual(try XCTUnwrap(result.analysis.right).degrees, 32, accuracy: 2)
    }

    func testSlowCornerIsMeasuredByTheGyroscopeOnly() throws {
        // 時速 14 公里的路口轉彎：GPS 的方向不準、不估計，固定的手機照樣量得到
        var r = ride(right: 20, left: 18)
        r.straight(6, to: 15)
        r.straight(8, to: 4)
        r.corner(24, seconds: 7)
        r.straight(5, to: 4)
        r.straight(8, to: 0.01)
        let p = points(r)
        let mounted = LeanEstimator.analyse(points: p, motion: motion(r))
        let right = try XCTUnwrap(mounted.right)
        XCTAssertFalse(right.isEstimate)
        XCTAssertEqual(right.degrees, 24, accuracy: 1.5)
        XCTAssertEqual(right.speedKmh, 14.4, accuracy: 1)
        let track = try XCTUnwrap(mounted.track)
        XCTAssertEqual(try XCTUnwrap(track.value(at: right.time)).degrees, 24, accuracy: 2)
        XCTAssertNil(LeanEstimator.analyse(points: p, motion: []).track?.value(at: right.time))
        // 停著的時候還是沒有數字
        XCTAssertNil(track.value(at: p[p.count - 1].time))
    }

    func testPeakPositionIsInsideThatCorner() throws {
        let r = ride(), p = points(r)
        let left = try XCTUnwrap(LeanEstimator.analyse(points: p, motion: motion(r)).left)
        let nearest = try XCTUnwrap(r.lean.indices.filter { r.lean[$0] < GeoMath.rad(-20) }
            .map { abs(t0.addingTimeInterval(Double($0) / 10).timeIntervalSince(left.time)) }.min())
        XCTAssertLessThan(nearest, 1)
        let onRoute = try XCTUnwrap(RideLog.slice(p, from: left.time, to: left.time).first)
        XCTAssertEqual(GeoMath.distance(onRoute, left.point), 0, accuracy: 0.01)
    }

    func testPhoneThatFollowsTheBodyUsesGPS() throws {
        let r = ride(), stops = r.speed.map { $0 < 1 }
        // 過彎時身體少傾一半，停車時整個轉 25 度
        let sway: (Int, Double) -> Double = { i, phi in stops[i] ? GeoMath.rad(25) : -0.5 * phi }
        let result = LeanEstimator.analyse(points: points(r), motion: motion(r, pocket: sway))
        XCTAssertEqual(result.method, .pocket)
        let right = try XCTUnwrap(result.right)
        XCTAssertTrue(right.isEstimate)
        XCTAssertEqual(right.degrees, 32, accuracy: 5, "GPS 每秒一筆，會略低")
        XCTAssertLessThan(right.degrees, 32.5)
    }

    func testPhoneMountedMidwayKeepsBothMethods() throws {
        // 前半趟在口袋（右彎 38 度），停車時裝上手機架，後半趟左彎 40 度
        let first = ride(right: 38, left: 15), second = ride(right: 20, left: 40)
        var all = first
        all.speed += second.speed
        all.lean += second.lean
        let stops = all.speed.map { $0 < 1 }, change = first.speed.count - 20
        let pocket = motion(all, mount: Mount(), pocket: { i, phi in stops[i] ? GeoMath.rad(30) : -0.5 * phi })
        let mounted = motion(all, mount: Mount(x: Vector(0, 1, 0), y: Vector(0, 0, 1), z: Vector(1, 0, 0)))
        let result = LeanEstimator.run(points: points(all), motion: Array(pocket[..<change]) + Array(mounted[change...]))
        XCTAssertEqual(result.stages.map { $0.verdict == .fixed }, [false, true])
        XCTAssertEqual(result.analysis.method, .mixed)
        let right = try XCTUnwrap(result.analysis.right), left = try XCTUnwrap(result.analysis.left)
        XCTAssertTrue(right.isEstimate)
        XCTAssertEqual(right.degrees, 38, accuracy: 6)
        XCTAssertFalse(left.isEstimate)
        XCTAssertEqual(left.degrees, 40, accuracy: 2)
    }

    func testMissingMotionFallsBackToGPS() throws {
        let r = ride(), p = points(r)
        let none = LeanEstimator.analyse(points: p, motion: [])
        XCTAssertEqual(none.method, .noSensor)
        XCTAssertEqual(try XCTUnwrap(none.right).degrees, 32, accuracy: 5)
        XCTAssertTrue(try XCTUnwrap(none.right).isEstimate)
        // 只有前 90 秒有資料：那段用陀螺儀，後面整段缺的用 GPS
        let part = LeanEstimator.analyse(points: p, motion: Array(motion(r)[..<900]))
        XCTAssertEqual(part.method, .partial)
        // 手機時間被改過而跑到別天的資料不能用，也不能讓記憶體爆掉
        let moved = motion(r).map {
            MotionSample(time: $0.time.addingTimeInterval(40 * 86_400), rotation: $0.rotation, acceleration: $0.acceleration)
        }
        XCTAssertEqual(LeanEstimator.analyse(points: p, motion: moved).method, .noSensor)
        XCTAssertEqual(LeanEstimator.analyse(points: [], motion: motion(r)), LeanAnalysis(method: .noSensor, left: nil, right: nil))
    }

    func testShortRideSaysItCouldNotCalibrate() {
        var r = Ride()
        r.straight(6, to: 14)
        r.corner(25, seconds: 6)
        r.straight(4, to: 14)
        let result = LeanEstimator.analyse(points: points(r), motion: motion(r))
        XCTAssertEqual(result.method, .tooShort)
        XCTAssertEqual(result.right?.isEstimate, true)
    }

    func testStraightRideHasNoPeak() throws {
        var r = Ride()
        r.straight(8, to: 16)
        r.straight(40, to: 20)
        r.corner(6, seconds: 8)
        r.straight(20, to: 15)
        let result = LeanEstimator.analyse(points: points(r), motion: motion(r))
        XCTAssertEqual(result.method, .gyroscope)
        XCTAssertNil(result.left)
        XCTAssertNil(result.right)
        let track = try XCTUnwrap(result.track)
        XCTAssertTrue((0..<track.count).allSatisfy { abs(track[$0]?.degrees ?? 0) <= 10 })
    }

    func testTurningHandlebarsWhileStoppedIsNotALean() {
        // 停著把龍頭（和上面的手機）左右打到底：沒有車速，不算傾角
        var r = ride(right: 14, left: 14)
        r.straight(20, to: 0.01)
        var m = motion(r)
        for i in (r.speed.count - 150)..<r.speed.count { m[i].rotation += Mount().phone(Vector(0.8, 0, 1.5)) * sin(Double(i) / 5) }
        let result = LeanEstimator.analyse(points: points(r), motion: m)
        XCTAssertLessThan(result.right?.degrees ?? 0, 17)
        XCTAssertLessThan(result.left?.degrees ?? 0, 17)
    }

    func testOldRideSummaryStillDecodes() throws {
        let old = Data(#"{"start":1,"end":2,"distanceMeters":3,"movingSeconds":4,"maxSpeedKmh":5}"#.utf8)
        let summary = try JSONDecoder().decode(RideSummary.self, from: old)
        XCTAssertNil(summary.vehicle)
        XCTAssertNil(summary.lean)
        var new = summary
        new.vehicle = .motorcycleWhite
        new.lean = LeanAnalysis(method: .gyroscope, left: nil, right: LeanAnalysis.Peak(
            degrees: 33, time: t0, speedKmh: 52, point: origin, course: nil, isEstimate: false))
        XCTAssertEqual(try JSONDecoder().decode(RideSummary.self, from: JSONEncoder().encode(new)), new)
        XCTAssertEqual(new.lean?.isCurrent, true)
    }
}

final class MotionLogTests: XCTestCase {
    private func samples(_ count: Int) -> [MotionSample] {
        (0..<count).map { i in
            MotionSample(time: t0.addingTimeInterval(Double(i) / 10 + 0.05), rotation: SIMD3(0.1, -0.25, Double(i) / 100),
                         acceleration: SIMD3(-0.5, 0.25, -0.8125), shake: 0.125)
        }
    }

    func testAveragerMakesOneSampleEveryTenthOfASecond() throws {
        var averager = MotionAverager()
        var out: [MotionSample] = []
        for i in 0..<100 {
            // 加速度在 z 軸上下各 0.5 G 震動
            let a = SIMD3(0, 0, i % 2 == 0 ? -1.5 : -0.5)
            if let s = averager.add(time: t0.addingTimeInterval(Double(i) / 100 + 0.004), rotation: SIMD3(Double(i), 0, 0), acceleration: a) {
                out.append(s)
            }
        }
        XCTAssertEqual(out.count, 9)
        XCTAssertEqual(out[0].rotation.x, 4.5, accuracy: 1e-9)
        XCTAssertEqual(out[3].rotation.x, 34.5, accuracy: 1e-9)
        XCTAssertEqual(out[0].time.timeIntervalSince(t0), 0.049, accuracy: 1e-4)
        XCTAssertEqual(out[0].acceleration.z, -1, accuracy: 1e-9)
        XCTAssertEqual(out[0].shake, 0.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(averager.flush()).rotation.x, 94.5, accuracy: 1e-9)
        XCTAssertNil(averager.flush())
        XCTAssertNil(averager.add(time: t0, rotation: SIMD3(.nan, 0, 0), acceleration: .zero))
        XCTAssertNil(averager.flush(), "壞掉的讀數不算")
    }

    func testFileRoundTrip() throws {
        let written = samples(25)
        var data = MotionLog.header(start: t0, vehicle: .motorcycleWhite)
        XCTAssertEqual(data.count, 16)
        data += MotionLog.records(Array(written[..<10]), since: t0)
        data += MotionLog.records(Array(written[10...]), since: t0)
        XCTAssertEqual(data.count, 16 + 25 * 18)
        let read = try XCTUnwrap(MotionLog.decode(data))
        XCTAssertEqual(read.start, t0)
        XCTAssertEqual(read.vehicle, .motorcycleWhite)
        XCTAssertEqual(read.samples.count, 25)
        for (a, b) in zip(read.samples, written) {
            XCTAssertEqual(a.time.timeIntervalSince(b.time), 0, accuracy: 0.001)
            XCTAssertEqual(LeanEstimator.length(a.rotation - b.rotation), 0, accuracy: 0.0005)
            XCTAssertEqual(a.acceleration, b.acceleration)
            XCTAssertEqual(a.shake, b.shake)
        }
        // App 中途被結束：最後一筆只寫到一半
        XCTAssertEqual(MotionLog.decode(data.dropLast(7))?.samples.count, 24)
        XCTAssertEqual(MotionLog.decode(data.prefix(16))?.samples, [])
        XCTAssertNil(MotionLog.decode(data.prefix(15)))
        XCTAssertNil(MotionLog.decode(Data("time,lat,lon,accuracy,speed,course,alt\n".utf8)))
        var newer = data
        newer[4] = 9
        XCTAssertNil(MotionLog.decode(newer), "版本不認得就不要猜")
    }

    func testOutOfRangeAndBackwardRecordsAreSafe() throws {
        let big = MotionSample(time: t0, rotation: SIMD3(99, -99, .nan), acceleration: SIMD3(99, 0, 0), shake: 99)
        let early = MotionSample(time: t0.addingTimeInterval(-1), rotation: .zero, acceleration: .zero)
        let data = MotionLog.header(start: t0, vehicle: .motorcycleRedYellow)
            + MotionLog.records([big, early, big] + samples(1), since: t0)
        let read = try XCTUnwrap(MotionLog.decode(data)).samples
        XCTAssertEqual(read.count, 2, "開始之前的不寫，時間沒有往前的不讀")
        XCTAssertEqual(read[0].rotation.x, 16.38, accuracy: 0.01)
        XCTAssertEqual(read[0].rotation.y, -16.38, accuracy: 0.01)
        XCTAssertTrue(read[0].rotation.z.isFinite)
    }

    func testTripLogRowCarriesTheSameRecords() throws {
        XCTAssertNil(TripLog.row(motion: []))
        let written = samples(10)
        let row = try XCTUnwrap(TripLog.row(motion: written))
        let fields = row.split(separator: ",", omittingEmptySubsequences: false)
        XCTAssertEqual(fields.count, 9, "欄數和其他列相同")
        XCTAssertEqual(fields[1], "motion")
        let data = try XCTUnwrap(Data(base64Encoded: String(fields[8])))
        let read = MotionLog.samples(from: [UInt8](data)[...], since: written[0].time)
        XCTAssertEqual(read.count, 10)
        XCTAssertEqual(read[9].time.timeIntervalSince(written[9].time), 0, accuracy: 0.001)
    }
}

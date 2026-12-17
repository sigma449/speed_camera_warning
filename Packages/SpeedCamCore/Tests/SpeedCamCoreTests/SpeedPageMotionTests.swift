import XCTest
@testable import SpeedCamCore

final class SpeedPageMotionTests: XCTestCase {
    private func run(_ motion: inout SpeedPageMotion, seconds: Double, speed: Double, shown: Bool = true) {
        for _ in 0..<Int((seconds * 60).rounded()) {
            motion.advance(seconds: 1.0 / 60, targetSpeedKmh: speed, isShown: shown)
        }
    }

    private func moving(speed: Double = 60, seconds: Double = 5) -> SpeedPageMotion {
        var motion = SpeedPageMotion()
        run(&motion, seconds: seconds, speed: speed)
        return motion
    }

    private func content(cruising: Bool = true, phase: AlertPhase? = nil, overspeed: Bool = false,
                         approaching: Bool = false, sectionRemaining: Double? = nil,
                         sectionOverspeed: Bool = false) -> SpeedPageContent {
        let section = SpeedSection(id: "section", name: "台64線", start: GeoPoint(lat: 25, lon: 121.5),
                                   end: GeoPoint(lat: 25, lon: 121.52), lengthMeters: 3_800, speedLimit: 60)
        let start = Date(timeIntervalSince1970: 0)
        let status = sectionRemaining.map {
            SectionStatus(section: section, startTime: start, elapsed: 10, minimumSeconds: 63, remainingSeconds: $0,
                          earliestExit: start.addingTimeInterval(63), traveledMeters: 2_700, remainingMeters: 1_100,
                          averageKmh: 60, suggestedMaxKmh: 70, effectiveLimitKmh: 70, isOverspeed: sectionOverspeed)
        }
        let target = phase.map {
            CameraTarget(camera: Camera(id: "fixed", type: .fixed, lat: 25, lon: 121.5, speedLimit: 50),
                         distance: 280, phase: $0, isOverspeed: overspeed)
        }
        return SpeedPageContent(isCruising: cruising, section: status, cameraTarget: target,
                                approach: approaching ? SectionApproach(section: section, distance: 280) : nil,
                                currentSpeedKmh: 48, settings: AlertSettings())
    }

    func testHiddenOnlyWhenOverspeedOrNotCruising() {
        for shown in [content(), content(phase: .approaching), content(phase: .pre), content(phase: .near),
                      content(approaching: true), content(sectionRemaining: 52), content(sectionRemaining: 0)] {
            XCTAssertTrue(SpeedPageMotion.isShown(content: shown), shown.title)
        }
        for hidden in [content(phase: .approaching, overspeed: true), content(phase: .pre, overspeed: true),
                       content(phase: .near, overspeed: true), content(sectionRemaining: 52, sectionOverspeed: true),
                       content(phase: .near, overspeed: true, sectionRemaining: 52), content(cruising: false)] {
            XCTAssertFalse(SpeedPageMotion.isShown(content: hidden), hidden.title)
        }
    }

    func testFlowSpeedIsProportionalToVehicleSpeed() {
        func distancePerSecond(_ speed: Double) -> Double {
            var motion = moving(speed: speed, seconds: 10)
            let before = motion.travel
            run(&motion, seconds: 1, speed: speed)
            return motion.travel - before
        }
        XCTAssertEqual(distancePerSecond(100), 1, accuracy: 0.001)
        XCTAssertEqual(distancePerSecond(50), 0.5, accuracy: 0.001)
        XCTAssertEqual(distancePerSecond(20), 0.2, accuracy: 0.001)
        XCTAssertEqual(distancePerSecond(400), 1.4, accuracy: 0.001, "異常車速要有上限")
    }

    func testSpeedChangesSmoothlyBetweenLocationUpdates() {
        var motion = moving(speed: 40, seconds: 10)
        motion.advance(seconds: 1.0 / 60, targetSpeedKmh: 60, isShown: true)
        XCTAssertLessThan(motion.speedKmh, 41)
        run(&motion, seconds: 3, speed: 60)
        XCTAssertEqual(motion.speedKmh, 60, accuracy: 0.5)
    }

    func testFadesOutQuicklyWhenOverspeedAndReturnsAtTheSameFlow() {
        var motion = moving()
        XCTAssertEqual(motion.opacity, 1)
        run(&motion, seconds: SpeedPageMotion.fadeSeconds / 2, speed: 60, shown: false)
        XCTAssertEqual(motion.opacity, 0.5, accuracy: 0.05)
        run(&motion, seconds: SpeedPageMotion.fadeSeconds / 2 + 0.05, speed: 60, shown: false)
        XCTAssertEqual(motion.opacity, 0)

        // 收起期間不重畫；再出現時接著原本的流速，不從靜止重新起步。
        let hidden = motion
        motion.advance(seconds: 30, targetSpeedKmh: 60, isShown: true)
        XCTAssertEqual(motion.speedKmh, hidden.speedKmh, accuracy: 0.1)
        XCTAssertLessThan(motion.travel - hidden.travel, 0.1)
        XCTAssertLessThan(motion.opacity, 0.2)
        run(&motion, seconds: SpeedPageMotion.fadeSeconds, speed: 60)
        XCTAssertEqual(motion.opacity, 1)
    }

    func testStoppingFreezesInPlaceWithoutFading() {
        var motion = moving(speed: 140, seconds: 10)
        run(&motion, seconds: SpeedPageMotion.settleSeconds, speed: 0)
        XCTAssertEqual(motion.speedKmh, 0)
        XCTAssertEqual(motion.opacity, 1)
        XCTAssertFalse(motion.roadDashes().isEmpty)

        let parked = motion
        run(&motion, seconds: 30, speed: 3)
        XCTAssertEqual(motion, parked, "停車時的定位漂移不能讓動畫慢慢爬")
        run(&motion, seconds: 1, speed: 30)
        XCTAssertGreaterThan(motion.travel, parked.travel)

        var opened = SpeedPageMotion()
        run(&opened, seconds: 1, speed: 0)
        XCTAssertEqual(opened.opacity, 1, "停車時才打開測速頁也要看得到")
        XCTAssertEqual(opened.travel, 0)
    }

    func testBadOrLongFrameIntervalsDoNotJump() {
        let steady = moving()
        for seconds in [0, -1, Double.nan, .infinity] {
            var motion = steady
            motion.advance(seconds: seconds, targetSpeedKmh: 60, isShown: true)
            XCTAssertEqual(motion, steady)
        }
        var resumed = steady
        resumed.advance(seconds: 600, targetSpeedKmh: 60, isShown: true)
        XCTAssertLessThan(resumed.travel - steady.travel, 0.1)
        var invalid = steady
        invalid.advance(seconds: 1.0 / 60, targetSpeedKmh: .nan, isShown: true)
        XCTAssertTrue(invalid.speedKmh.isFinite)
        XCTAssertTrue(invalid.travel.isFinite)
    }

    func testRoadDashesMoveTowardTheDriverBelowTheSpeed() throws {
        var motion = moving()
        for _ in 0..<600 {
            let before = motion.roadDashes()
            motion.advance(seconds: 1.0 / 60, targetSpeedKmh: 60, isShown: true)
            let after = motion.roadDashes()
            XCTAssertTrue((2...5).contains(after.count))
            // 最遠那段往下移；換成下一段時才會回到遠處。
            let old = try XCTUnwrap(before.last), new = try XCTUnwrap(after.last)
            XCTAssertTrue(new.nearY > old.nearY || new.opacity < 0.1)
            for dash in after {
                XCTAssertGreaterThan(dash.nearY, dash.farY)
                XCTAssertGreaterThan(dash.nearX, dash.farX)
                XCTAssertGreaterThan(dash.farY, 100, "不能碰到車速和 km/h")
                XCTAssertTrue((0...0.62).contains(dash.opacity))
                // 速限牌和「速限」兩字在正中央下方 100～210，左右各 36。
                if dash.farY < 210 { XCTAssertGreaterThan(dash.farX - dash.farWidth / 2, 36) }
            }
        }
    }

    func testSideDotsFlowDownwardAndLeaveTheCentreClear() {
        var motion = moving()
        for halfHeight in [333.5, 422.0] {
            for _ in 0..<600 {
                motion.advance(seconds: 1.0 / 60, targetSpeedKmh: 60, isShown: true)
                let dots = motion.sideDots(halfHeight: halfHeight)
                XCTAssertTrue((30...44).contains(dots.count))
                XCTAssertTrue(dots.contains { $0.x < 0 })
                XCTAssertTrue(dots.contains { $0.x > 0 })
                for dot in dots {
                    XCTAssertGreaterThanOrEqual(abs(dot.x), 118)
                    XCTAssertTrue((-125...(halfHeight + 20.001)).contains(dot.y))
                    XCTAssertTrue((0...0.8).contains(dot.opacity))
                }
            }
        }
        let before = motion.sideDots(halfHeight: 400)
        motion.advance(seconds: 0.001, targetSpeedKmh: 60, isShown: true)
        let after = motion.sideDots(halfHeight: 400)
        let moved = zip(before, after).filter { $0.x == $1.x || abs($0.x - $1.x) < 1 }
        XCTAssertGreaterThan(moved.count, 30)
        XCTAssertTrue(moved.allSatisfy { $1.y > $0.y })
    }

    func testStarsSpreadOutwardAndStayDimBehindTheHeader() {
        var motion = moving()
        for _ in 0..<600 {
            motion.advance(seconds: 1.0 / 60, targetSpeedKmh: 60, isShown: true)
            let dots = motion.starDots()
            XCTAssertTrue((40...150).contains(dots.count))
            for dot in dots {
                let radius = hypot(dot.x, dot.y)
                XCTAssertTrue((125...460.001).contains(radius))
                XCTAssertGreaterThan(radius, hypot(dot.tailX, dot.tailY), "拖尾在靠中心那側")
                XCTAssertTrue((0...0.75).contains(dot.opacity))
                if dot.y < -155 { XCTAssertLessThanOrEqual(dot.opacity, 0.2251) }
            }
        }
    }
}

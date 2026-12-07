import XCTest
@testable import SpeedCamCore

final class RouteTrailTests: XCTestCase {
    /// 往北 1 km 再往東 1 km 的 L 形路線。
    private let polyline: [GeoPoint] = {
        let a = GeoPoint(lat: 25.0, lon: 121.5)
        let b = GeoMath.destination(from: a, bearing: 0, distance: 1_000)
        let c = GeoMath.destination(from: b, bearing: 90, distance: 1_000)
        return [a, b, c]
    }()

    func testTraveledStopsExactlyAtTheGivenDistance() {
        let trail = RouteTrail.traveled(polyline, upTo: 1_500)
        XCTAssertEqual(trail.count, 3, "起點、轉角、內插的目前位置")
        XCTAssertEqual(GeoMath.length(of: trail), 1_500, accuracy: 1)
        XCTAssertEqual(trail[1], polyline[1])
        XCTAssertEqual(GeoMath.distance(trail[2], polyline[1]), 500, accuracy: 1)
    }

    func testTraveledWithinFirstSegmentHasTwoPoints() {
        let trail = RouteTrail.traveled(polyline, upTo: 250)
        XCTAssertEqual(trail.count, 2)
        XCTAssertEqual(GeoMath.length(of: trail), 250, accuracy: 0.5)
    }

    func testTraveledEdgeCases() {
        XCTAssertEqual(RouteTrail.traveled(polyline, upTo: 0), [])
        XCTAssertEqual(RouteTrail.traveled(polyline, upTo: -10), [])
        XCTAssertEqual(RouteTrail.traveled(polyline, upTo: .nan), [])
        XCTAssertEqual(RouteTrail.traveled(polyline, upTo: .infinity), [])
        XCTAssertEqual(RouteTrail.traveled([polyline[0]], upTo: 100), [])
        XCTAssertEqual(RouteTrail.traveled(polyline, upTo: 5_000), polyline, "走完全程就整條變灰")
    }

    func testDistanceAlongProjectsOntoNearestSegment() {
        // 第二段中間往北偏 30 m 的點：沿線距離約 1,500 m
        let middle = GeoMath.destination(from: polyline[1], bearing: 90, distance: 500)
        let beside = GeoMath.destination(from: middle, bearing: 0, distance: 30)
        XCTAssertEqual(RouteTrail.distanceAlong(polyline, nearestTo: beside), 1_500, accuracy: 2)
        XCTAssertEqual(RouteTrail.distanceAlong([polyline[0]], nearestTo: beside), 0)
    }

    func testMatchesRouteProgressTracker() {
        // 地圖的灰色終點要和導航進度一致：走過距離＝總長－剩餘距離
        let tracker = RouteProgressTracker(polyline: polyline,
                                           steps: [RouteStepInfo(instruction: "右轉", distance: 1_000),
                                                   RouteStepInfo(instruction: "抵達", distance: 1_000)])
        let middle = GeoMath.destination(from: polyline[1], bearing: 90, distance: 400)
        let progress = tracker.process(VehicleFix(point: middle, speedMps: 10, course: 90,
                                                  timestamp: Date(timeIntervalSince1970: 0))).progress!
        let traveled = tracker.totalDistance - progress.distanceRemaining
        XCTAssertEqual(traveled, 1_400, accuracy: 2)
        let trail = RouteTrail.traveled(tracker.polyline, upTo: traveled)
        XCTAssertEqual(GeoMath.distance(trail.last!, middle), 0, accuracy: 2)
    }
}

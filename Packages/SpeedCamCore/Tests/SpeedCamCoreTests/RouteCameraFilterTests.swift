import XCTest
@testable import SpeedCamCore

/// 導航時略過確定不在路線那條路上的照相點；機車略過國道的照相點（2026-12-28 實車）。
final class RouteCameraFilterTests: XCTestCase {
    private let origin = GeoPoint(lat: 25.05, lon: 121.55)

    private func point(_ north: Double, _ east: Double) -> GeoPoint {
        GeoPoint(lat: origin.lat + north / 111_195,
                 lon: origin.lon + east / (111_195 * cos(origin.lat * .pi / 180)))
    }

    /// 往北 1,000 m 後右轉往東 1,000 m。
    private var route: [GeoPoint] {
        stride(from: 0.0, through: 1_000, by: 50).map { point($0, 0) }
            + stride(from: 50.0, through: 1_000, by: 50).map { point(1_000, $0) }
    }

    private func camera(_ id: String, _ north: Double, _ east: Double, heading: Double? = nil) -> Camera {
        let p = point(north, east)
        return Camera(id: id, type: .fixed, lat: p.lat, lon: p.lon, heading: heading, speedLimit: 50, address: id)
    }

    private func makeFilter(_ cameras: [Camera], _ paths: [String: [[GeoPoint]]]) -> RouteCameraFilter {
        RouteCameraFilter(polyline: route, cameras: SpatialIndex(cameras: cameras), roads: CameraRoads(paths: paths, freeways: []))
    }

    func testOnlyCamerasCertainlyOnAnotherRoadAreElsewhere() {
        let cases: [(camera: Camera, paths: [[GeoPoint]], elsewhere: Bool, why: String)] = [
            (camera("parallel", 500, 200), [[point(-300, 200), point(1_300, 200)]], true, "平行道路"),
            (camera("crossing", 500, 250), [[point(500, -550), point(500, 1_050)]], true, "只是橫越路線"),
            (camera("behindTurn", 1_000, -250), [[point(1_000, -1_050), point(1_000, 550)]], true, "路線右轉，照相點在左邊"),
            (camera("straight", 1_250, 0), [[point(450, 0), point(2_050, 0)]], false, "路線轉走之前還在同一條路"),
            (camera("curve", 1_150, -200), [[point(500, 0), point(1_000, 0), point(1_150, -200), point(1_300, -700)]],
             false, "同一條路但轉彎後才到"),
            (camera("junction", 500, 200), [[point(500, -600), point(500, 1_000)], [point(-200, 0), point(400, 0), point(500, 200)]],
             false, "路口其中一條路和路線重疊"),
            (camera("close", 500, 120), [[point(-300, 120), point(1_300, 120)]], false, "離路線太近"),
            (camera("unknown", 500, 210), [], false, "座標沒核對過"),
            (camera("moved", 500, 220), [[point(-300, 400), point(1_300, 400)]], false, "位置和核對時不同"),
        ]
        let filter = makeFilter(cases.map { $0.camera }, Dictionary(uniqueKeysWithValues: cases.map { ($0.camera.id, $0.paths) }))
        for item in cases {
            XCTAssertEqual(filter.isElsewhere(item.camera, from: point(600, 0), nearDistance: 100), item.elsewhere, item.why)
        }
        // 近距提醒設得比較遠，就要離路線更遠才略過。
        XCTAssertFalse(filter.isElsewhere(cases[0].camera, from: point(600, 0), nearDistance: 200))
        // 太遠時路形資料不夠，不能確定。
        XCTAssertFalse(filter.isElsewhere(cases[0].camera, from: point(-300, 0), nearDistance: 100))
        // 導航中才新增的照相點不在結果裡。
        XCTAssertFalse(filter.isElsewhere(camera("new", 500, 200), from: point(600, 0), nearDistance: 100))
    }

    private func drive(_ engine: CameraAlertEngine, from start: Double = 0, seconds: Int = 60, at time: Double = 0,
                       route: RouteCameraFilter?) -> (events: [CameraAlertEvent], skipped: [SkippedCamera]) {
        engine.route = route
        var events: [CameraAlertEvent] = [], skipped: [SkippedCamera] = []
        for fix in straightTrack(from: point(start, 0), bearing: 0, speedKmh: 45, seconds: seconds,
                                 startTime: t0.addingTimeInterval(time)) {
            let result = engine.process(fix)
            events += result.events
            skipped += result.skipped
        }
        return (events, skipped)
    }

    func testEngineSkipsQuietlyAndNeverRemembersItAsPassed() {
        let cam = camera("parallel", 500, 180, heading: 0)
        let filter = makeFilter([cam], ["parallel": [[point(-300, 180), point(1_300, 180)]]])
        let index = SpatialIndex(cameras: [cam])
        XCTAssertTrue(drive(CameraAlertEngine(index: index), route: nil).events.contains(where: \.isPre), "沒有導航照常提醒")

        let engine = CameraAlertEngine(index: index)
        let first = drive(engine, route: filter)
        XCTAssertEqual(first.events, [])
        XCTAssertEqual(first.skipped.map(\.camera.id), ["parallel"], "每次接近只記一次")
        XCTAssertEqual(first.skipped.first?.reason, .route)
        // 經過旁邊不算通過：之後真的走那條路，馬上就要提醒。
        XCTAssertTrue(drive(engine, at: 100, route: nil).events.contains(where: \.isPre))
    }

    func testAlertsAsSoonAsRouteIsNoLongerCertain() {
        let cam = camera("parallel", 500, 180, heading: 0)
        let filter = makeFilter([cam], ["parallel": [[point(-300, 180), point(1_300, 180)]]])
        let engine = CameraAlertEngine(index: SpatialIndex(cameras: [cam]))
        XCTAssertEqual(drive(engine, seconds: 24, route: filter).events, [])
        let left = drive(engine, from: 312, seconds: 1, at: 25, route: nil)
        XCTAssertEqual(left.events.filter(\.isPre).count, 1)
        // 又確定沿著路線走：目標收掉，但不會再預告一次。
        engine.route = filter
        let again = VehicleFix(point: point(330, 0), speedMps: 12.5, course: 0, timestamp: t0.addingTimeInterval(27))
        XCTAssertNil(engine.process(again).target)
        XCTAssertFalse(drive(engine, from: 340, seconds: 1, at: 28, route: nil).events.contains(where: \.isPre))
    }

    func testMotorcycleSkipsFreewayCamerasOnlyWhenAwayFromFreeways() {
        let cam = camera("freeway", 500, 0, heading: 0)
        func alerts(_ mode: VehicleMode, lineEast: Double?) -> Bool {
            var settings = AlertSettings()
            settings.vehicleMode = mode
            let engine = CameraAlertEngine(index: SpatialIndex(cameras: [cam]), settings: settings)
            engine.freewayCameraIDs = ["freeway"]
            if let east = lineEast { engine.freeways = RoadMatcher(lines: [[point(-1_000, east), point(2_000, east)]]) }
            let result = drive(engine, route: nil)
            XCTAssertEqual(result.skipped.map(\.reason), result.events.isEmpty ? [.freeway] : [])
            return result.events.contains(where: \.isPre)
        }
        XCTAssertFalse(alerts(.motorcycleRedYellow, lineEast: 150))
        XCTAssertFalse(alerts(.motorcycleWhite, lineEast: 150))
        XCTAssertTrue(alerts(.car, lineEast: 150))
        XCTAssertTrue(alerts(.motorcycleRedYellow, lineEast: 20), "真的走在國道上（忘了切換車種）照常提醒")
        XCTAssertTrue(alerts(.motorcycleRedYellow, lineEast: nil), "沒有線形資料就不能確定")
    }

    func testFollowingNeedsPositionAndDirection() {
        func following(_ fixes: [VehicleFix]) -> [Bool?] {
            let tracker = RouteProgressTracker(polyline: route, steps: [RouteStepInfo(instruction: "右轉", distance: 1_000),
                                                                      RouteStepInfo(instruction: "抵達目的地", distance: 1_000)])
            return fixes.map { tracker.process($0).progress?.isFollowing }
        }
        func fix(_ north: Double, _ east: Double, _ course: Double?, _ speed: Double = 40, accuracy: Double = 5,
                 at second: Double = 0) -> VehicleFix {
            VehicleFix(point: point(north, east), speedMps: speed / 3.6, course: course, horizontalAccuracy: accuracy,
                       timestamp: t0.addingTimeInterval(second))
        }
        XCTAssertEqual(following([fix(200, 5, 0)]), [true])
        XCTAssertEqual(following([fix(200, 5, 90)]), [false], "方向不同：可能正要轉到別條路")
        XCTAssertEqual(following([fix(200, 40, 0)]), [false], "離路線太遠")
        XCTAssertEqual(following([fix(200, 5, 0, accuracy: 45)]), [false], "定位不準")
        XCTAssertEqual(following([fix(200, 5, nil, 0)]), [false], "還沒動過，不能確定")
        XCTAssertEqual(following([fix(990, 5, 45)]), [true], "轉彎中")
        XCTAssertEqual(following([fix(200, 5, 0), fix(205, 5, nil, 0, at: 1), fix(205, 40, nil, 0, at: 2)]), [true, true, false],
                       "停著時沿用，漂走就不算")
    }

    func testTripLogRow() {
        let skipped = SkippedCamera(camera: camera("parallel", 500, 200), distance: 287.6, reason: .route)
        XCTAssertTrue(TripLog.row(time: t0, skipped: skipped).hasSuffix("skip id=parallel type=fixed dist=288 reason=route"))
    }

    /// App 內建的檔案讀得到，而且真實照相點對得上。
    func testBundledCameraRoads() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let roads = try JSONDecoder().decode(CameraRoads.self, from: Data(
            contentsOf: root.appendingPathComponent("SpeedCam/Resources/camera_roads.json")))
        XCTAssertGreaterThan(roads.freeways.count, 150)
        XCTAssertFalse(roads.freeways.contains("9c2986c07681"), "國道3甲開放大型重機")
        let real = Camera(id: "79952b70d3f8", type: .fixed, lat: 25.020859, lon: 121.52018, address: "水源快速道路同安街口")
        let path = try XCTUnwrap(roads.paths(for: real).first)
        XCTAssertGreaterThan(GeoMath.length(of: path), 1_000)
    }
}

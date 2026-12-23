import XCTest
@testable import SpeedCamCore

final class CameraAlertEngineTests: XCTestCase {

    func testYinheReportedCameraOnlyAlertsTowardXindianWithoutOverspeed() {
        let camera = Camera(id: "yinhe", type: .fixed, lat: 24.9555732, lon: 121.5698732,
                            heading: 240.6, speedLimit: nil, address: "北宜路過銀河社區（往新店）")
        for heading in [240.6, 60.6] {
            let start = GeoMath.destination(from: camera.point, bearing: heading + 180, distance: 400)
            let engine = CameraAlertEngine(index: SpatialIndex(cameras: [camera]))
            let events = runAlerts(engine, straightTrack(from: start, bearing: heading, speedKmh: 60, seconds: 45))
            XCTAssertEqual(events.contains { $0.event.isPre }, heading == 240.6)
            XCTAssertEqual(events.contains { $0.event.isNear }, heading == 240.6)
            XCTAssertFalse(events.contains { $0.event.isOverspeedStarted || $0.event.isBeep })
        }
    }

    /// 在起點正北方 distance 公尺處放一支照相機。
    private func camera(_ id: String = "cam", north distance: Double, heading: Double? = 0,
                        limit: Int? = 50, type: CameraType = .fixed, address: String = "測試路") -> Camera {
        let p = GeoMath.destination(from: origin, bearing: 0, distance: distance)
        return Camera(id: id, type: type, lat: p.lat, lon: p.lon, heading: heading, speedLimit: limit, address: address)
    }

    private func engine(_ cams: [Camera], settings: AlertSettings = AlertSettings()) -> CameraAlertEngine {
        CameraAlertEngine(index: SpatialIndex(cameras: cams), settings: settings)
    }

    func testMobileNoiseAndNonSpeedCamerasOnlyAnnounceOnceWithoutBeeping() {
        for type in [CameraType.mobile, .noise, .tech] {
            var cam = camera(north: 1_000, limit: 50, type: type)
            if type == .tech { cam.enforcementItems = "紅燈右轉、未停讓行人" }
            let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 70, seconds: 80))
            XCTAssertEqual(events.filter { $0.event.isPre }.count, 1, type.rawValue)
            XCTAssertEqual(events.first { $0.event.isPre }?.event.distance ?? 0, 300, accuracy: 20)
            XCTAssertFalse(events.contains { $0.event.isNear || $0.event.isOverspeedStarted || $0.event.isBeep })
            XCTAssertEqual(events.filter { $0.event.isPassed }.count, 1)
        }
    }

    func testRedLightAndTechnologyAlertOncePerStageWithoutOverspeed() {
        let types: [(CameraType, String?)] = [
            (.redLight, nil), (.tech, "闖紅燈"), (.tech, "違規停車；闖紅燈及路口淨空"),
            (.tech, "路口各項違規(闖紅燈、不依標誌標線號誌行駛等)"),
        ]
        let thresholds: [(limit: Int?, speed: Double, pre: Double, near: Double)] = [
            (50, 70, 300, 100), (80, 100, 600, 200),
            (nil, 70, 300, 100), (nil, 90, 600, 200),
        ]
        for (type, items) in types {
            for th in thresholds {
                var cam = camera(north: 1_010, limit: th.limit, type: type)
                cam.enforcementItems = items
                let events = runAlerts(engine([cam]),
                    straightTrack(from: origin, bearing: 0, speedKmh: th.speed, seconds: 80))
                let pre = events.filter { $0.event.isPre }
                let near = events.filter { $0.event.isNear }
                XCTAssertEqual(pre.count, 1, "\(type) \(items ?? "") \(th)")
                XCTAssertEqual(near.count, 1, "\(type) \(items ?? "") \(th)")
                XCTAssertEqual(pre.first?.event.distance ?? -1, th.pre, accuracy: th.speed / 3.6)
                XCTAssertEqual(near.first?.event.distance ?? -1, th.near, accuracy: th.speed / 3.6)
                XCTAssertLessThan(pre.first?.time ?? .infinity, near.first?.time ?? -.infinity)
                for event in near {
                    if case let .nearAlert(_, _, afterPre) = event.event { XCTAssertTrue(afterPre) }
                }
                XCTAssertEqual(events.filter { $0.event.isPassed }.count, 1)
                XCTAssertFalse(events.contains { $0.event.isOverspeedStarted || $0.event.isBeep || $0.event.isOverspeedEnded })
            }
        }
    }

    func testRedLightFirstFixInsideNearRangeKeepsFullSpeechWithoutOverspeed() {
        let scenarios: [(limit: Int?, speed: Double, distance: Double, spoken: String)] = [
            (50, 90, 91, "100公尺"), (50, 90, 25, "30公尺"),
            (80, 100, 184, "200公尺"), (nil, 90, 184, "200公尺"),
        ]
        for type in [CameraType.redLight, .tech] {
            for scenario in scenarios {
                var cam = camera(north: scenario.distance, limit: scenario.limit, type: type)
                if type == .tech { cam.enforcementItems = "闖紅燈及路口淨空" }
                let engine = engine([cam])
                let fix = VehicleFix(point: origin, speedMps: scenario.speed / 3.6, course: 0, timestamp: t0)
                let result = engine.process(fix)
                XCTAssertEqual(result.events.count, 1)
                if case let .nearAlert(_, _, afterPre) = result.events.first {
                    XCTAssertFalse(afterPre)
                } else {
                    XCTFail("首次進入近距範圍應發 near，而非 pre")
                }
                XCTAssertEqual(result.target?.phase, .near)
                XCTAssertEqual(result.target?.isOverspeed, false)
                let name = type == .redLight ? "闖紅燈照相" : "科技執法"
                XCTAssertEqual(CameraAnnouncementPolicy.speech(for: result, speedKmh: scenario.speed,
                    settings: engine.settings), [SpokenAnnouncement(text: "前方\(scenario.spoken)，\(name)", urgent: true)])
                XCTAssertTrue(engine.process(fix).events.isEmpty)
            }
        }
    }

    func testRedLightAndTechnologyGetNoFixPreAndNearWithoutBeepingOrEarlyPass() {
        for type in [CameraType.redLight, .tech] {
            for (distance, address) in [(500.0, "測試路"), (2_500.0, "測試隧道")] {
                var cam = camera(north: distance, limit: 50, type: type, address: address)
                if type == .tech { cam.enforcementItems = "違規停車、闖紅燈" }
                let engine = engine([cam])
                XCTAssertTrue(engine.process(VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0)).events.isEmpty)
                XCTAssertNil(engine.tick(now: t0.addingTimeInterval(2)))
                let preTime = (distance - 280) / 20
                let nearTime = (distance - 90) / 20
                let pre = engine.tick(now: t0.addingTimeInterval(preTime))
                let near = engine.tick(now: t0.addingTimeInterval(nearTime))
                XCTAssertEqual(pre?.events.filter(\.isPre).count, 1)
                XCTAssertEqual(near?.events.filter(\.isNear).count, 1)
                XCTAssertEqual(near?.target?.phase, .near)
                XCTAssertEqual(near?.target?.isOverspeed, false)
                if let near {
                    XCTAssertEqual(CameraAnnouncementPolicy.speech(for: near, speedKmh: 72,
                        settings: engine.settings), [SpokenAnnouncement(text: "100公尺", urgent: true)])
                }
                let repeated = engine.tick(now: t0.addingTimeInterval(nearTime + 1))
                let beyond = engine.tick(now: t0.addingTimeInterval(distance / 20 + 1))
                XCTAssertEqual(repeated?.events, [])
                XCTAssertEqual(beyond?.events, [])
                XCTAssertFalse(((pre?.events ?? []) + (near?.events ?? [])).contains {
                    $0.isOverspeedStarted || $0.isBeep || $0.isPassed
                })
                let after = GeoMath.destination(from: cam.point, bearing: 0, distance: 100)
                let resumed = engine.process(VehicleFix(point: after, speedMps: 20, course: 0,
                    timestamp: t0.addingTimeInterval(distance / 20 + 5)))
                XCTAssertEqual(resumed.events, [.passed(camera: cam)])
            }
        }
    }

    func testNearbyHotspotDoesNotDelayRedLightPreAlertIncludingNoFix() {
        for type in [CameraType.redLight, .tech] {
            for useTick in [false, true] {
                let offset = useTick ? 500.0 : 0
                var red = camera("red", north: 290 + offset, type: type)
                if type == .tech { red.enforcementItems = "闖紅燈" }
                let mobile = camera("mobile", north: 230 + offset, type: .mobile)
                let engine = engine([mobile, red])
                let initial = engine.process(VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0))
                let result: CameraAlertResult?
                if useTick {
                    XCTAssertTrue(initial.events.isEmpty)
                    result = engine.tick(now: t0.addingTimeInterval(offset / 20))
                } else {
                    result = initial
                }
                XCTAssertEqual(result?.target?.camera.id, red.id)
                XCTAssertEqual(result?.events.filter(\.isPre).count, 1)
                XCTAssertFalse(result?.target?.isOverspeed ?? true)
            }
        }
    }

    func testFirstFixInsideNearRangeStillUsesSinglePreAlertForHotspot() {
        let cam = camera(north: 70, limit: 50, type: .mobile)
        let result = engine([cam]).process(VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0))
        XCTAssertEqual(result.events, [.preAlert(camera: cam, distance: result.target!.distance)])
        XCTAssertEqual(result.target?.phase, .pre)
        XCTAssertFalse(result.target?.isOverspeed ?? true)
    }

    // 原回放的事件定位；彎前樣本與精確方位依同份 route_geometry 及 traveled 還原。
    private func assertHotspotReplay(point: GeoPoint, matchingHeading: Double, oppositeHeading: Double,
                                     samples: [(second: Double, lat: Double, lon: Double, course: Double)],
                                     preSecond: Double, file: StaticString = #filePath, line: UInt = #line) {
        let matching = Camera(id: "matching", type: .mobile, lat: point.lat, lon: point.lon, heading: matchingHeading)
        let opposite = Camera(id: "opposite", type: .mobile, lat: point.lat, lon: point.lon, heading: oppositeHeading)
        let fixes = samples.map {
            VehicleFix(point: GeoPoint(lat: $0.lat, lon: $0.lon), speedMps: 60 / 3.6, course: $0.course,
                       timestamp: t0.addingTimeInterval($0.second))
        }
        for cameras in [[opposite], [matching], [opposite, matching], [matching, opposite]] {
            let events = runAlerts(engine(cameras), fixes)
            let pre = events.filter { $0.event.isPre }
            let announced = pre.compactMap { timed -> String? in
                if case let .preAlert(cam, _) = timed.event { return cam.id }
                return nil
            }
            let passed = events.compactMap { timed -> String? in
                if case let .passed(cam) = timed.event { return cam.id }
                return nil
            }
            let expected = cameras.contains(matching) ? [matching.id] : []
            XCTAssertEqual(announced, expected, file: file, line: line)
            XCTAssertEqual(passed, expected, file: file, line: line)
            if !expected.isEmpty {
                XCTAssertEqual(pre.first?.time ?? -1, preSecond, accuracy: 0.01, file: file, line: line)
            }
            XCTAssertFalse(events.contains { $0.event.isNear || $0.event.isOverspeedStarted || $0.event.isBeep },
                           file: file, line: line)
        }
    }

    func testReplayBeiyi287DoesNotAnnounceOppositeHotspotWhenVeryClose() {
        let point = GeoPoint(lat: 24.947061, lon: 121.65871)
        assertHotspotReplay(point: point, matchingHeading: 147.2, oppositeHeading: 327.2, samples: [
            (194, 24.94870460230898, 121.66146097050338, 295.04215661397),
            (220, 24.94839425411505, 121.6577252086158, 182.0182075548607),
            (230, 24.94717153891018, 121.6586169372787, 138.0089225317973),
            (231, 24.947058413087433, 121.65872528542683, 141.56397824310852),
        ], preSecond: 220)
        assertHotspotReplay(point: point, matchingHeading: 147.2, oppositeHeading: 327.2, samples: [
            (530, 24.948697010616584, 121.6614788921131, 295.04215661397),
            (556, 24.948412178222107, 121.65772590524601, 182.0182075548607),
            (566, 24.94718486926805, 121.658603703609, 138.0089225317973),
            (568, 24.946955055066244, 121.65881575246988, 141.56397824310852),
        ], preSecond: 556)
    }

    func testReplayBeiyi355DoesNotAnnounceOppositeHotspotWhenVeryClose() {
        assertHotspotReplay(point: GeoPoint(lat: 24.93497, lon: 121.687902),
                           matchingHeading: 68.1, oppositeHeading: 248.1, samples: [
            (2304, 24.940023266291007, 121.68426610056585, 206.2798286892406),
            (2346, 24.93531603858042, 121.68605705684874, 112.2818961525398),
            (2357, 24.934947774826675, 121.68761372360795, 81.91833556677192),
            (2359, 24.934989917836972, 121.6879410291567, 81.91833556677192),
        ], preSecond: 2346)
    }

    func testReplayBeiyi34DoesNotAnnounceOppositeHotspotWhenVeryClose() {
        assertHotspotReplay(point: GeoPoint(lat: 24.94086, lon: 121.681378),
                           matchingHeading: 214.6, oppositeHeading: 34.6, samples: [
            (210, 24.938892909602124, 121.68371426965916, 10.674837795049621),
            (230, 24.94123506067731, 121.68431835369746, 248.86927913224412),
            (251, 24.941014113746395, 121.68147318883001, 224.85810433634288),
            (253, 24.94077716094762, 121.68127425237981, 209.5595724994293),
        ], preSecond: 230)
    }

    func testTrackedHotspotCloseKeepsAheadToleranceWhileCheckingHeadingAndAxis() {
        let directions: [(heading: Double?, axis: Double?)] = [(0, nil), (nil, 0), (nil, nil)]
        for direction in directions {
            var cam = camera(north: 500, heading: direction.heading, limit: nil, type: .mobile)
            cam.axis = direction.axis
            let e = engine([cam])
            XCTAssertTrue(e.process(fix(north: 0, at: 0)).events.isEmpty)
            let side = GeoMath.destination(from: cam.point, bearing: 270, distance: 20)
            let cross = e.process(VehicleFix(point: side, speedMps: 10, course: 90, timestamp: t0.addingTimeInterval(1)))
            let unknown = direction.heading == nil && direction.axis == nil
            XCTAssertEqual(cross.target?.camera.id, unknown ? cam.id : nil)
            let forward = e.process(VehicleFix(point: side, speedMps: 10, course: 0, timestamp: t0.addingTimeInterval(2)))
            XCTAssertEqual(forward.target?.camera.id, cam.id, "同向時仍保留極近的前方角度寬容")
            XCTAssertEqual((cross.events + forward.events).filter(\.isPre).count, 1)
            let reverse = e.process(VehicleFix(point: side, speedMps: 10, course: 180, timestamp: t0.addingTimeInterval(3)))
            XCTAssertEqual(reverse.target?.camera.id, direction.heading == nil ? cam.id : nil)
            XCTAssertFalse(reverse.events.contains(where: \.isPre))
        }
    }

    func testNoFixVeryCloseHotspotDoesNotBypassDirectionCheck() {
        let directions: [(heading: Double?, axis: Double?)] = [(0, nil), (nil, 0), (nil, nil)]
        for direction in directions {
            for course in [0.0, 90] {
                var cam = camera(north: 500, heading: direction.heading, limit: nil, type: .mobile)
                cam.axis = direction.axis
                let e = engine([cam])
                _ = e.process(fix(north: 0, at: 0))
                let side = GeoMath.destination(from: cam.point, bearing: 270, distance: 29)
                let last = VehicleFix(point: side, speedMps: 20 / 3.6, course: course, timestamp: t0.addingTimeInterval(1))
                let result = e.process(last)
                let estimated = e.tick(now: last.timestamp.addingTimeInterval(3))
                let relevant = course == 0 || direction.heading == nil && direction.axis == nil
                XCTAssertEqual(result.target?.camera.id, relevant ? cam.id : nil)
                XCTAssertEqual(estimated?.target?.camera.id, relevant ? cam.id : nil)
                XCTAssertEqual((result.events + (estimated?.events ?? [])).filter(\.isPre).count, relevant ? 1 : 0)
            }
        }
    }

    private func assertHotspotDirectionMatrix(useTick: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let offsets = [0.0, 1, 44.9, 45, 45.1, 90, 134.9, 135, 135.1, 180,
                       224.9, 225, 225.1, 270, 314.9, 315, 315.1, 359]
        for axisOnly in [false, true] {
            for base in [0.0, 90, 359] {
                let first = Camera(id: "a", type: .mobile, lat: origin.lat, lon: origin.lon,
                                   heading: axisOnly ? nil : base, address: "公告測試點",
                                   axis: axisOnly ? base.truncatingRemainder(dividingBy: 180) : nil)
                let second = Camera(id: "b", type: .mobile, lat: origin.lat, lon: origin.lon,
                                    heading: axisOnly ? nil : GeoMath.normalize(base + 180), address: "同址設備",
                                    axis: axisOnly ? (base + 90).truncatingRemainder(dividingBy: 180) : nil)
                for offset in offsets {
                    let course = GeoMath.normalize(base + offset)
                    for distance in [29.0, 30, 31] {
                        for tracked in [false, true] {
                            for order in [[first], [first, second], [second, first]] {
                                let e = engine(order)
                                if useTick { e.settings.generalPreDistance = 1 }
                                if tracked {
                                    let before = GeoMath.destination(from: origin, bearing: base + 180, distance: 500)
                                    XCTAssertTrue(e.process(VehicleFix(point: before, speedMps: 10, course: base,
                                                                      timestamp: t0)).events.isEmpty, file: file, line: line)
                                }
                                let point = GeoMath.destination(from: origin, bearing: course + 180, distance: distance)
                                let last = VehicleFix(point: point, speedMps: 20 / 3.6, course: course,
                                                      timestamp: t0.addingTimeInterval(1))
                                var events = e.process(last).events
                                let eligible = Set(order.filter { camera in
                                    guard let direction = camera.heading ?? camera.axis else {
                                        XCTFail("測試資料必須有行向", file: file, line: line)
                                        return false
                                    }
                                    let angle = abs(course - direction)
                                    let difference = min(angle, 360 - angle)
                                    return (camera.heading != nil ? difference : min(difference, abs(180 - difference))) <= 45
                                }.map(\.id))
                                if useTick {
                                    XCTAssertFalse(events.contains(where: \.isPre), file: file, line: line)
                                    e.settings.generalPreDistance = 300
                                    events += e.tick(now: last.timestamp.addingTimeInterval(3))?.events ?? []
                                    events += e.tick(now: last.timestamp.addingTimeInterval(3.1))?.events ?? []
                                } else {
                                    events += e.process(VehicleFix(point: point, speedMps: 20 / 3.6, course: course,
                                                                    timestamp: t0.addingTimeInterval(1.1))).events
                                }
                                let announced = events.compactMap { event -> String? in
                                    if case let .preAlert(camera, _) = event { return camera.id }; return nil
                                }
                                let context = "axis=\(axisOnly) base=\(base) course=\(course) distance=\(distance) tracked=\(tracked) tick=\(useTick) order=\(order.map(\.id))"
                                XCTAssertEqual(announced.count, eligible.isEmpty ? 0 : 1, context, file: file, line: line)
                                XCTAssertTrue(Set(announced).isSubset(of: eligible), context, file: file, line: line)
                                let passed = e.process(VehicleFix(
                                    point: GeoMath.destination(from: origin, bearing: course, distance: 50),
                                    speedMps: 20 / 3.6, course: course, timestamp: t0.addingTimeInterval(16))).events
                                let passedIDs = passed.compactMap { event -> String? in
                                    if case let .passed(camera) = event { return camera.id }; return nil
                                }
                                XCTAssertEqual(passedIDs.sorted(), announced.sorted(), context, file: file, line: line)
                                XCTAssertFalse((events + passed).contains {
                                    $0.isNear || $0.isOverspeedStarted || $0.isBeep
                                }, context, file: file, line: line)
                            }
                        }
                    }
                }
            }
        }
    }

    func testHotspotHeadingAndAxisProcessMatrixIgnoresAddressWordingAndDataOrder() {
        assertHotspotDirectionMatrix(useTick: false)
    }

    func testHotspotHeadingAndAxisTickMatrixIgnoresAddressWordingAndDataOrder() {
        assertHotspotDirectionMatrix(useTick: true)
    }

    func testNonMobileTrackedCameraKeepsVeryCloseDirectionFallback() {
        for type in CameraType.allCases where type != .mobile {
            let cam = camera(north: 500, heading: 0, limit: nil, type: type)
            let e = engine([cam])
            _ = e.process(fix(north: 0, at: 0))
            let side = GeoMath.destination(from: cam.point, bearing: 270, distance: 29)
            let last = VehicleFix(point: side, speedMps: 20 / 3.6, course: 90, timestamp: t0.addingTimeInterval(1))
            let result = e.process(last)
            XCTAssertEqual(result.target?.camera.id, cam.id, type.rawValue)
            XCTAssertEqual(result.events.contains(where: \.isNear), cam.usesTwoStageAlert, type.rawValue)
            XCTAssertEqual(result.events.contains(where: \.isPre), !cam.usesTwoStageAlert, type.rawValue)
            XCTAssertEqual(e.tick(now: last.timestamp.addingTimeInterval(3))?.target?.camera.id, cam.id, type.rawValue)
        }
    }

    func testAdjacentHotspotsEachAnnounceOnceWithoutVoiceSpacingOrOverspeedBeeping() {
        let cameras = [camera("first", north: 250, type: .mobile),
                       camera("second", north: 650, type: .mobile),
                       camera("third", north: 850, type: .mobile)]
        let events = runAlerts(engine(cameras), straightTrack(from: origin, bearing: 0, speedKmh: 70, seconds: 60))
        let announced = events.compactMap { timed -> String? in
            if case let .preAlert(cam, _) = timed.event { return cam.id }
            return nil
        }
        XCTAssertEqual(announced, ["first", "second", "third"])
        XCTAssertEqual(events.filter { $0.event.isPassed }.count, 3)
        XCTAssertFalse(events.contains { $0.event.isNear || $0.event.isOverspeedStarted || $0.event.isBeep })
    }

    func testHotspotAlertsDoNotAffectOtherCameraTypesOrSectionEvents() {
        for type in [CameraType.fixed, .section, .tech, .noise, .redLight] {
            let cameras = [camera("hotspot", north: 250, type: .mobile),
                           camera("other", north: 750, type: type)]
            let events = runAlerts(engine(cameras), straightTrack(from: origin, bearing: 0, speedKmh: 60, seconds: 70))
            XCTAssertTrue(events.contains {
                if case let .preAlert(cam, _) = $0.event { return cam.id == "other" }; return false
            }, type.rawValue)
            if type.enforcesSpeed {
                XCTAssertTrue(events.contains { $0.event.isNear })
                XCTAssertTrue(events.contains { $0.event.isOverspeedStarted })
                XCTAssertTrue(events.contains { $0.event.isBeep })
            }
        }
        let section = SpeedSection(id: "s-f", name: "測試", start: camera(north: 600).point,
                                   end: camera(north: 1_600).point, lengthMeters: 1_000, speedLimit: 50)
        let tracker = SectionSpeedTracker(sections: [section])
        let engine = engine([camera(north: 250, type: .mobile)])
        var sectionEvents: [SectionEvent] = []
        for fix in straightTrack(from: origin, bearing: 0, speedKmh: 60, seconds: 110) {
            let result = tracker.process(fix)
            sectionEvents += result.events
            _ = engine.process(fix)
        }
        XCTAssertEqual(sectionEvents.filter { if case .approaching = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(sectionEvents.filter { if case .entered = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(sectionEvents.filter { if case .completed = $0 { return true }; return false }.count, 1)
        let close = [camera("first", north: 200), camera("unannounced", north: 250)]
        let regular = self.engine(close)
        _ = regular.process(fix(north: 0, speedKmh: 60, at: 0))
        let passed = regular.process(fix(north: 300, speedKmh: 60, at: 1)).events
        XCTAssertTrue(passed.contains(.passed(camera: close[1])), "非熱點的既有通過事件不因是否播過語音而改變")
    }

    func testKnownHotspotHeadingWinsOverUnresolvedAxisAtExactlyTheSamePoint() {
        let forward = camera("toward-yilan", north: 250, heading: 0, type: .mobile)
        var unresolved = forward
        unresolved.id = "toward-xindian-unresolved"
        unresolved.heading = nil
        unresolved.axis = 0
        for order in [[unresolved, forward], [forward, unresolved]] {
            let result = engine(order).process(VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0))
            XCTAssertEqual(result.target?.camera.id, forward.id)
            XCTAssertEqual(result.events.filter(\.isPre).count, 1)
            let fromNorth = GeoMath.destination(from: forward.point, bearing: 0, distance: 250)
            let reverse = engine(order).process(VehicleFix(point: fromNorth, speedMps: 20, course: 180, timestamp: t0))
            XCTAssertEqual(reverse.target?.camera.id, unresolved.id)
        }
    }

    func testHotspotsOnKnownSectionStillAlertWithDirectionFiltering() {
        let start = camera(north: 500).point
        let end = camera(north: 2_500).point
        let section = SpeedSection(id: "s-f", name: "測試", start: start, end: end,
                                   lengthMeters: 2_000, speedLimit: 50)
        let directions: [(heading: Double?, axis: Double?, alerts: Bool)] = [
            (0, nil, true), (nil, 0, true), (180, nil, false), (90, nil, false),
        ]
        for direction in directions {
            var cam = camera(north: 1_500, heading: direction.heading, type: .mobile)
            cam.axis = direction.axis
            let engine = engine([cam])
            engine.sections = [section]
            XCTAssertFalse(engine.isCoveredBySection(cam))
            let events = runAlerts(engine, straightTrack(from: origin, bearing: 0, speedKmh: 70, seconds: 100))
            XCTAssertEqual(events.filter { $0.event.isPre }.count, direction.alerts ? 1 : 0)
            XCTAssertFalse(events.contains { $0.event.isNear || $0.event.isOverspeedStarted || $0.event.isBeep })
        }
    }

    func testActiveSectionKeepsInsideAndBeyondEndpointHotspotPreAlerts() {
        let section = SpeedSection(id: "s-f", name: "測試", start: camera(north: 600).point,
                                   end: camera(north: 1_600).point, lengthMeters: 1_000, speedLimit: 50)
        let tracker = SectionSpeedTracker(sections: [section])
        let cameras = [camera("inside", north: 1_000, type: .mobile),
                       camera("beyond-end", north: 1_850, type: .mobile)]
        let engine = engine(cameras)
        engine.sections = [section]
        var announced: [String] = []
        var sectionEvents: [SectionEvent] = []
        for fix in straightTrack(from: origin, bearing: 0, speedKmh: 36, seconds: 210) {
            sectionEvents += tracker.process(fix).events
            let result = engine.process(fix)
            for event in result.events {
                if case let .preAlert(cam, _) = event {
                    announced.append(cam.id)
                    XCTAssertTrue(tracker.isActive, cam.id)
                }
            }
            XCTAssertFalse(result.events.contains { $0.isNear || $0.isOverspeedStarted || $0.isBeep })
        }
        XCTAssertEqual(announced, ["inside", "beyond-end"])
        XCTAssertEqual(sectionEvents.filter { if case .approaching = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(sectionEvents.filter { if case .entered = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(sectionEvents.filter { if case .completed = $0 { return true }; return false }.count, 1)
    }

    func testAdjacentHotspotsStillAlertDuringSectionNoFixCountdown() {
        let section = SpeedSection(id: "s-f", name: "測試隧道", start: camera(north: 200).point,
                                   end: camera(north: 2_200).point, lengthMeters: 2_000, speedLimit: 50)
        let tracker = SectionSpeedTracker(sections: [section])
        let engine = engine([camera("first", north: 900, type: .mobile),
                             camera("second", north: 1_300, type: .mobile)])
        engine.sections = [section]
        for fix in straightTrack(from: origin, bearing: 0, speedKmh: 36, seconds: 30) {
            _ = tracker.process(fix)
            XCTAssertFalse(engine.process(fix).events.contains(where: \.isPre))
        }
        XCTAssertTrue(tracker.isActive)
        var events: [CameraAlertEvent] = []
        for second in 33...150 {
            let now = t0.addingTimeInterval(Double(second))
            let sectionResult = tracker.tick(now: now)
            let cameraResult = engine.tick(now: now)
            if cameraResult?.events.contains(where: \.isPre) == true {
                XCTAssertNotNil(sectionResult?.status)
            }
            events += cameraResult?.events ?? []
        }
        let announced = events.compactMap { event -> String? in
            if case let .preAlert(cam, _) = event { return cam.id }
            return nil
        }
        XCTAssertEqual(announced, ["first", "second"])
        XCTAssertFalse(events.contains { $0.isNear || $0.isOverspeedStarted || $0.isBeep })
    }

    func testParkingOnlyTechnologyRemainsInMapIndexButNeverBecomesAlertTargetIncludingNoFix() {
        var cam = camera(north: 250, type: .tech)
        cam.enforcementItems = "違規停車、併排停車、紅黃線停車"
        let engine = engine([cam])
        XCTAssertTrue(engine.settings.isEnabled(cam))
        XCTAssertEqual(engine.index.cameras(near: origin, radius: 500).count, 1)
        let result = engine.process(VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0))
        XCTAssertNil(result.target)
        XCTAssertTrue(result.events.isEmpty)
        XCTAssertNil(engine.tick(now: t0.addingTimeInterval(5))?.target)
        cam.enforcementItems = "違規停車、闖紅燈"
        XCTAssertTrue(self.engine([cam]).process(
            VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0)).events.contains(where: \.isPre))
    }

    func testTechWithExplicitSpeedEnforcementKeepsBothStagesAndBeeps() {
        var cam = camera(north: 1_000, limit: 50, type: .tech)
        cam.enforcementItems = "超速、闖紅燈、未依標線行駛"
        let track = straightTrack(from: origin, bearing: 0, speedKmh: 70, seconds: 80)
        let events = runAlerts(engine([cam]), track)
        XCTAssertEqual(events.filter { $0.event.isPre }.count, 1)
        XCTAssertEqual(events.filter { $0.event.isNear }.count, 1)
        XCTAssertEqual(events.filter { $0.event.isOverspeedStarted }.count, 1)
        XCTAssertFalse(events.filter { $0.event.isBeep }.isEmpty)
        cam.speedLimit = nil
        let unknown = runAlerts(engine([cam]), track)
        XCTAssertEqual(unknown.filter { $0.event.isNear }.count, 1)
        XCTAssertFalse(unknown.contains { $0.event.isOverspeedStarted || $0.event.isBeep })
    }

    func testNewReminderSwitchesAreIndependentAndDoNotDisableSpeedTech() {
        let mobile = camera("mobile", north: 250, type: .mobile)
        let noise = camera("noise", north: 250, type: .noise)
        var tech = camera("tech", north: 250, type: .tech)
        tech.enforcementItems = "闖紅燈、未依標線行駛"
        var speedTech = tech
        speedTech.id = "speed-tech"
        speedTech.enforcementItems = "超速、闖紅燈"
        var settings = AlertSettings()
        settings.mobileHotspotsEnabled = false
        XCTAssertFalse(settings.isEnabled(mobile))
        XCTAssertTrue(settings.isEnabled(noise))
        XCTAssertTrue(settings.isEnabled(tech))
        settings.noiseCamerasEnabled = false
        settings.nonSpeedTechEnabled = false
        for cam in [mobile, noise, tech] {
            XCTAssertTrue(runAlerts(engine([cam], settings: settings),
                straightTrack(from: origin, bearing: 0, speedKmh: 70, seconds: 30)).isEmpty)
        }
        XCTAssertTrue(settings.isEnabled(speedTech))
        XCTAssertTrue(settings.isEnabled(camera(north: 250)))
    }

    func testDisablingTrackedHotspotAlsoStopsNoFixUpdates() {
        let cam = camera(north: 500, type: .mobile)
        let engine = engine([cam])
        _ = engine.process(VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0))
        engine.settings.mobileHotspotsEnabled = false
        let result = engine.tick(now: t0.addingTimeInterval(15))
        XCTAssertNil(result?.target)
        XCTAssertEqual(result?.events, [])
    }

    func testSingleStageReminderInTunnelDoesNotGainNearAlert() {
        let cam = camera(north: 500, type: .noise)
        let engine = engine([cam])
        _ = engine.process(VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0))
        let events = (3...24).flatMap { engine.tick(now: t0.addingTimeInterval(Double($0)))?.events ?? [] }
        XCTAssertEqual(events.filter(\.isPre).count, 1)
        XCTAssertFalse(events.contains { $0.isNear || $0.isOverspeedStarted || $0.isBeep })
    }

    func testNearbyHotspotDoesNotDelayFixedCameraPreAlert() {
        let fixed = camera("fixed", north: 290)
        let mobile = camera("mobile", north: 230, type: .mobile)
        let result = engine([mobile, fixed]).process(
            VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0))
        XCTAssertEqual(result.target?.camera.id, "fixed")
        XCTAssertTrue(result.events.contains { if case let .preAlert(cam, _) = $0 { return cam.id == "fixed" }; return false })
    }

    func testAddingSingleStagePriorityPreservesNearestChoiceBetweenSpeedCameras() {
        let nearest = camera("nearest", north: 500, limit: 50)
        let further = camera("further", north: 550, limit: 100)
        let result = engine([further, nearest]).process(
            VehicleFix(point: origin, speedMps: 20, course: 0, timestamp: t0))
        XCTAssertEqual(result.target?.camera.id, "nearest")
        XCTAssertTrue(result.events.isEmpty)
    }

    func testGeneralRoadAlertsOncePerStageAndPasses() {
        let cam = camera(north: 2_000, limit: 50)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 200))
        let pres = events.filter { $0.event.isPre }
        let nears = events.filter { $0.event.isNear }
        XCTAssertEqual(pres.count, 1)
        XCTAssertEqual(nears.count, 1)
        XCTAssertEqual(events.filter { $0.event.isPassed }.count, 1)
        XCTAssertEqual(pres[0].event.distance!, 300, accuracy: 15, "一般道路應在約 300 m 預告")
        XCTAssertEqual(nears[0].event.distance!, 100, accuracy: 15, "一般道路應在約 100 m 近距提醒")
        XCTAssertTrue(pres[0].time < nears[0].time)
        // 以速限內行駛，不應有超速事件
        XCTAssertFalse(events.contains { $0.event.isOverspeedStarted || $0.event.isBeep })
    }

    /// 過了雙向或方向不明的照相點再迴轉回來，要重新提醒；有取締方向的照相點不管對向。
    func testTwoWayCamerasAlertAgainAfterTurningBack() {
        let point = GeoMath.destination(from: origin, bearing: 0, distance: 1_000)
        func twoWay(_ type: CameraType, axis: Double?) -> Camera {
            Camera(id: "two-way", type: type, lat: point.lat, lon: point.lon, speedLimit: 50, address: "測試路", axis: axis)
        }
        let tracks: [(name: String, segments: [(bearing: Double, speedKmh: Double, seconds: Int)], alertsBefore: Double)] = [
            ("同一條路迴轉", [(0, 60, 75), (180, 60, 75)], 180),
            ("分隔島對向隔 30 公尺", [(0, 60, 75), (90, 36, 3), (180, 60, 75)], 150),
            ("右轉繞一圈，從前面路口轉回來", [(0, 60, 63), (90, 40, 9), (0, 40, 18), (270, 40, 9), (180, 60, 75)], 150),
        ]
        for (name, segments, alertsBefore) in tracks {
            for cam in [twoWay(.fixed, axis: 0), twoWay(.fixed, axis: nil), twoWay(.redLight, axis: 0), twoWay(.mobile, axis: 0)] {
                let label = "\(name)／\(cam.type.rawValue)／\(cam.axis == nil ? "方向不明" : "雙向")"
                let events = runAlerts(engine([cam]), segmentedTrack(from: origin, segments: segments))
                let pres = events.filter { $0.event.isPre }
                XCTAssertEqual(pres.count, 2, label)
                XCTAssertGreaterThan(pres.last?.event.distance ?? 0, alertsBefore, "\(label)：回程要提早提醒")
                XCTAssertEqual(events.filter { $0.event.isNear }.count, cam.usesTwoStageAlert ? 2 : 0, label)
                XCTAssertEqual(events.filter { $0.event.isPassed }.count, 2, label)
            }
            let oneWay = runAlerts(engine([camera(north: 1_000)]), segmentedTrack(from: origin, segments: segments))
            XCTAssertEqual(oneWay.filter { $0.event.isPre }.count, 1, "\(name)：只取締北向")
            XCTAssertEqual(oneWay.filter { $0.event.isPassed }.count, 1, name)
        }
    }

    /// 停在照相點後面等紅燈時定位會飄，往前開、轉彎或開遠都不能當成迴轉。
    func testStoppingOrTurningAfterTwoWayCameraDoesNotAlertAgain() {
        let point = GeoMath.destination(from: origin, bearing: 0, distance: 1_000)
        let cam = Camera(id: "two-way", type: .fixed, lat: point.lat, lon: point.lon, speedLimit: 50, address: "測試路")
        let e = engine([cam])
        var events = runAlerts(e, segmentedTrack(from: origin, segments: [(0, 60, 64)]))
        let stop = GeoMath.destination(from: origin, bearing: 0, distance: 1_070)
        for i in 0..<60 {
            let drift = GeoMath.destination(from: stop, bearing: Double(i * 77 % 360), distance: 12)
            events += runAlerts(e, [VehicleFix(point: drift, speedMps: 0.5, course: nil, horizontalAccuracy: 15,
                                               timestamp: t0.addingTimeInterval(65 + Double(i)))])
        }
        events += runAlerts(e, segmentedTrack(from: stop, segments: [(0, 50, 20), (90, 50, 30), (0, 50, 20)],
                                              startTime: t0.addingTimeInterval(130)))
        XCTAssertEqual(events.filter { $0.event.isPre }.count, 1)
        XCTAssertEqual(events.filter { $0.event.isPassed }.count, 1)
    }

    func testCorrected279KDoesNotAlertInTaipei() {
        let camera = Camera(id: "13940-279", type: .fixed, lat: 23.373209, lon: 120.350715,
                            heading: 180, speedLimit: 110, address: "國道一號南向279公里")
        let track = straightTrack(from: GeoPoint(lat: 25.046651, lon: 121.536622),
                                  bearing: 181.6, speedKmh: 60, seconds: 100)
        XCTAssertTrue(runAlerts(engine([camera]), track).isEmpty)
    }

    func testCorrected279KAndRealYuanshanStillAlertSouthbound() {
        let cameras = [
            Camera(id: "279", type: .fixed, lat: 23.373209, lon: 120.350715,
                   heading: 180, speedLimit: 110, address: "國道一號南向279公里"),
            Camera(id: "22.7", type: .fixed, lat: 25.07305, lon: 121.536862,
                   heading: 180, speedLimit: 100, address: "國道一號南向22.7公里"),
        ]
        for camera in cameras {
            let before = GeoMath.destination(from: camera.point, bearing: 0, distance: 1_000)
            let events = runAlerts(engine([camera]), straightTrack(from: before, bearing: 180, speedKmh: 100, seconds: 60))
            XCTAssertEqual(events.filter { $0.event.isPre }.count, 1, camera.address)
            XCTAssertEqual(events.filter { $0.event.isNear }.count, 1, camera.address)
        }
    }

    func testOfficialSectionAssociationCoversZhongrenButNotParallelCamera() throws {
        let start = GeoMath.destination(from: origin, bearing: 0, distance: 200)
        let section = SpeedSection(id: "zhongren-tunnel-f", name: "中仁隧道", start: start,
            end: GeoMath.destination(from: start, bearing: 0, distance: 4_831), lengthMeters: 4_831, speedLimit: 70)
        let middle = GeoMath.destination(from: start, bearing: 0, distance: 2_000)
        let curved = GeoMath.destination(from: middle, bearing: 90, distance: 640)
        let linked = Camera(id: "zhongren", type: .section, lat: curved.lat, lon: curved.lon,
                            speedLimit: 70, address: "蘇花改中仁隧道", sectionGroupID: "zhongren-tunnel")
        let parallel = Camera(id: "parallel", type: .section, lat: curved.lat, lon: curved.lon,
                              speedLimit: 70, address: "旁邊沒有查核雙端的道路")
        let engine = engine([linked, parallel])
        engine.sections = [section]
        XCTAssertTrue(engine.isCoveredBySection(linked))
        XCTAssertFalse(engine.isCoveredBySection(parallel))
        XCTAssertEqual(try JSONDecoder().decode(Camera.self, from: JSONEncoder().encode(linked)).sectionGroupID,
                       "zhongren-tunnel")
        engine.sections = []
        XCTAssertFalse(engine.isCoveredBySection(linked), "關聯的區間真的存在時才可取代固定提醒")
    }

    func testFastRoadUsesLongerThresholds() {
        let cam = camera(north: 3_000, limit: 100)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 90, seconds: 140))
        let pre = events.first { $0.event.isPre }!
        let near = events.first { $0.event.isNear }!
        XCTAssertEqual(pre.event.distance!, 600, accuracy: 30)
        XCTAssertEqual(near.event.distance!, 200, accuracy: 30)
    }

    func testMissingLimitFallsBackToCurrentSpeed() {
        let fast = runAlerts(engine([camera(north: 3_000, limit: nil)]),
                             straightTrack(from: origin, bearing: 0, speedKmh: 90, seconds: 140))
        XCTAssertEqual(fast.first { $0.event.isPre }!.event.distance!, 600, accuracy: 30)

        let slow = runAlerts(engine([camera(north: 2_000, limit: nil)]),
                             straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 160))
        XCTAssertEqual(slow.first { $0.event.isPre }!.event.distance!, 300, accuracy: 15)
    }

    func testOppositeDirectionCameraIsIgnored() {
        let cam = camera(north: 1_000, heading: 180)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 100))
        XCTAssertTrue(events.isEmpty, "取締南向車輛的照相，北上時不應提醒：\(events.map { $0.event })")
    }

    func testCameraBehindIsIgnored() {
        let p = GeoMath.destination(from: origin, bearing: 180, distance: 200)
        let cam = Camera(id: "behind", type: .fixed, lat: p.lat, lon: p.lon, heading: nil, speedLimit: 50)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 60))
        XCTAssertTrue(events.isEmpty)
    }

    func testCameraWithoutHeadingAheadIsAlerted() {
        let cam = camera(north: 800, heading: nil)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 80))
        XCTAssertEqual(events.filter { $0.event.isPre }.count, 1)
        XCTAssertEqual(events.filter { $0.event.isNear }.count, 1)
    }

    func testAxisCameraAlertsBothDirectionsOnItsRoad() {
        // 南北雙向的照相：往北、往南經過都要提醒
        let north = GeoMath.destination(from: origin, bearing: 0, distance: 800)
        let cam = Camera(id: "axis", type: .fixed, lat: north.lat, lon: north.lon, speedLimit: 50, axis: 0)
        let up = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 80))
        XCTAssertEqual(up.filter { $0.event.isPre }.count, 1)

        let farNorth = GeoMath.destination(from: origin, bearing: 0, distance: 1_600)
        let down = runAlerts(engine([cam]), straightTrack(from: farNorth, bearing: 180, speedKmh: 50, seconds: 80))
        XCTAssertEqual(down.filter { $0.event.isPre }.count, 1)
    }

    func testAxisCameraIgnoresCrossRoadTraffic() {
        // 南北雙向的照相位於東邊路口；車輛沿東西向道路往東開，照相在正前方但不該提醒
        let east = GeoMath.destination(from: origin, bearing: 90, distance: 800)
        let cam = Camera(id: "cross", type: .fixed, lat: east.lat, lon: east.lon, speedLimit: 50, axis: 0)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 90, speedKmh: 50, seconds: 80))
        XCTAssertTrue(events.isEmpty, "橫向道路不應提醒：\(events.map { $0.event })")

        // 同樣位置但沒有軸向資料：沿用「在前方就提醒」
        let unknown = Camera(id: "unknown", type: .fixed, lat: east.lat, lon: east.lon, speedLimit: 50)
        let events2 = runAlerts(engine([unknown]), straightTrack(from: origin, bearing: 90, speedKmh: 50, seconds: 80))
        XCTAssertEqual(events2.filter { $0.event.isPre }.count, 1)
    }

    func testSlightlyCurvedRoadStillMatchesDirection() {
        // 照相取締方向 30°，車輛以 10° 前進（夾角 20°，在容許的 45° 內）
        let p = GeoMath.destination(from: origin, bearing: 10, distance: 900)
        let cam = Camera(id: "curve", type: .fixed, lat: p.lat, lon: p.lon, heading: 30, speedLimit: 60)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 10, speedKmh: 60, seconds: 70))
        XCTAssertEqual(events.filter { $0.event.isPre }.count, 1)
    }

    func testOverspeedBeepsEveryFiveSecondsUntilPassed() {
        let cam = camera(north: 1_000, limit: 50)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 70, seconds: 80))
        let started = events.filter { $0.event.isOverspeedStarted }
        let beeps = events.filter { $0.event.isBeep }
        XCTAssertEqual(started.count, 1)
        // 從 300 m 到通過約 15.4 秒；每秒取樣可能略過邊界最後一聲。
        XCTAssertTrue((2...3).contains(beeps.count), "beeps=\(beeps.count)")
        var last = started[0].time
        for b in beeps {
            XCTAssertEqual(b.time - last, 5, accuracy: 0.01)
            last = b.time
        }
        XCTAssertEqual(events.filter { $0.event.isOverspeedEnded }.count, 1)
        let ended = events.first { $0.event.isOverspeedEnded }!
        let passed = events.first { $0.event.isPassed }!
        XCTAssertEqual(beeps.map(\.time), Array(stride(from: started[0].time + 5, to: ended.time, by: 5)))
        XCTAssertLessThanOrEqual(ended.time, passed.time)
    }

    func testSlowingDownStopsBeeping() {
        let cam = camera(north: 1_000, limit: 50)
        // 70 km/h 開 41 秒（約 797 m，離照相約 203 m），之後降到 40 km/h
        let fixes = segmentedTrack(from: origin, segments: [(0, 70, 41), (0, 40, 40)])
        let events = runAlerts(engine([cam]), fixes)
        let ended = events.first { $0.event.isOverspeedEnded }!
        XCTAssertFalse(events.contains { $0.event.isBeep && $0.time > ended.time })
        XCTAssertEqual(events.filter { $0.event.isOverspeedStarted }.count, 1)
    }

    func testToleranceSuppressesSmallOverspeed() {
        var s = AlertSettings()
        s.overspeedToleranceKmh = 10
        let events = runAlerts(engine([camera(north: 1_000, limit: 50)], settings: s),
                               straightTrack(from: origin, bearing: 0, speedKmh: 58, seconds: 80))
        XCTAssertFalse(events.contains { $0.event.isOverspeedStarted })
    }

    func testSectionCameraUsesSectionTolerance() {
        var settings = AlertSettings()
        settings.sectionToleranceKmh = 10
        let cam = camera(north: 1_000, limit: 40, type: .section)
        // 48 km/h：超過 40 但在 50 以內 → 不嗶
        let ok = runAlerts(engine([cam], settings: settings), straightTrack(from: origin, bearing: 0, speedKmh: 48, seconds: 90))
        XCTAssertEqual(ok.filter { $0.event.isPre }.count, 1)
        XCTAssertFalse(ok.contains { $0.event.isOverspeedStarted })
        // 55 km/h：超過 50 → 嗶
        let over = runAlerts(engine([cam], settings: settings), straightTrack(from: origin, bearing: 0, speedKmh: 55, seconds: 90))
        XCTAssertEqual(over.filter { $0.event.isOverspeedStarted }.count, 1)
        // 一般測速照相不受區間容許值影響：48 km/h 經過速限 40 的固定測速 → 嗶
        let fixed = runAlerts(engine([camera(north: 1_000, limit: 40)], settings: settings),
                              straightTrack(from: origin, bearing: 0, speedKmh: 48, seconds: 90))
        XCTAssertEqual(fixed.filter { $0.event.isOverspeedStarted }.count, 1)
    }

    /// 區間照相機在區間路線上：由 SectionSpeedTracker 預告和倒數，這裡不再當成一支固定照相提醒。
    /// 否則自強隧道中段那支會在隧道裡才跳出來，也會和倒數重複。
    func testSectionCameraOnKnownSectionIsNotAlertedAsFixedCamera() {
        let cam = camera(north: 1_000, limit: 50, type: .section)
        let start = GeoMath.destination(from: origin, bearing: 0, distance: 600)
        let end = GeoMath.destination(from: origin, bearing: 0, distance: 1_500)
        let sec = SpeedSection(id: "tunnel-f", name: "隧道（往北）", start: start, end: end,
                               lengthMeters: 900, speedLimit: 50)
        let covered = engine([cam])
        covered.sections = [sec]
        XCTAssertTrue(covered.isCoveredBySection(cam))
        XCTAssertTrue(runAlerts(covered, straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 120)).isEmpty)

        // 沒有對應區間的區間照相機（資料解析不了的那些）仍然要提醒
        let alone = engine([cam])
        let events = runAlerts(alone, straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 120))
        XCTAssertEqual(events.filter { $0.event.isPre }.count, 1)

        // 一般照相不受影響
        let fixed = camera("fixed", north: 1_000, limit: 50)
        let withFixed = engine([fixed])
        withFixed.sections = [sec]
        XCTAssertFalse(withFixed.isCoveredBySection(fixed))
        XCTAssertEqual(runAlerts(withFixed, straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 120))
            .filter { $0.event.isPre }.count, 1)
    }

    func testNearAlertSaysWhetherPreAlertWasGiven() {
        // 正常接近：預告過了
        let normal = runAlerts(engine([camera(north: 1_000)]), straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 90))
        guard case let .nearAlert(_, _, afterPre)? = normal.first(where: { $0.event.isNear })?.event else { return XCTFail() }
        XCTAssertTrue(afterPre)
        // 第一次看到就在近距內：沒有預告過，語音要念完整的句子
        let sudden = runAlerts(engine([camera(north: 80)]), straightTrack(from: origin, bearing: 0, speedKmh: 40, seconds: 20))
        guard case let .nearAlert(_, _, afterPre2)? = sudden.first(where: { $0.event.isNear })?.event else { return XCTFail() }
        XCTAssertFalse(afterPre2)
    }

    func testSectionCameraUsesNearbySectionOverride() {
        // 照相機在區間起點外 400 m（超過 300 m 的範圍，不算在區間路線上），但還是套用那一段的容許值
        let cam = camera(north: 1_000, limit: 40, type: .section)
        let start = GeoMath.destination(from: cam.point, bearing: 0, distance: 400)
        let end = GeoMath.destination(from: start, bearing: 0, distance: 4_000)
        let sec = SpeedSection(id: "s9-f", name: "測試（往北）", start: start, end: end,
                               lengthMeters: 4_000, speedLimit: 40)
        var settings = AlertSettings()      // 預設 +10 → 門檻 50
        let e1 = engine([cam], settings: settings)
        e1.sections = [sec]
        let beepDefault = runAlerts(e1, straightTrack(from: origin, bearing: 0, speedKmh: 55, seconds: 90))
        XCTAssertEqual(beepDefault.filter { $0.event.isOverspeedStarted }.count, 1)

        settings.sectionToleranceOverrides = ["s9": 20]   // 這段 +20 → 門檻 60
        let e2 = engine([cam], settings: settings)
        e2.sections = [sec]
        let quiet = runAlerts(e2, straightTrack(from: origin, bearing: 0, speedKmh: 55, seconds: 90))
        XCTAssertFalse(quiet.contains { $0.event.isOverspeedStarted })
        XCTAssertEqual(e2.nearbySectionGroup(for: cam), "s9")
    }

    func testRedLightCameraHasNoOverspeedWarning() {
        let cam = camera(north: 1_000, limit: 50, type: .redLight)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 80, seconds: 60))
        XCTAssertEqual(events.filter { $0.event.isPre }.count, 1)
        XCTAssertFalse(events.contains { $0.event.isOverspeedStarted })
    }

    func testFirstSeenInsideNearZoneSkipsPreAlert() {
        let cam = camera(north: 80)
        let events = runAlerts(engine([cam]), straightTrack(from: origin, bearing: 0, speedKmh: 40, seconds: 20))
        XCTAssertEqual(events.filter { $0.event.isPre }.count, 0)
        XCTAssertEqual(events.filter { $0.event.isNear }.count, 1)
    }

    func testTwoCamerasInSeriesBothAlertedNoRepeat() {
        let cams = [camera("first", north: 600), camera("second", north: 1_600)]
        let events = runAlerts(engine(cams), straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 160))
        func ids(_ pred: (CameraAlertEvent) -> Bool) -> [String] {
            events.compactMap { e -> String? in
                guard pred(e.event) else { return nil }
                switch e.event {
                case let .preAlert(c, _), let .nearAlert(c, _, _), let .passed(c): return c.id
                default: return nil
                }
            }
        }
        XCTAssertEqual(ids { $0.isPre }, ["first", "second"])
        XCTAssertEqual(ids { $0.isNear }, ["first", "second"])
        XCTAssertEqual(ids { $0.isPassed }, ["first", "second"])
    }

    func testTargetReportsCountdownDistance() {
        let cam = camera(north: 500)
        let e = engine([cam])
        let fixes = straightTrack(from: origin, bearing: 0, speedKmh: 36, seconds: 30)  // 10 m/s
        var distances: [Double] = []
        for f in fixes {
            if let t = e.process(f).target { distances.append(t.distance) }
        }
        XCTAssertFalse(distances.isEmpty)
        // 距離應單調遞減（持續倒數）
        XCTAssertEqual(distances, distances.sorted(by: >))
    }

    func testNoCourseNoAlerts() {
        let cam = camera(north: 200)
        let e = engine([cam])
        let fix = VehicleFix(point: origin, speedMps: 0, course: nil, timestamp: t0)
        XCTAssertTrue(e.process(fix).events.isEmpty)
    }

    func testGPXReplay() throws {
        // north_drive.gpx：從 origin 以 50 km/h 往北開 120 秒
        let fixes = try GPXReplay.load(named: "north_drive")
        XCTAssertGreaterThan(fixes.count, 100)
        let cam = camera(north: 1_000, limit: 40)
        let events = runAlerts(engine([cam]), fixes)
        XCTAssertEqual(events.filter { $0.event.isPre }.count, 1)
        XCTAssertEqual(events.filter { $0.event.isNear }.count, 1)
        XCTAssertEqual(events.filter { $0.event.isPassed }.count, 1)
        XCTAssertEqual(events.filter { $0.event.isOverspeedStarted }.count, 1, "50 km/h 經過速限 40 的照相應該超速")
    }

    // MARK: - 沒有定位（隧道）

    /// 往北開 fixSeconds 秒之後定位中斷，之後每秒只呼叫 tick（App 在隧道裡做的事）。
    private func runWithGap(_ e: CameraAlertEngine, speedKmh: Double, fixSeconds: Int,
                            gapSeconds: Int) -> [TimedEvent<CameraAlertEvent>] {
        var out = runAlerts(e, straightTrack(from: origin, bearing: 0, speedKmh: speedKmh, seconds: fixSeconds))
        for s in 1...gapSeconds {
            let now = t0.addingTimeInterval(Double(fixSeconds + s))
            for event in e.tick(now: now)?.events ?? [] {
                out.append(TimedEvent(time: now.timeIntervalSince(t0), event: event))
            }
        }
        return out
    }

    /// 定位回來時的一筆定位：在起點正北方 distance 公尺。
    private func fix(north distance: Double, speedKmh: Double = 50, at seconds: Int) -> VehicleFix {
        VehicleFix(point: GeoMath.destination(from: origin, bearing: 0, distance: distance),
                   speedMps: SpeedUnit.mps(fromKmh: speedKmh), course: 0, horizontalAccuracy: 5,
                   timestamp: t0.addingTimeInterval(Double(seconds)))
    }

    func testNoFixKeepsAlertingByTime() {
        // 開 10 秒（139 m）進隧道，照相點在隧道裡，還沒進預告距離
        let events = runWithGap(engine([camera(north: 1_000, limit: 50)]), speedKmh: 50, fixSeconds: 10, gapSeconds: 60)
        let pres = events.filter { $0.event.isPre }
        let nears = events.filter { $0.event.isNear }
        XCTAssertEqual(pres.count, 1)
        XCTAssertEqual(nears.count, 1)
        XCTAssertEqual(pres[0].event.distance!, 300, accuracy: 15)
        XCTAssertEqual(nears[0].event.distance!, 100, accuracy: 15)
        XCTAssertEqual(pres[0].time, (1_000 - 300) / SpeedUnit.mps(fromKmh: 50), accuracy: 1.5, "時間要和車速相符")
        guard case let .nearAlert(_, _, afterPre)? = nears.first?.event else { return XCTFail() }
        XCTAssertTrue(afterPre, "預告過了，近距只念距離")
        XCTAssertFalse(events.contains { $0.event.isPassed }, "沒有定位不能說已經通過")
    }

    func testNoFixTargetCountsDownThenDisappears() {
        let e = engine([camera(north: 500)])
        _ = runAlerts(e, straightTrack(from: origin, bearing: 0, speedKmh: 36, seconds: 10))   // 10 m/s，開了 100 m
        var distances: [Double] = []
        for s in 3...39 {
            if let t = e.tick(now: t0.addingTimeInterval(Double(10 + s)))?.target { distances.append(t.distance) }
        }
        XCTAssertEqual(distances, distances.sorted(by: >))
        XCTAssertEqual(distances.first ?? 0, 370, accuracy: 2)
        XCTAssertNil(e.tick(now: t0.addingTimeInterval(55))?.target, "推算已經過了，畫面不再顯示這支")
    }

    func testTickDoesNothingWhileFixesAreFresh() {
        let e = engine([camera(north: 1_000)])
        _ = runAlerts(e, straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 10))
        XCTAssertNil(e.tick(now: t0.addingTimeInterval(11)))
        XCTAssertNil(e.tick(now: t0.addingTimeInterval(12.4)))
        XCTAssertNotNil(e.tick(now: t0.addingTimeInterval(12.5)))
    }

    func testNoFixAtLowSpeedIsNotEstimated() {
        // 開進停車場之類的情況，不是隧道
        let e = engine([camera(north: 400)])
        _ = runAlerts(e, straightTrack(from: origin, bearing: 0, speedKmh: 15, seconds: 5))
        XCTAssertNil(e.tick(now: t0.addingTimeInterval(60)))
    }

    func testFixReturningPastCameraCountsAsPassedOnce() {
        let e = engine([camera(north: 500)])
        let before = runWithGap(e, speedKmh: 50, fixSeconds: 5, gapSeconds: 35)
        XCTAssertEqual(before.filter { $0.event.isPre }.count, 1)
        XCTAssertEqual(before.filter { $0.event.isNear }.count, 1)
        XCTAssertFalse(before.contains { $0.event.isPassed })

        // 出隧道：已經過了照相點一段距離
        let back = e.process(fix(north: 600, at: 41))
        XCTAssertEqual(back.events.filter { $0.isPassed }.count, 1)
        XCTAssertNil(back.target)
        XCTAssertTrue(e.process(fix(north: 614, at: 42)).events.isEmpty, "不重複提醒")
    }

    func testFixReturningBeforeCameraContinuesWithoutRepeating() {
        // 隧道裡塞車：推算已經快到了，定位回來時其實還有 200 m
        let e = engine([camera(north: 1_000)])
        let before = runWithGap(e, speedKmh: 50, fixSeconds: 10, gapSeconds: 60)
        XCTAssertEqual(before.filter { $0.event.isNear }.count, 1)
        var after: [CameraAlertEvent] = []
        for (i, meters) in stride(from: 800.0, through: 1_100, by: 14).enumerated() {
            after += e.process(fix(north: meters, at: 71 + i)).events
        }
        XCTAssertFalse(after.contains { $0.isPre || $0.isNear })
        XCTAssertEqual(after.filter { $0.isPassed }.count, 1, "真的經過時才算通過")
    }

    func testNoFixFindsTunnelCamerasBeyondSearchRadius() {
        // 長隧道：照相點在定位中斷時還很遠，要靠地址知道它在隧道裡
        let inTunnel = camera(north: 5_000, limit: 90, address: "國道五號南向19.7公里(雪山隧道科技執法)")
        let events = runWithGap(engine([inTunnel]), speedKmh: 80, fixSeconds: 5, gapSeconds: 230)
        XCTAssertEqual(events.filter { $0.event.isPre }.count, 1)
        XCTAssertEqual(events.first { $0.event.isPre }?.event.distance ?? 0, 600, accuracy: 30)
        XCTAssertEqual(events.filter { $0.event.isNear }.count, 1)

        // 地址沒有隧道的不推這麼遠（例如搭捷運進地下）
        let onStreet = camera(north: 5_000, limit: 50)
        XCTAssertTrue(runWithGap(engine([onStreet]), speedKmh: 80, fixSeconds: 5, gapSeconds: 230).isEmpty)
        let nearby = camera(north: 1_400, limit: 50)
        XCTAssertEqual(runWithGap(engine([nearby]), speedKmh: 80, fixSeconds: 5, gapSeconds: 60)
            .filter { $0.event.isPre }.count, 1, "隧道出口附近的照相點地址不一定寫隧道")
    }

    func testNoFixCamerasInSeriesAlertInOrderAndPassOnce() {
        let cams = [1_000.0, 2_400, 3_800].enumerated().map { i, meters in
            camera("c\(i)", north: meters, limit: 90, address: "雪山隧道")
        }
        let e = engine(cams)
        let events = runWithGap(e, speedKmh: 80, fixSeconds: 2, gapSeconds: 175)
        let ids = events.compactMap { event -> String? in
            if case let .preAlert(c, _) = event.event { return c.id }
            return nil
        }
        XCTAssertEqual(ids, ["c0", "c1", "c2"])
        XCTAssertEqual(events.filter { $0.event.isNear }.count, 3)
        // 出隧道：前面幾支已經不追蹤，不會一次響三聲
        let back = e.process(fix(north: 3_900, speedKmh: 80, at: 178))
        XCTAssertEqual(back.events.filter { $0.isPassed }.count, 1)
    }

    func testNoFixIgnoresOppositeDirection() {
        let opposite = camera(north: 800, heading: 180)
        XCTAssertTrue(runWithGap(engine([opposite]), speedKmh: 50, fixSeconds: 5, gapSeconds: 60).isEmpty)
        let otherTube = camera(north: 800, heading: 180, address: "國道五號南向19.7公里(雪山隧道科技執法)")
        XCTAssertTrue(runWithGap(engine([otherTube]), speedKmh: 50, fixSeconds: 5, gapSeconds: 60).isEmpty, "對向管道")
    }

    func testNoFixIgnoresCameraOnParallelRoad() {
        // 右前方 50°：開到定位中斷時已經在追蹤，但有定位時距離不會縮到預告範圍，不能因為推算而提醒
        let p = GeoMath.destination(from: origin, bearing: 50, distance: 600)
        let side = Camera(id: "side", type: .fixed, lat: p.lat, lon: p.lon, heading: 0, speedLimit: 50, address: "宜3線3k+850m宜三路")
        XCTAssertTrue(runWithGap(engine([side]), speedKmh: 50, fixSeconds: 2, gapSeconds: 60).isEmpty)
    }

    func testNoFixAllowsTunnelCameraWithDifferentHeading() {
        // 隧道有弧度，資料的方向只有八方位：萬里隧道往照相點的方向和取締方向差 77°
        let curved = camera(north: 900, heading: 77, address: "台2線48.3公里萬里隧道出口處（往基隆）")
        XCTAssertEqual(runWithGap(engine([curved]), speedKmh: 50, fixSeconds: 5, gapSeconds: 60)
            .filter { $0.event.isPre }.count, 1)
    }

    func testNoFixSkipsSectionCameraOnKnownSection() {
        let cam = camera(north: 1_000, limit: 50, type: .section, address: "自強隧道區間測速")
        let start = GeoMath.destination(from: origin, bearing: 0, distance: 600)
        let end = GeoMath.destination(from: origin, bearing: 0, distance: 1_500)
        let e = engine([cam])
        e.sections = [SpeedSection(id: "s-f", name: "測試", start: start, end: end, lengthMeters: 900, speedLimit: 50)]
        XCTAssertTrue(runWithGap(e, speedKmh: 50, fixSeconds: 5, gapSeconds: 60).isEmpty, "由區間的預告和倒數處理")
    }

    func testNoFixStopsBeepingBecauseSpeedIsStale() {
        let e = engine([camera(north: 1_500, limit: 50)])
        let before = runAlerts(e, straightTrack(from: origin, bearing: 0, speedKmh: 70, seconds: 64))
        XCTAssertEqual(before.filter { $0.event.isOverspeedStarted }.count, 1)

        var after: [CameraAlertEvent] = []
        for s in 1...9 { after += e.tick(now: t0.addingTimeInterval(Double(64 + s)))?.events ?? [] }
        XCTAssertFalse(after.contains { $0.isBeep || $0.isOverspeedEnded }, "短暫沒有定位不算結束，但也不嗶")

        let later = e.tick(now: t0.addingTimeInterval(74))
        XCTAssertEqual(later?.events.filter { $0.isOverspeedEnded }.count, 1)
        XCTAssertEqual(later?.target?.isOverspeed, false)
    }

    func testResetForgetsLastFix() {
        let e = engine([camera(north: 1_000)])
        _ = runAlerts(e, straightTrack(from: origin, bearing: 0, speedKmh: 50, seconds: 5))
        e.reset()
        XCTAssertNil(e.lastFix)
        XCTAssertNil(e.tick(now: t0.addingTimeInterval(60)))
    }

    func testCellTowerFixIsNotReliable() {
        func make(speed: Double, accuracy: Double) -> VehicleFix {
            VehicleFix(point: origin, speedMps: speed, course: nil, horizontalAccuracy: accuracy, timestamp: t0)
        }
        XCTAssertTrue(make(speed: 14, accuracy: 5).isReliable)
        XCTAssertTrue(make(speed: 0, accuracy: 30).isReliable, "停紅燈")
        XCTAssertFalse(make(speed: 0, accuracy: 1_414).isReliable, "基地台定位")
        XCTAssertFalse(make(speed: -1, accuracy: 65).isReliable, "沒有車速，不是 GPS")
        XCTAssertFalse(make(speed: 14, accuracy: 0).isReliable, "iOS 回報精度無效")
    }
}

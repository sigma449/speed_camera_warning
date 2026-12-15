import XCTest
@testable import SpeedCamCore

final class SpeedPageContentTests: XCTestCase {
    private let camera = Camera(id: "fixed", type: .fixed, lat: 25, lon: 121.5, speedLimit: 50,
                                address: "羅斯福路四段（往公館）", level: .surface)
    private let section = SpeedSection(id: "section", name: "新北市中和區 台64線 1.6K–5.4K（往新店）",
                                       start: GeoPoint(lat: 25, lon: 121.5), end: GeoPoint(lat: 25, lon: 121.52),
                                       lengthMeters: 3_800, speedLimit: 60)

    private func content(cruising: Bool = true, status: SectionStatus? = nil, target: CameraTarget? = nil,
                         approach: SectionApproach? = nil, speed: Int = 48,
                         settings: AlertSettings = AlertSettings()) -> SpeedPageContent {
        SpeedPageContent(isCruising: cruising, section: status, cameraTarget: target, approach: approach,
                         currentSpeedKmh: speed, settings: settings)
    }

    private func target(_ phase: AlertPhase = .pre, overspeed: Bool = false) -> CameraTarget {
        CameraTarget(camera: camera, distance: 280, phase: phase, isOverspeed: overspeed)
    }

    private func status(remaining: Double = 52.1, overspeed: Bool = false) -> SectionStatus {
        let start = Date(timeIntervalSince1970: 0)
        return SectionStatus(section: section, startTime: start, elapsed: 10, minimumSeconds: 63,
                             remainingSeconds: remaining, earliestExit: start.addingTimeInterval(63),
                             traveledMeters: 2_700, remainingMeters: 1_100, averageKmh: 59.6,
                             suggestedMaxKmh: 70.9, effectiveLimitKmh: 70, isOverspeed: overspeed)
    }

    func testStoppedIgnoresEveryReminder() {
        let stopped = content(cruising: false, status: status(overspeed: true), target: target(overspeed: true),
                              approach: SectionApproach(section: section, distance: 120))
        XCTAssertEqual(stopped, content(cruising: false))
        XCTAssertEqual(stopped.kind, .stopped)
        XCTAssertEqual(stopped.title, "沒有在巡航")
        XCTAssertEqual(stopped.subtitle, "按「開始巡航」才會提醒")
        XCTAssertNil(stopped.speedLimit)
        XCTAssertNil(stopped.measureText)
        XCTAssertFalse(stopped.isOverspeed)
    }

    func testClearAndUnannouncedCameraDoNotShowDistance() {
        let clear = content()
        XCTAssertEqual(clear.kind, .clear)
        XCTAssertEqual(clear.title, "前方沒有照相點")
        XCTAssertNil(clear.speedLimit)
        XCTAssertNil(clear.measureText)

        let ahead = content(target: target(.approaching))
        XCTAssertEqual(ahead.kind, .ahead)
        XCTAssertEqual(ahead.title, "前方有照相點")
        XCTAssertEqual(ahead.subtitle, "測速照相・平面")
        XCTAssertEqual(ahead.speedLimit, 50)
        XCTAssertNil(ahead.measureLabel)
        XCTAssertNil(ahead.measureText)
        XCTAssertNil(ahead.progress)
    }

    func testAnnouncedCameraBeatsSectionApproach() {
        let page = content(target: target(), approach: SectionApproach(section: section, distance: 120))
        XCTAssertEqual(page.kind, .camera)
        XCTAssertEqual(page.title, "測速照相・平面")
        XCTAssertEqual(page.subtitle, "羅斯福路四段（往公館）")
        XCTAssertEqual(page.measureLabel, "距離照相點")
        XCTAssertEqual(page.measureText, "280m")
        XCTAssertEqual(page.progress, 280.0 / 300)
        XCTAssertEqual(page.speedLimit, 50)
    }

    func testSectionApproachBeatsUnannouncedCamera() {
        var fastSection = section
        fastSection.speedLimit = 80
        let page = content(target: target(.approaching),
                           approach: SectionApproach(section: fastSection, distance: 300))
        XCTAssertEqual(page.kind, .sectionApproach)
        XCTAssertEqual(page.subtitle, "台64線 1.6K–5.4K")
        XCTAssertEqual(page.measureLabel, "距離區間起點")
        XCTAssertEqual(page.measureText, "300m")
        XCTAssertEqual(page.progress, 0.5)
        XCTAssertEqual(page.speedLimit, 80)
        XCTAssertFalse(page.isOverspeed)
    }

    func testCameraProgressUsesPostedLimitOrCurrentSpeedAndClamps() {
        var highSpeed = target(.near, overspeed: true)
        highSpeed.camera.speedLimit = 80
        highSpeed.distance = 300
        let fast = content(target: highSpeed, speed: 87)
        XCTAssertEqual(fast.progress, 0.5)
        XCTAssertTrue(fast.isOverspeed)

        var redLight = highSpeed
        redLight.camera.type = .redLight
        redLight.camera.speedLimit = nil
        redLight.distance = 420
        redLight.isOverspeed = false
        XCTAssertEqual(content(target: redLight, speed: 80).progress, 0.7)
        let belowThreshold = content(target: redLight, speed: 79)
        XCTAssertEqual(belowThreshold.progress, 1)
        XCTAssertNil(belowThreshold.speedLimit)

        redLight.distance = -10
        XCTAssertEqual(content(target: redLight).progress, 0)
    }

    func testTechnologyAndMobileUseReminderDetailWithoutSpeedLimit() {
        var nonSpeed = target()
        nonSpeed.camera.type = .tech
        nonSpeed.camera.enforcementItems = "違規停車、闖紅燈、未停讓行人"
        XCTAssertEqual(content(target: nonSpeed).subtitle, "取締：闖紅燈、未停讓行人、違規停車")
        XCTAssertNil(content(target: nonSpeed).speedLimit)

        nonSpeed.camera.type = .mobile
        XCTAssertEqual(content(target: nonSpeed).subtitle, "公告熱點・非即時執法")
        XCTAssertNil(content(target: nonSpeed).speedLimit)
    }

    func testActiveSectionBeatsAnnouncedCameraAndAdviceUsesWholeKmh() {
        let atAdvice = content(status: status(), target: target(overspeed: true), speed: 70)
        XCTAssertEqual(atAdvice.kind, .section)
        XCTAssertEqual(atAdvice.title, "區間測速")
        XCTAssertEqual(atAdvice.subtitle, "均速 60・剩 1.1km")
        XCTAssertEqual(atAdvice.measureLabel, "區間倒數")
        XCTAssertEqual(atAdvice.measureText, "53 秒")
        XCTAssertEqual(atAdvice.advice, .init(text: "建議時速 70 以下", isTooFast: false))
        XCTAssertEqual(atAdvice.speedLimit, 60)
        XCTAssertTrue(atAdvice.isOverspeed)
        XCTAssertNil(atAdvice.progress)

        var estimated = status(overspeed: true)
        estimated.section.lengthEstimated = true
        let aboveAdvice = content(status: estimated, speed: 71)
        XCTAssertEqual(aboveAdvice.subtitle, "均速 60・剩 1.1km・長度為估算")
        XCTAssertEqual(aboveAdvice.advice, .init(text: "請放慢：建議 70 以下", isTooFast: true))
        XCTAssertTrue(aboveAdvice.isOverspeed)
    }

    func testSectionDoneStillShowsCameraOverspeed() {
        let done = content(status: status(remaining: 0), target: target(.near, overspeed: true))
        XCTAssertEqual(done.kind, .sectionDone)
        XCTAssertEqual(done.measureText, "可依速限行駛")
        XCTAssertEqual(done.subtitle, "均速 60・剩 1.1km")
        XCTAssertEqual(done.speedLimit, 60)
        XCTAssertNil(done.measureLabel)
        XCTAssertNil(done.advice)
        XCTAssertTrue(done.isOverspeed)
    }

    func testNonFiniteValuesOmitOnlyTheUnavailableInformation() {
        for invalid in [Double.nan, .infinity, -.infinity] {
            var cameraTarget = target()
            cameraTarget.distance = invalid
            let cameraPage = content(target: cameraTarget)
            XCTAssertNil(cameraPage.progress)
            XCTAssertNil(cameraPage.measureText)
            XCTAssertEqual(cameraPage.speedLimit, 50)

            var active = status(remaining: invalid)
            active.averageKmh = invalid
            let withoutAverage = content(status: active)
            XCTAssertEqual(withoutAverage.kind, .section)
            XCTAssertNil(withoutAverage.measureText)
            XCTAssertEqual(withoutAverage.subtitle, "剩 1.1km")

            active = status()
            active.remainingMeters = invalid
            active.suggestedMaxKmh = invalid
            let withoutDistance = content(status: active)
            XCTAssertEqual(withoutDistance.subtitle, "均速 60")
            XCTAssertEqual(withoutDistance.measureText, "53 秒")
            XCTAssertNil(withoutDistance.advice)
        }

        var settings = AlertSettings()
        settings.generalPreDistance = .infinity
        let invalidThreshold = content(target: target(), settings: settings)
        XCTAssertEqual(invalidThreshold.measureText, "280m")
        XCTAssertNil(invalidThreshold.progress)
    }
}

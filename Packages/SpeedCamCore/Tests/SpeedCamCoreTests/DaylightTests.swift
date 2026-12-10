import XCTest
@testable import SpeedCamCore

final class DaylightTests: XCTestCase {
    private let taipei = GeoPoint(lat: 25.04, lon: 121.56)

    private func time(_ text: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: text))
    }

    /// 臺北日出日落約 12/10 06:27／17:06、6/21 05:04／18:47，前後各留 10 分鐘。
    func testTaipeiSunriseAndSunset() throws {
        for (dark, light) in [("2026-12-10T06:17:00+08:00", "2026-12-10T06:37:00+08:00"),
                              ("2026-12-10T17:16:00+08:00", "2026-12-10T16:56:00+08:00"),
                              ("2026-06-21T04:54:00+08:00", "2026-06-21T05:14:00+08:00"),
                              ("2026-06-21T18:57:00+08:00", "2026-06-21T18:37:00+08:00")] {
            XCTAssertFalse(Daylight.isDay(at: try time(dark), point: taipei), dark)
            XCTAssertTrue(Daylight.isDay(at: try time(light), point: taipei), light)
        }
    }

    func testNoonElevation() throws {
        // 夏至正午太陽幾乎在頭頂，冬至正午約 90 − 25.04 − 23.44 = 41.5 度
        XCTAssertEqual(Daylight.solarElevation(at: try time("2026-06-21T11:56:00+08:00"), point: taipei), 88.4, accuracy: 0.8)
        XCTAssertEqual(Daylight.solarElevation(at: try time("2026-12-22T11:52:00+08:00"), point: taipei), 41.5, accuracy: 0.5)
    }

    func testInvalidInputCountsAsDay() {
        XCTAssertTrue(Daylight.isDay(at: Date(timeIntervalSince1970: .nan), point: taipei))
        XCTAssertTrue(Daylight.isDay(at: Date(), point: GeoPoint(lat: .nan, lon: 121)))
    }
}

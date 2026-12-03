import Foundation
import XCTest
@testable import SpeedCamCore

final class TripLogTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 0.125)
    private let stamp = "1970-01-01T00:00:00.125Z"

    func testFixRowIncludesMillisecondsPrecisionAndReliability() {
        XCTAssertEqual(TripLog.header, "time,kind,lat,lon,accuracy,speedKmh,course,reliable,detail")
        let fix = VehicleFix(point: GeoPoint(lat: 24.12345678, lon: 121.5), speedMps: 10,
                             course: 89.96, horizontalAccuracy: 5.12, timestamp: time)
        XCTAssertEqual(TripLog.row(fix: fix), "\(stamp),fix,24.1234568,121.5000000,5.1,36.0,90.0,1,")
    }

    func testEnteredRowOmitsSectionPath() {
        let p = GeoPoint(lat: 24.1234567, lon: 121.7654321)
        let s = SpeedSection(id: "beiyi-2-f", name: "北宜", start: p, end: p,
                             lengthMeters: 6000, speedLimit: 40, path: [p, p])
        XCTAssertEqual(TripLog.row(time: time, section: .entered(section: s, minimumSeconds: 432)),
                       "\(stamp),section,,,,,,,entered id=beiyi-2-f min=432")
        XCTAssertEqual(TripLog.row(time: time, section: .completed(section: s, averageKmh: 47.32, withinLimit: true)),
                       "\(stamp),section,,,,,,,completed id=beiyi-2-f avg=47.3 within=1")
    }

    func testUnreliableFixPreservesMeasurementsAndEmptyCourse() {
        let fix = VehicleFix(point: GeoPoint(lat: 24, lon: 121), speedMps: 10,
                             course: nil, horizontalAccuracy: 150, timestamp: time)
        XCTAssertEqual(TripLog.row(fix: fix), "\(stamp),fix,24.0000000,121.0000000,150.0,36.0,,0,")
    }

    func testCameraRowsIdentifyTargetAndNearPhase() {
        let c = Camera(id: "cam", type: .fixed, lat: 24, lon: 121)
        XCTAssertEqual(TripLog.row(time: time, camera: .preAlert(camera: c, distance: 297.8)),
                       "\(stamp),camera,,,,,,,pre id=cam type=fixed dist=298")
        XCTAssertEqual(TripLog.row(time: time, camera: .nearAlert(camera: c, distance: 101, afterPre: true)),
                       "\(stamp),camera,,,,,,,near id=cam dist=101 afterPre=1")
    }

    func testBarometerRowsKeepCentimetersAndBlankNonFiniteValues() {
        XCTAssertEqual(TripLog.row(time: time, relativeAltitude: -8.456, pressureKPa: 101.2346),
                       "\(stamp),baro,,,,,,,rel=-8.46 kPa=101.235")
        XCTAssertEqual(TripLog.row(time: time, absoluteAltitude: 12.346, accuracy: 4.5, precision: 0.25),
                       "\(stamp),alt,,,,,,,alt=12.35 acc=4.50 prec=0.25")
        XCTAssertEqual(TripLog.row(time: time, relativeAltitude: .nan, pressureKPa: .infinity),
                       "\(stamp),baro,,,,,,,rel= kPa=")
    }

    func testNoteRowEscapesCSVDelimiters() {
        XCTAssertEqual(TripLog.row(time: time, note: "tick"), "\(stamp),note,,,,,,,tick")
        for (raw, escaped) in [("a,b", "\"a,b\""), ("a\"b", "\"a\"\"b\""), ("a\nb", "\"a\nb\""),
                               ("a\rb", "\"a\rb\""), ("a\r\nb", "\"a\r\nb\"")] {
            XCTAssertEqual(TripLog.row(time: time, note: raw), "\(stamp),note,,,,,,,\(escaped)")
        }
    }

    func testNonFiniteAndMissingValuesProduceEmptyFields() {
        var fix = VehicleFix(point: GeoPoint(lat: .nan, lon: -.infinity), speedMps: .nan,
                             course: .infinity, horizontalAccuracy: .infinity, timestamp: time)
        XCTAssertEqual(TripLog.row(fix: fix), "\(stamp),fix,,,,,,0,")
        fix.course = nil
        fix.speedMps = .infinity
        XCTAssertEqual(TripLog.row(fix: fix), "\(stamp),fix,,,,,,0,")
        XCTAssertEqual(TripLog.row(time: time, camera: .overspeedStarted(limit: 40, speedKmh: .nan)),
                       "\(stamp),camera,,,,,,,overspeedStarted limit=40 speed=")
    }
}

import XCTest
@testable import SpeedCamCore

/// 用 App 內建的全台路網跑三條合成軌跡（沿 OSM 路網產生，不是實際騎乘紀錄），
/// 結果要和 2026-12-21 使用者核對過的 Python 試算程式完全一樣：確認移植沒有走樣。
final class ExpresswayParityTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Case: Decodable {
            let name: String
            let points: [[Double?]]
            let expected: [Expected]
        }

        struct Expected: Decodable {
            let start: Double
            let end: Double
            let name: String
            let from: String?
            let to: String?
            let distanceMeters: Double
            let elevatedFraction: Double
        }

        let cases: [Case]
    }

    private static let network: ExpresswayNetwork? = {
        // 測試檔在 Packages/SpeedCamCore/Tests/SpeedCamCoreTests/，資料在 SpeedCam/Resources/（本機 Docker 掛在 /SpeedCam/Resources）
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("SpeedCam/Resources/expressway_network.json")
        return (try? Data(contentsOf: url)).flatMap { try? ExpresswayNetwork.decode(from: $0) }
    }()

    func testMatchesPythonTrial() throws {
        let network = try XCTUnwrap(Self.network, "讀不到 SpeedCam/Resources/expressway_network.json")
        let url = try XCTUnwrap(Bundle.module.url(forResource: "expressway_parity", withExtension: "json", subdirectory: "Fixtures"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        XCTAssertEqual(fixture.cases.count, 3)
        for c in fixture.cases {
            let points = c.points.compactMap { p -> RidePoint? in
                guard p.count == 7, let t = p[0], let lat = p[1], let lon = p[2], let acc = p[3], let speed = p[4] else { return nil }
                return RidePoint(time: Date(timeIntervalSince1970: t), point: GeoPoint(lat: lat, lon: lon), accuracy: acc,
                                 speedMps: speed, course: p[5], altitude: p[6])
            }
            XCTAssertEqual(points.count, c.points.count, c.name)
            let result = ExpresswayDetector.analyse(points: points, network: network)
            XCTAssertEqual(result.usedBarometer, points.contains { $0.altitude != nil }, c.name)
            XCTAssertEqual(result.segments.count, c.expected.count, c.name)
            for (got, want) in zip(result.segments, c.expected) {
                XCTAssertEqual(got.start.timeIntervalSince1970, want.start, c.name)
                XCTAssertEqual(got.end.timeIntervalSince1970, want.end, c.name)
                XCTAssertEqual(got.name, want.name, c.name)
                XCTAssertEqual(got.from, want.from, c.name)
                XCTAssertEqual(got.to, want.to, c.name)
                XCTAssertEqual(got.distanceMeters, want.distanceMeters, accuracy: 1, c.name)
                XCTAssertEqual(got.elevatedFraction, want.elevatedFraction, accuracy: 0.006, c.name)
            }
        }
    }

    func testFreewayOnTaichungCase() throws {
        let network = try XCTUnwrap(Self.network)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "expressway_parity", withExtension: "json", subdirectory: "Fixtures"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        let c = try XCTUnwrap(fixture.cases.first { $0.name == "台74台中" })
        let points = c.points.map { p in
            RidePoint(time: Date(timeIntervalSince1970: p[0]!), point: GeoPoint(lat: p[1]!, lon: p[2]!), accuracy: p[3]!,
                      speedMps: p[4]!, course: p[5], altitude: p[6])
        }
        let segment = try XCTUnwrap(ExpresswayDetector.analyse(points: points, network: network).segments.first)
        // 這條合成路線從烏日交流道上國道3號，經快官交流道（國道匝道）接台74 後 1 秒內就下：整段算國道，
        // 最後那 1 秒的台74 太短，併入前一段不另外分色
        XCTAssertEqual(segment.parts.map(\.isFreeway), [true])
        XCTAssertTrue(segment.isFreeway)
    }
}

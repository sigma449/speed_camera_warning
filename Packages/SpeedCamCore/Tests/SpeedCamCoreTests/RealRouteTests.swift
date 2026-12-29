import XCTest
@testable import SpeedCamCore

/// 用 Apple 實際規劃的路線（2026-11-06 路線實測的結果，Fixtures/real_routes.json）和 App 內建的線形測試。
/// 這些情況是實測時找出來的，改比對的參數或重新產生線形後，都要維持同樣的結果。
final class RealRouteTests: XCTestCase {
    private struct Route: Decodable {
        let label: String
        let hasHighways: Bool
        let hasTolls: Bool
        let points: [[Double]]
        let time: Double?

        var facts: RouteFacts {
            RouteFacts(hasHighways: hasHighways, hasTolls: hasTolls,
                       points: points.map { GeoPoint(lat: $0[0], lon: $0[1]) }, travelTime: time ?? 0)
        }
    }

    private static let routes: [String: RouteFacts] = {
        guard let url = Bundle.module.url(forResource: "real_routes", withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Route].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: list.map { ($0.label, $0.facts) })
    }()

    private func rules() throws -> RouteRules {
        // 測試檔在 Packages/SpeedCamCore/Tests/SpeedCamCoreTests/，資料在 SpeedCam/Resources/
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("SpeedCam/Resources/road_lines.json")
        guard let data = try? Data(contentsOf: url) else {
            throw XCTSkip("只掛載套件目錄時讀不到 \(url.path)，CI 會跑")
        }
        return RouteRules(data: try RoadLineData.decode(from: data))
    }

    private func route(_ label: String) throws -> RouteFacts {
        try XCTUnwrap(Self.routes[label], "測試資料沒有「\(label)」")
    }

    private func isFreeway(_ issues: [RouteIssue]) -> Bool {
        issues.contains { if case .freeway = $0 { return true } else { return false } }
    }

    func testLineDataLooksComplete() throws {
        let rules = try rules()
        XCTAssertFalse(rules.freeways.isEmpty)
        XCTAssertFalse(rules.whitePlateRestricted.isEmpty)
    }

    func testRedYellowCatchesTollFreeFreeways() throws {
        let rules = try rules()
        for label in ["免費國6", "免費國2", "短程國3", "免費國8"] {
            let facts = try route(label)
            XCTAssertFalse(facts.hasTolls, label)
            XCTAssertTrue(isFreeway(rules.issues(of: facts, mode: .motorcycleRedYellow)), label)
        }
    }

    func testRedYellowKeepsExpresswaysAndElevatedRoads() throws {
        let rules = try rules()
        for label in ["台64接台61", "台62旁邊的國3", "建國高架", "台88"] {
            let facts = try route(label)
            XCTAssertTrue(facts.hasHighways, label)
            XCTAssertEqual(rules.issues(of: facts, mode: .motorcycleRedYellow), [], label)
        }
    }

    /// 國道3甲開放大型重機而且免收費（2026-12-29 使用者同意放行）；Apple 標成收費，白牌仍然不能走。
    func testRedYellowUsesFreeway3A() async throws {
        let rules = try rules()
        XCTAssertFalse(rules.heavyMotorcycleFreeways.isEmpty)
        let open = try route("國道3甲"), surface = try route("深坑到辛亥路不走國道")
        XCTAssertTrue(open.hasTolls)
        XCTAssertEqual(rules.issues(of: open, mode: .motorcycleRedYellow), [])
        XCTAssertTrue(isFreeway(rules.issues(of: open, mode: .motorcycleWhite)))

        let plan = try await rules.plan(mode: .motorcycleRedYellow) { _ in [("平面", surface), ("國道3甲", open)] }
        XCTAssertEqual(plan.route, "國道3甲")
        XCTAssertEqual(plan.note(for: .motorcycleRedYellow), "走國道3甲")
        XCTAssertNil(plan.warning)

        // 後面接國道5號就不行，收費也照樣算
        let further = rules.issues(of: try route("國道3甲接國5"), mode: .motorcycleRedYellow)
        XCTAssertTrue(isFreeway(further))
        XCTAssertTrue(further.contains(.toll))
    }

    func testRoadsNextToFreewaysAreNotFreeways() throws {
        let rules = try rules()
        for label in ["縣道191旁邊的國5", "大同路", "市民大道平面"] {
            let facts = try route(label)
            XCTAssertFalse(facts.hasHighways, label)
            XCTAssertEqual(rules.issues(of: facts, mode: .motorcycleRedYellow), [], label)
        }
    }

    func testParallelRoadIsNearButNotOnTheFreeway() throws {
        let rules = try rules()
        let overlap = rules.freeways.overlap(with: try route("台62旁邊的國3").points)
        XCTAssertGreaterThan(overlap.longestRun, 1_000)
        XCTAssertEqual(overlap.longestCloseRun, 0)
    }

    func testWhitePlateRejectsExpresswaysAndElevatedRoads() throws {
        let rules = try rules()
        XCTAssertTrue(rules.issues(of: try route("建國高架"), mode: .motorcycleWhite).contains(.highway))
        let zhoumei = rules.issues(of: try route("洲美快速道路"), mode: .motorcycleWhite)
        XCTAssertTrue(zhoumei.contains { if case .restrictedRoad = $0 { return true } else { return false } })
    }

    func testWhitePlateAcceptsSurfaceRoads() throws {
        let rules = try rules()
        for label in ["大同路", "市民大道平面"] {
            XCTAssertEqual(rules.issues(of: try route(label), mode: .motorcycleWhite), [], label)
        }
    }
}

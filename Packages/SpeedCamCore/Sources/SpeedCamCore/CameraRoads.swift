import Foundation

/// 每支照相點所在的那條路，往前後各約 800 m
/// （`SpeedCam/Resources/camera_roads.json`，由 `data-pipeline/build_camera_roads.py` 用全台道路產生）。
/// 只有座標核對過、真的在自己那條路上的照相點才列在裡面；官方座標有少數偏了一百公尺以上，不能拿來判斷。
public struct CameraRoads: Decodable, Sendable {
    public static let none = CameraRoads(paths: [:], freeways: [])
    /// 照相點離自己那條路最多這麼遠；更遠就是資料更新後位置改了，要重新核對。
    static let maxOffset = 65.0

    private let encoded: [String: [[Int]]]
    /// 在機車不能上的國道上的照相點 id。國道3甲開放大型重機，不算。
    public let freeways: Set<String>

    private enum CodingKeys: String, CodingKey {
        case encoded = "roads"
        case freeways
    }

    /// paths：照相點 id → 所在的路（路口有好幾條）。
    init(paths: [String: [[GeoPoint]]], freeways: Set<String>) {
        encoded = paths.mapValues { $0.map(Self.encode) }
        self.freeways = freeways
    }

    /// 這支照相點所在的路；沒有核對過、或位置和核對時不同，就是空的。
    func paths(for camera: Camera) -> [[GeoPoint]] {
        let paths = (encoded[camera.id] ?? []).compactMap(Self.decode)
        let isOnRoads = paths.allSatisfy { path in
            zip(path, path.dropFirst()).contains {
                GeoMath.project(camera.point, ontoSegment: $0, $1).distance <= Self.maxOffset
            }
        }
        return isOnRoads ? paths : []
    }

    /// [緯度, 經度, 緯度差, 經度差, …]，單位 0.00001 度。
    private static func encode(_ path: [GeoPoint]) -> [Int] {
        var result: [Int] = [], lat = 0, lon = 0
        for p in path {
            let y = Int((p.lat * 100_000).rounded()), x = Int((p.lon * 100_000).rounded())
            result += [y - lat, x - lon]
            (lat, lon) = (y, x)
        }
        return result
    }

    private static func decode(_ values: [Int]) -> [GeoPoint]? {
        guard values.count >= 4, values.count.isMultiple(of: 2) else { return nil }
        var lat = 0, lon = 0
        return stride(from: 0, to: values.count, by: 2).map { (i: Int) -> GeoPoint in
            lat += values[i]
            lon += values[i + 1]
            return GeoPoint(lat: Double(lat) / 100_000, lon: Double(lon) / 100_000)
        }
    }
}

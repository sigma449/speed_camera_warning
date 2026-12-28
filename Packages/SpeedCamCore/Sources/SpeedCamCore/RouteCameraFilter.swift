import Foundation

/// 導航時哪些照相點「確定不在目前走的路上」，不用提醒。
///
/// 只看直線距離和方向的話，旁邊平行道路、隔壁街區的照相點也會提醒（2026-12-28 實車：7.6 公里導航中有 3 支，
/// 最近只到 185～493 m）。使用者同意的條件是「確定不是我目前走的路」才不提醒，所以要全部成立：
/// 1. 正沿著路線走（`RouteProgress.isFollowing`）；一離開路線，App 就不再使用這份結果，照常提醒。
/// 2. 照相點的座標核對過，知道它在哪條路上（`CameraRoads`）。
/// 3. 那條路和路線沒有重疊。路線在照相點之前就轉走的，轉彎前仍然走在同一條路上，照常提醒。
/// 4. 離整條路線比「近距提醒距離＋`followDistance`」還遠：人還在路線旁邊時，離照相點一定比近距提醒距離遠，
///    所以就算臨時沒照路線走，近距提醒也來得及。
public struct RouteCameraFilter: Sendable {
    /// 離路線這麼近才算正沿著路線走（公尺）。
    public static let followDistance = 30.0
    /// 只判斷離人和路線都這麼近的照相點。`CameraRoads` 的路形只有前後 800 m，更遠就不能確定（預告可以設到 1,500 m）。
    static let measuredDistance = 700.0
    /// 沿著照相點那條路每隔多遠檢查一次；連續兩點和路線同方向才算重疊，垂直穿過路口不算。
    static let sampleSpacing = 25.0

    private struct Known: Sendable {
        var point: GeoPoint
        var distance: Double
    }

    /// 確定不和路線走同一條路的照相點，和離路線最近多遠。
    private let elsewhere: [String: Known]

    public init(polyline: [GeoPoint], cameras: SpatialIndex, roads: CameraRoads) {
        let route = RoadMatcher(lines: [polyline])
        var result: [String: Known] = [:]
        for (camera, distance) in Self.nearby(polyline, cameras: cameras) {
            let paths = roads.paths(for: camera)
            guard !paths.isEmpty, !paths.contains(where: { Self.isShared($0, camera: camera.point, route: route) }) else { continue }
            result[camera.id] = Known(point: camera.point, distance: distance)
        }
        elsewhere = result
    }

    /// 正沿著路線走時，這支照相點是不是確定在別條路上。
    /// vehicle：現在的位置；nearDistance：這支照相點的近距提醒距離。
    public func isElsewhere(_ camera: Camera, from vehicle: GeoPoint, nearDistance: Double) -> Bool {
        // 導航中才新增或換了位置的照相點不在這份結果裡，照常提醒。
        guard let known = elsewhere[camera.id], known.point == camera.point,
              GeoMath.distance(vehicle, camera.point) <= Self.measuredDistance else { return false }
        return known.distance > nearDistance + Self.followDistance
    }

    /// 路線附近的照相點，和離路線最近多遠。
    private static func nearby(_ polyline: [GeoPoint], cameras: SpatialIndex) -> [(Camera, Double)] {
        var result: [String: (camera: Camera, distance: Double)] = [:]
        var start = 0
        while start < polyline.count - 1 {
            // 幾百公尺找一次附近的照相點就夠，不用每一小段都找。
            var end = start, length = 0.0
            repeat {
                length += GeoMath.distance(polyline[end], polyline[end + 1])
                end += 1
            } while end < polyline.count - 1 && length < 300
            for (camera, _) in cameras.cameras(near: polyline[start], radius: measuredDistance + length) {
                var best = result[camera.id]?.distance ?? .infinity
                for i in start..<end {
                    best = min(best, GeoMath.project(camera.point, ontoSegment: polyline[i], polyline[i + 1]).distance)
                }
                result[camera.id] = (camera, best)
            }
            start = end
        }
        return result.values.filter { $0.distance <= measuredDistance }.map { ($0.camera, $0.distance) }
    }

    /// 路線有沒有沿著照相點這條路、往照相點的方向走。
    private static func isShared(_ path: [GeoPoint], camera: GeoPoint, route: RoadMatcher) -> Bool {
        var nearest = 0, foot = path[0], best = Double.infinity
        for i in 0..<(path.count - 1) {
            let projection = GeoMath.project(camera, ontoSegment: path[i], path[i + 1])
            if projection.distance < best { (nearest, foot, best) = (i, projection.point, projection.distance) }
        }
        let back: [GeoPoint] = [foot] + path[...nearest].reversed()
        let ahead: [GeoPoint] = [foot] + path[(nearest + 1)...]
        return isAlong(back, route: route) || isAlong(ahead, route: route)
    }

    /// outward：從照相點往外走的路形；路線要反過來，往照相點的方向走才算。
    private static func isAlong(_ outward: [GeoPoint], route: RoadMatcher) -> Bool {
        var untilSample = sampleSpacing, matches = 0
        for (a, b) in zip(outward, outward.dropFirst()) {
            let length = GeoMath.distance(a, b)
            guard length > 0 else { continue }
            let toCamera = GeoMath.bearing(from: b, to: a)
            while untilSample <= length {
                let t = untilSample / length
                let p = GeoPoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
                matches = route.passes(p, course: toCamera) ? matches + 1 : 0
                if matches >= 2 { return true }
                untilSample += sampleSpacing
            }
            untilSample -= length
        }
        return false
    }
}

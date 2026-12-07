import Foundation

/// 導航路線上「已經走過」的部分：地圖把這一段畫成灰色，藍色只留還沒走的路。
/// 距離沿著同一條折線累計，和 `RouteProgressTracker` 的進度一致。
public enum RouteTrail {
    /// 從起點沿折線走 `distance` 公尺的那一段；終點是內插出來的點，剛好落在目前進度上。
    /// 距離 ≤ 0 或折線不到兩點時回傳空陣列；超過全長時回傳整條。
    public static func traveled(_ polyline: [GeoPoint], upTo distance: Double) -> [GeoPoint] {
        guard polyline.count > 1, distance.isFinite, distance > 0 else { return [] }
        var result = [polyline[0]]
        var walked = 0.0
        for i in 1..<polyline.count {
            let a = polyline[i - 1], b = polyline[i]
            let length = GeoMath.distance(a, b)
            if walked + length >= distance {
                let t = length > 0 ? (distance - walked) / length : 0
                result.append(GeoPoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t))
                return result
            }
            walked += length
            result.append(b)
        }
        return result
    }

    /// 點投影到折線最近位置時，從起點算起的沿線距離（展示畫面用來決定灰色畫到哪裡）。
    public static func distanceAlong(_ polyline: [GeoPoint], nearestTo point: GeoPoint) -> Double {
        guard polyline.count > 1 else { return 0 }
        var walked = 0.0
        var best = (distance: Double.infinity, along: 0.0)
        for i in 1..<polyline.count {
            let a = polyline[i - 1], b = polyline[i]
            let length = GeoMath.distance(a, b)
            let projection = GeoMath.project(point, ontoSegment: a, b)
            if projection.distance < best.distance {
                best = (projection.distance, walked + projection.t * length)
            }
            walked += length
        }
        return best.along
    }
}

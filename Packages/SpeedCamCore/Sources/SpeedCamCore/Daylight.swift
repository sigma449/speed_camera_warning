import Foundation

/// 用日期和經緯度算太陽高度，決定地圖白天用淺色、晚上用深色。
/// 簡化的太陽位置公式，日出日落誤差約幾分鐘，只用來切換底圖。
public enum Daylight {
    /// 太陽（含大氣折射與日面半徑）還在地平線上。時間或座標無效時當作白天。
    public static func isDay(at date: Date, point: GeoPoint) -> Bool {
        let elevation = solarElevation(at: date, point: point)
        return !elevation.isFinite || elevation > -0.833
    }

    /// 太陽中心的仰角（度）。
    static func solarElevation(at date: Date, point: GeoPoint) -> Double {
        // 從 J2000（2000-01-01 12:00 UTC）起算的天數
        let days = (date.timeIntervalSince1970 - 946_728_000) / 86_400
        let anomaly = GeoMath.rad(357.529 + 0.985_600_28 * days)
        let longitude = GeoMath.rad(280.459 + 0.985_647_36 * days + 1.915 * sin(anomaly) + 0.020 * sin(2 * anomaly))
        let obliquity = GeoMath.rad(23.439)
        let rightAscension = atan2(cos(obliquity) * sin(longitude), cos(longitude))
        let declination = asin(sin(obliquity) * sin(longitude))
        let siderealDegrees = (18.697_374_558 + 24.065_709_824_419_08 * days) * 15 + point.lon
        let hourAngle = GeoMath.rad(siderealDegrees) - rightAscension
        let latitude = GeoMath.rad(point.lat)
        return GeoMath.deg(asin(sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(hourAngle)))
    }
}

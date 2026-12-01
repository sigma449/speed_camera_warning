import Foundation

public enum TripLog {
    public static let header = "time,kind,lat,lon,accuracy,speedKmh,course,reliable,detail"

    private static let utc: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter
    }()

    private static func stamp(_ time: Date) -> String {
        time.timeIntervalSinceReferenceDate.isFinite ? utc.string(from: time) : ""
    }

    private static func number(_ value: Double?, _ places: Int) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.\(places)f", value)
    }

    public static func row(fix: VehicleFix) -> String {
        [stamp(fix.timestamp), "fix", number(fix.point.lat, 7), number(fix.point.lon, 7),
         number(fix.horizontalAccuracy, 1), number(fix.speedMps.isFinite ? fix.speedKmh : nil, 1),
         number(fix.course, 1), fix.isReliable ? "1" : "0", ""].joined(separator: ",")
    }

    private static func event(_ time: Date, _ kind: String, _ detail: String) -> String {
        let quoted = detail.rangeOfCharacter(from: CharacterSet(charactersIn: ",\"\r\n")) != nil
        let field = quoted ? "\"" + detail.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : detail
        return "\(stamp(time)),\(kind),,,,,,,\(field)"
    }

    private static func caseName<T>(_ value: T) -> String {
        // 有關聯值只讀標籤，不展開區間路形；只有無關聯值的 case 才轉成文字。
        if let payload = Mirror(reflecting: value).children.first { return payload.label ?? "unknown" }
        return String(reflecting: value).split(separator: ".").last.map(String.init) ?? "unknown"
    }

    public static func row(time: Date, section: SectionEvent) -> String {
        let detail: String
        switch section {
        case let .approaching(s, distance): detail = "approaching id=\(s.id) dist=\(number(distance, 0))"
        case let .entered(s, minimum): detail = "entered id=\(s.id) min=\(minimum)"
        case let .completed(s, average, within):
            detail = "completed id=\(s.id) avg=\(number(average, 1)) within=\(within ? 1 : 0)"
        case let .aborted(s): detail = "aborted id=\(s.id)"
        case let .remaining(seconds): detail = "remaining s=\(seconds)"
        case .zeroReached: detail = "zeroReached"
        case let .overspeedStarted(threshold): detail = "overspeedStarted threshold=\(threshold)"
        case .overspeedBeep: detail = "overspeedBeep"
        case .overspeedEnded: detail = "overspeedEnded"
        @unknown default: detail = caseName(section)
        }
        return event(time, "section", detail)
    }

    public static func row(time: Date, camera: CameraAlertEvent) -> String {
        let detail: String
        switch camera {
        case let .preAlert(c, distance): detail = "pre id=\(c.id) type=\(c.type.rawValue) dist=\(number(distance, 0))"
        case let .nearAlert(c, distance, afterPre):
            detail = "near id=\(c.id) dist=\(number(distance, 0)) afterPre=\(afterPre ? 1 : 0)"
        case let .passed(c): detail = "passed id=\(c.id)"
        case let .overspeedStarted(limit, speed): detail = "overspeedStarted limit=\(limit) speed=\(number(speed, 1))"
        case .overspeedBeep: detail = "overspeedBeep"
        case .overspeedEnded: detail = "overspeedEnded"
        @unknown default: detail = caseName(camera)
        }
        return event(time, "camera", detail)
    }

    public static func row(time: Date, note: String) -> String { event(time, "note", note) }
}

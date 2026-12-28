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

    /// 確定不在目前走的路上而沒有提醒的照相點：用來核對有沒有略過不該略過的。
    public static func row(time: Date, skipped: SkippedCamera) -> String {
        event(time, "camera", "skip id=\(skipped.camera.id) type=\(skipped.camera.type.rawValue)"
            + " dist=\(number(skipped.distance, 0)) reason=\(skipped.reason.rawValue)")
    }

    public static func row(time: Date, note: String) -> String { event(time, "note", note) }

    static func motionRow(at time: Date, _ detail: String) -> String { event(time, "motion", detail) }

    /// 氣壓計：`rel` 是相對本趟開始讀取時的高度變化（公尺），`kPa` 是當下氣壓。
    /// 天氣會讓相對高度慢慢漂移，只適合比較短時間（例如上下匝道幾十秒）內的變化。
    public static func row(time: Date, relativeAltitude: Double, pressureKPa: Double) -> String {
        event(time, "baro", "rel=\(number(relativeAltitude, 2)) kPa=\(number(pressureKPa, 3))")
    }

    /// App 自己的 CPU（一個核心為 100%）、記憶體（MB）與當下狀態；讀不到的值留空。
    public static func row(time: Date, resources r: ResourceSample) -> String {
        func flag(_ value: Bool?) -> String { value.map { $0 ? "1" : "0" } ?? "" }
        let parts = ["cpu=\(number(r.cpuPercent, 1))", "mem=\(number(r.footprintMB, 1))", "avail=\(number(r.availableMB, 0))",
                     "thermal=\(r.thermal)", "lowPower=\(flag(r.lowPower))", "battery=\(number(r.batteryLevel, 2))",
                     "charging=\(flag(r.charging))", "bright=\(number(r.brightness, 2))", "screen=\(r.screen)",
                     "nav=\(flag(r.navigating))", "follow=\(r.followMode ?? "")"]
        return event(time, "perf", parts.joined(separator: " "))
    }

    /// iOS 15 起系統融合 GPS 與氣壓的絕對高度（公尺）；acc 為精確度、prec 為解析度（公尺）。
    public static func row(time: Date, absoluteAltitude: Double, accuracy: Double, precision: Double) -> String {
        event(time, "alt", "alt=\(number(absoluteAltitude, 2)) acc=\(number(accuracy, 2)) prec=\(number(precision, 2))")
    }
}

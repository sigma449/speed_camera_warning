import Foundation

/// 提醒相關的所有可調整設定。預設值依照與使用者確認的規格：
/// - 一般道路：預告 300 m、近距 100 m
/// - 速限 ≥ 80 的道路（快速道路、高速公路）：預告 600 m、近距 200 m
/// - 固定照相超速每 5 秒、區間超速每 15 秒嗶一聲
/// - 區間測速：每分鐘、最後 30 秒、最後 10 秒、歸零各提醒一次
public struct AlertSettings: Codable, Equatable, Sendable {
    // MARK: 測速提醒距離
    public var generalPreDistance: Double = 300
    public var generalNearDistance: Double = 100
    public var fastPreDistance: Double = 600
    public var fastNearDistance: Double = 200
    /// 速限大於等於這個值，就視為快速道路或高速公路。
    public var fastRoadSpeedLimit: Int = 80
    /// 近距至少比預告近這麼多，兩段提醒才分得開。
    public static let minimumStageGap = 50.0

    // 設定畫面可調的範圍，會隨另一段的距離變動，近距調不過預告。
    public var generalPreRange: ClosedRange<Double> { Self.preRange(100...800, near: generalNearDistance) }
    public var generalNearRange: ClosedRange<Double> { Self.nearRange(50...300, pre: generalPreDistance) }
    public var fastPreRange: ClosedRange<Double> { Self.preRange(300...1_500, near: fastNearDistance) }
    public var fastNearRange: ClosedRange<Double> { Self.nearRange(100...600, pre: fastPreDistance) }

    private static func preRange(_ range: ClosedRange<Double>, near: Double) -> ClosedRange<Double> {
        min(range.upperBound, max(range.lowerBound, near + minimumStageGap))...range.upperBound
    }

    private static func nearRange(_ range: ClosedRange<Double>, pre: Double) -> ClosedRange<Double> {
        range.lowerBound...max(range.lowerBound, min(range.upperBound, pre - minimumStageGap))
    }

    /// 舊版可以把近距設得比預告遠：較遠的當預告、較近的當近距，最早提醒的距離不變。
    private static func orderedStages(pre: Double, near: Double) -> (pre: Double, near: Double) {
        let far = max(pre, near)
        return (far, min(pre, near, far - minimumStageGap))
    }

    // MARK: 超速警示
    /// 超過速限多少 km/h 才算超速（預設 0）。
    public var overspeedToleranceKmh: Double = 0
    /// 固定照相超速嗶聲間隔；畫面滑桿每 0.5 秒一格。
    public var overspeedBeepInterval: TimeInterval = AlertSettings.defaultOverspeedBeepInterval {
        didSet { overspeedBeepInterval = Self.clampedOverspeedBeepInterval(overspeedBeepInterval) }
    }
    private let overspeedBeepIntervalRevision = 2
    public static let defaultOverspeedBeepInterval: TimeInterval = 5
    public static let overspeedBeepIntervalRange: ClosedRange<TimeInterval> = 0.5...10

    public static func clampedOverspeedBeepInterval(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return defaultOverspeedBeepInterval }
        return min(overspeedBeepIntervalRange.upperBound, max(overspeedBeepIntervalRange.lowerBound, value))
    }

    public var overspeedBeepIntervalText: String {
        let format = overspeedBeepInterval.rounded() == overspeedBeepInterval ? "%.0f" : "%.1f"
        let value = String(format: format, locale: Locale(identifier: "zh_TW"), overspeedBeepInterval)
        return "每 \(value) 秒"
    }

    // MARK: 方向判斷
    /// 行進方向與照相取締方向的容許夾角。
    public var directionTolerance: Double = 45
    /// 有方向資料時，照相點必須落在前方多少度以內（道路彎曲時需要寬一點）。
    public var aheadToleranceWithHeading: Double = 60
    /// 沒有方向資料時，照相點必須落在前方多少度以內。
    public var aheadToleranceWithoutHeading: Double = 30
    /// 低於這個速度（km/h）時 GPS 的行進方向不可靠，沿用上一次的方向。
    public var minimumSpeedForCourse: Double = 8

    // MARK: 通過判斷與冷卻
    /// 同一個照相點，離開多遠之後才會再次提醒。
    public var rearmDistance: Double = 1_000
    /// 或者經過多久之後才會再次提醒。
    public var rearmInterval: TimeInterval = 600

    // MARK: 區間測速
    /// 安全餘裕：最短合法時間再多加的比例（預設 3%）。
    public var sectionSafetyMargin: Double = 0.03
    /// 區間容許值（km/h，預設值）：倒數與區間內的超速嗶聲都以「速限＋容許值」計算。
    /// 預設 +10（例如北宜公路表定 40 → 以 50 計算），可調 0～+20。
    public var sectionToleranceKmh: Double = 10
    /// 個別區間的容許值（key 為 SpeedSection.groupID），沒有設定的區間使用上面的預設值。
    public var sectionToleranceOverrides: [String: Double] = [:]
    /// 區間內超速嗶聲的獨立間隔；降速再加速也不重設冷卻。
    public var sectionOverspeedBeepInterval: TimeInterval = 15
    /// 區間超速語音的冷卻時間；持續超速不重複念全文。
    public var sectionOverspeedVoiceInterval: TimeInterval = 30
    /// 區間容許值可設定的範圍。
    public static let sectionToleranceRange: ClosedRange<Double> = 0...20
    /// 進入或離開區間時，與起終點的判定距離。
    public var sectionGateRadius: Double = 60
    /// 是否在最後 30 秒、10 秒額外提醒。
    public var sectionFinalCountdown: Bool = true

    // MARK: 其他
    public var voiceEnabled: Bool = true
    public var beepEnabled: Bool = true
    public var liveActivityEnabled: Bool = true
    /// 重要時刻（接近照相點、超速、區間開始與歸零）讓 Live Activity 跳出提醒。
    public var liveActivityAlertsEnabled: Bool = true
    public var mobileHotspotsEnabled: Bool = true
    public var nonSpeedTechEnabled: Bool = true
    public var noiseCamerasEnabled: Bool = true
    public var vehicleMode: VehicleMode = .car

    public init() {}

    public func isEnabled(_ camera: Camera) -> Bool {
        switch camera.type {
        case .mobile: return mobileHotspotsEnabled
        case .noise: return noiseCamerasEnabled
        case .tech: return camera.enforcesSpeed || nonSpeedTechEnabled
        case .fixed, .redLight, .redLightSpeed, .section: return true
        }
    }

    /// 依照相點速限（沒有的話用目前車速）決定預告與近距距離。
    public func thresholds(speedLimit: Int?, currentSpeedKmh: Double) -> (pre: Double, near: Double) {
        let isFastRoad: Bool
        if let limit = speedLimit {
            isFastRoad = limit >= fastRoadSpeedLimit
        } else {
            isFastRoad = currentSpeedKmh >= Double(fastRoadSpeedLimit)
        }
        return isFastRoad ? (fastPreDistance, fastNearDistance) : (generalPreDistance, generalNearDistance)
    }

    /// 某個區間實際使用的容許值（有個別設定就用個別值）。
    public func sectionTolerance(forGroup groupID: String?) -> Double {
        let raw = groupID.flatMap { sectionToleranceOverrides[$0] } ?? sectionToleranceKmh
        return min(Self.sectionToleranceRange.upperBound, max(Self.sectionToleranceRange.lowerBound, raw))
    }

    /// 區間的計算速度（速限＋該區間的容許值）。
    public func sectionEffectiveLimit(_ speedLimit: Int, sectionID: String? = nil) -> Double {
        Double(speedLimit) + sectionTolerance(forGroup: sectionID)
    }

    /// 搜尋附近照相點時使用的半徑（比最大預告距離再大一點）。
    public var searchRadius: Double {
        max(generalPreDistance, fastPreDistance) + 150
    }

    // 讓舊版存檔缺少新欄位時也能解碼（缺的欄位用預設值）。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AlertSettings()
        generalPreDistance = try c.decodeIfPresent(Double.self, forKey: .generalPreDistance) ?? d.generalPreDistance
        generalNearDistance = try c.decodeIfPresent(Double.self, forKey: .generalNearDistance) ?? d.generalNearDistance
        fastPreDistance = try c.decodeIfPresent(Double.self, forKey: .fastPreDistance) ?? d.fastPreDistance
        fastNearDistance = try c.decodeIfPresent(Double.self, forKey: .fastNearDistance) ?? d.fastNearDistance
        (generalPreDistance, generalNearDistance) = Self.orderedStages(pre: generalPreDistance, near: generalNearDistance)
        (fastPreDistance, fastNearDistance) = Self.orderedStages(pre: fastPreDistance, near: fastNearDistance)
        fastRoadSpeedLimit = try c.decodeIfPresent(Int.self, forKey: .fastRoadSpeedLimit) ?? d.fastRoadSpeedLimit
        overspeedToleranceKmh = try c.decodeIfPresent(Double.self, forKey: .overspeedToleranceKmh) ?? d.overspeedToleranceKmh
        do {
            overspeedBeepInterval = Self.clampedOverspeedBeepInterval(
                try c.decodeIfPresent(TimeInterval.self, forKey: .overspeedBeepInterval) ?? d.overspeedBeepInterval)
        } catch DecodingError.typeMismatch {
            let raw = try c.decode(String.self, forKey: .overspeedBeepInterval)
            guard ["NaN", "Infinity", "-Infinity"].contains(raw) else {
                throw DecodingError.dataCorruptedError(forKey: .overspeedBeepInterval, in: c,
                    debugDescription: "嗶聲間隔須為秒數")
            }
            overspeedBeepInterval = d.overspeedBeepInterval
        }
        // 舊版連未調整的預設值也會存成 3；新版靠修訂欄位保留明確選擇的 3 秒。
        if !c.contains(.overspeedBeepIntervalRevision), overspeedBeepInterval == 3 {
            overspeedBeepInterval = d.overspeedBeepInterval
        }
        directionTolerance = try c.decodeIfPresent(Double.self, forKey: .directionTolerance) ?? d.directionTolerance
        aheadToleranceWithHeading = try c.decodeIfPresent(Double.self, forKey: .aheadToleranceWithHeading) ?? d.aheadToleranceWithHeading
        aheadToleranceWithoutHeading = try c.decodeIfPresent(Double.self, forKey: .aheadToleranceWithoutHeading) ?? d.aheadToleranceWithoutHeading
        minimumSpeedForCourse = try c.decodeIfPresent(Double.self, forKey: .minimumSpeedForCourse) ?? d.minimumSpeedForCourse
        rearmDistance = try c.decodeIfPresent(Double.self, forKey: .rearmDistance) ?? d.rearmDistance
        rearmInterval = try c.decodeIfPresent(TimeInterval.self, forKey: .rearmInterval) ?? d.rearmInterval
        sectionSafetyMargin = try c.decodeIfPresent(Double.self, forKey: .sectionSafetyMargin) ?? d.sectionSafetyMargin
        sectionToleranceKmh = try c.decodeIfPresent(Double.self, forKey: .sectionToleranceKmh) ?? d.sectionToleranceKmh
        sectionToleranceOverrides = try c.decodeIfPresent([String: Double].self, forKey: .sectionToleranceOverrides)
            ?? d.sectionToleranceOverrides
        sectionOverspeedBeepInterval = try c.decodeIfPresent(TimeInterval.self, forKey: .sectionOverspeedBeepInterval)
            ?? d.sectionOverspeedBeepInterval
        sectionOverspeedVoiceInterval = try c.decodeIfPresent(TimeInterval.self, forKey: .sectionOverspeedVoiceInterval)
            ?? d.sectionOverspeedVoiceInterval
        sectionGateRadius = try c.decodeIfPresent(Double.self, forKey: .sectionGateRadius) ?? d.sectionGateRadius
        sectionFinalCountdown = try c.decodeIfPresent(Bool.self, forKey: .sectionFinalCountdown) ?? d.sectionFinalCountdown
        voiceEnabled = try c.decodeIfPresent(Bool.self, forKey: .voiceEnabled) ?? d.voiceEnabled
        beepEnabled = try c.decodeIfPresent(Bool.self, forKey: .beepEnabled) ?? d.beepEnabled
        liveActivityEnabled = try c.decodeIfPresent(Bool.self, forKey: .liveActivityEnabled) ?? d.liveActivityEnabled
        liveActivityAlertsEnabled = try c.decodeIfPresent(Bool.self, forKey: .liveActivityAlertsEnabled) ?? d.liveActivityAlertsEnabled
        mobileHotspotsEnabled = try c.decodeIfPresent(Bool.self, forKey: .mobileHotspotsEnabled) ?? d.mobileHotspotsEnabled
        nonSpeedTechEnabled = try c.decodeIfPresent(Bool.self, forKey: .nonSpeedTechEnabled) ?? d.nonSpeedTechEnabled
        noiseCamerasEnabled = try c.decodeIfPresent(Bool.self, forKey: .noiseCamerasEnabled) ?? d.noiseCamerasEnabled
        vehicleMode = try c.decodeIfPresent(VehicleMode.self, forKey: .vehicleMode) ?? d.vehicleMode
    }
}

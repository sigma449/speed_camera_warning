import Foundation

/// 照相類型。
public enum CameraType: String, Codable, CaseIterable, Sendable {
    /// 固定式測速
    case fixed
    /// 闖紅燈照相
    case redLight
    /// 測速兼闖紅燈
    case redLightSpeed
    /// 區間測速的照相點（起點或終點）
    case section
    /// 科技執法（不停讓、違規轉彎等）
    case tech
    /// 流動測速熱點
    case mobile
    /// 聲音照相（不是超速取締）
    case noise

    /// 語音和畫面上使用的中文名稱。
    public var displayName: String {
        switch self {
        case .fixed: return "測速照相"
        case .redLight: return "闖紅燈照相"
        case .redLightSpeed: return "測速及闖紅燈照相"
        case .section: return "區間測速"
        case .tech: return "路口科技執法"
        case .mobile: return "常見移動測速"
        case .noise: return "聲音照相"
        }
    }

    /// 這種照相會不會取締超速（決定要不要做超速警示）。
    public var enforcesSpeed: Bool {
        switch self {
        case .fixed, .redLightSpeed, .section: return true
        case .redLight, .tech, .mobile, .noise: return false
        }
    }
}

/// 照相點在高架還是平面道路（只在兩者可能混淆的地方標示）。
public enum RoadLevel: String, Codable, Sendable {
    case elevated
    case surface
    /// 資料裡出現 App 不認得的值（新版資料）時使用，畫面和語音都不標示。
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RoadLevel(rawValue: raw) ?? .unknown
    }

    /// 「高架」「平面」；unknown 回傳 nil。
    public var displayName: String? {
        switch self {
        case .elevated: return "高架"
        case .surface: return "平面"
        case .unknown: return nil
        }
    }
}

/// 一個測速照相點。
public struct Camera: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var type: CameraType
    public var lat: Double
    public var lon: Double
    /// 取締的行車方向（車輛行進的方位角）。nil 表示資料沒有方向或雙向。
    public var heading: Double?
    /// 雙向照相的道路軸向（0..<180）：0 = 南北、45 = 東北–西南、90 = 東西、135 = 西北–東南。
    /// 有 heading 時不使用。
    public var axis: Double?
    /// 速限（km/h）。
    public var speedLimit: Int?
    public var address: String
    public var city: String?
    public var district: String?
    /// 高架或平面。App 分不出使用者在哪一層，所以提醒時念出來讓駕駛判斷。
    public var level: RoadLevel?
    /// 已人工核實的區間關聯（例如中仁隧道的相機離起終點直線超過 300 m）。
    public var sectionGroupID: String?
    /// 保留來源的取締項目與適用條件，不把有速限欄的科技執法一律當成測速。
    public var enforcementItems: String?
    public var conditions: String?
    public var source: String?
    public var sourceID: String?
    public var sourceURL: String?
    public var positionMethod: String?

    public init(id: String, type: CameraType, lat: Double, lon: Double,
                heading: Double? = nil, speedLimit: Int? = nil,
                address: String = "", city: String? = nil, district: String? = nil,
                axis: Double? = nil, level: RoadLevel? = nil, sectionGroupID: String? = nil,
                enforcementItems: String? = nil, conditions: String? = nil,
                source: String? = nil, sourceID: String? = nil, sourceURL: String? = nil,
                positionMethod: String? = nil) {
        self.id = id
        self.type = type
        self.lat = lat
        self.lon = lon
        self.heading = heading
        self.axis = axis
        self.speedLimit = speedLimit
        self.address = address
        self.city = city
        self.district = district
        self.level = level
        self.sectionGroupID = sectionGroupID
        self.enforcementItems = enforcementItems
        self.conditions = conditions
        self.source = source
        self.sourceID = sourceID
        self.sourceURL = sourceURL
        self.positionMethod = positionMethod
    }

    public var point: GeoPoint { GeoPoint(lat: lat, lon: lon) }

    /// 「高架」「平面」標籤；沒有標示時為 nil。
    public var levelName: String? { level?.displayName }

    /// 含高架／平面的類型名稱，例如「高架測速照相」。語音、橫幅、Live Activity 共用。
    public var displayTypeName: String {
        (levelName ?? "") + type.displayName
    }

    public var enforcesSpeed: Bool {
        guard type != .mobile && type != .noise else { return false }
        if let items = enforcementItems {
            return items.contains("超速") || items.contains("測速")
        }
        return type.enforcesSpeed
    }

    /// 闖紅燈沿用兩段提醒；科技須明列「闖紅燈」，不由泛稱號誌違規推定。
    public var usesTwoStageAlert: Bool {
        enforcesSpeed || type == .redLight
            || (type == .tech && enforcementItemList.contains { $0.contains("闖紅燈") })
    }

    private var enforcementItemList: [String] {
        (enforcementItems ?? "").components(separatedBy: CharacterSet(charactersIn: "、，,；;／/\n\r"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func isParkingItem(_ item: String) -> Bool {
        let text = item.components(separatedBy: .whitespacesAndNewlines).joined()
        let pattern = #"^(?:(?:違規|不依規定|未依規定)?(?:臨時)?停車|(?:違規)?臨停|違停|(?:違規)?併排(?:停車|臨時停車|臨停)|(?:紅|黃|紅黃)線(?:違規)?(?:停車|臨時停車|臨停|違停)|(?:禁止|禁)(?:臨時)?停車)(?:取締|偵測)?$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    public var isParkingOnlyTechnology: Bool {
        let items = enforcementItemList
        return type == .tech && !items.isEmpty && items.allSatisfy(Self.isParkingItem)
    }

    /// 保留來源原文供詳細資訊使用；提醒清單穩定地將停車項目排到最後。
    public var prioritizedEnforcementItems: String? {
        guard type == .tech else { return enforcementItems }
        let items = enforcementItemList
        guard !items.isEmpty else { return enforcementItems }
        return (items.filter { !Self.isParkingItem($0) } + items.filter(Self.isParkingItem)).joined(separator: "、")
    }

    /// 語音念的類型。科技執法只念「科技執法」（2026-11-22 使用者：連取締項目一起念太長），項目留在畫面與詳情。
    public var alertDescription: String {
        guard type == .tech else { return displayTypeName }
        return (levelName ?? "") + "科技執法"
    }

    public var reminderDetail: String? {
        if type == .mobile { return "公告熱點・非即時執法" }
        guard let items = prioritizedEnforcementItems, !items.isEmpty else { return nil }
        return "取締：\(items)"
    }

    public var enforcementDetail: String? {
        if type == .mobile { return "公告熱點・非即時執法" }
        guard let items = enforcementItems, !items.isEmpty else { return nil }
        return "取締：\(items)"
    }

    /// 橫幅放得下的字數（約略值，中英數混合）。
    private static let shortAddressLimit = 18

    /// 橫幅用的短地址（開車時瞄一眼用，詳細資訊卡仍顯示完整地址）。
    /// 放得下就用原文；太長才拿掉括號裡的補充說明，多段的只留第一段。
    /// 括號可能在中間（例如「員林市(埔心鄉)中山路1段」），所以是拿掉括號，不是切在括號前面。
    public var shortAddress: String {
        if positionMethod == "user", source == "自行新增",
           address == String(format: "自行新增（%.5f, %.5f）", lat, lon) {
            return "所選位置"
        }
        guard address.count > Self.shortAddressLimit else { return address }
        var result = ""
        var depth = 0
        for character in address {
            switch character {
            case "(", "（": depth += 1
            case ")", "）": depth = max(0, depth - 1)
            default:
                if depth == 0 { result.append(character) }
            }
        }
        if let i = result.firstIndex(where: { $0 == ";" || $0 == "；" }) {
            result = String(result[..<i])
        }
        // 「/」可能只是路口（國軒路/鵬程東二路口），前面夠長才當成分段
        if let i = result.firstIndex(where: { $0 == "/" || $0 == "／" }),
           result.distance(from: result.startIndex, to: i) >= 8 {
            result = String(result[..<i])
        }
        let trimmed = result.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? address : trimmed
    }
}

/// 一段區間測速。
public struct SpeedSection: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var start: GeoPoint
    public var end: GeoPoint
    /// 區間長度（公尺）。
    public var lengthMeters: Double
    /// 區間速限（km/h）。
    public var speedLimit: Int
    /// 長度是不是估算值（沒有官方長度時為 true）。
    public var lengthEstimated: Bool
    /// 起點附近的道路方向（由里程牌資料計算）。山路彎曲時比起終點直線方向準確。
    public var startHeading: Double?
    /// 沿路的座標（起點 → 終點，由里程牌資料產生），地圖上順著路形畫區間用。沒有時畫直線。
    public var path: [GeoPoint]?

    public init(id: String, name: String, start: GeoPoint, end: GeoPoint,
                lengthMeters: Double, speedLimit: Int, lengthEstimated: Bool = false,
                startHeading: Double? = nil, path: [GeoPoint]? = nil) {
        self.id = id
        self.name = name
        self.start = start
        self.end = end
        self.lengthMeters = lengthMeters
        self.speedLimit = speedLimit
        self.lengthEstimated = lengthEstimated
        self.startHeading = startHeading
        self.path = path
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, start, end, lengthMeters, speedLimit, lengthEstimated, startHeading, path
    }

    /// JSON 裡的 path 是 [[緯度, 經度], ...]，比 {"lat":…,"lon":…} 小很多。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        start = try c.decode(GeoPoint.self, forKey: .start)
        end = try c.decode(GeoPoint.self, forKey: .end)
        lengthMeters = try c.decode(Double.self, forKey: .lengthMeters)
        speedLimit = try c.decode(Int.self, forKey: .speedLimit)
        lengthEstimated = try c.decodeIfPresent(Bool.self, forKey: .lengthEstimated) ?? false
        startHeading = try c.decodeIfPresent(Double.self, forKey: .startHeading)
        let raw = (try? c.decodeIfPresent([[Double]].self, forKey: .path)) ?? nil
        let points = raw?.compactMap { $0.count >= 2 ? GeoPoint(lat: $0[0], lon: $0[1]) : nil }
        path = (points?.count ?? 0) >= 2 ? points : nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(lengthMeters, forKey: .lengthMeters)
        try c.encode(speedLimit, forKey: .speedLimit)
        try c.encode(lengthEstimated, forKey: .lengthEstimated)
        try c.encodeIfPresent(startHeading, forKey: .startHeading)
        try c.encodeIfPresent(path?.map { [$0.lat, $0.lon] }, forKey: .path)
    }

    /// 地圖上要畫的線：有沿路座標就用它，否則畫起終點直線。
    public var displayPath: [GeoPoint] {
        if let path, path.count >= 2 { return path }
        return [start, end]
    }

    /// 起點往終點的直線方位角。
    public var heading: Double { GeoMath.bearing(from: start, to: end) }

    /// 判斷是否同方向進入區間時使用的方向：有起點道路方向就用它，否則用起終點直線方向。
    public var entryHeading: Double { startHeading ?? heading }

    /// 從路形末端往回 40 公尺的內插點看向終點門架；沒有路形時用起終點直線方位。
    public var exitHeading: Double {
        guard let path, path.count >= 2 else { return heading }
        let before = RoadSnapping.point(along: Array(path.reversed()), at: 40)
        return GeoMath.bearing(from: before, to: end)
    }

    /// 同一段區間的兩個方向（id 結尾 -f／-r）共用的群組 ID，用於個別容許值設定。
    public var groupID: String {
        if id.hasSuffix("-f") || id.hasSuffix("-r") {
            return String(id.dropLast(2))
        }
        return id
    }

    /// 群組顯示名稱：去掉結尾的方向說明（例如「（往宜蘭）」）。
    public var displayGroupName: String {
        guard name.hasSuffix("）"), let open = name.range(of: "（往", options: .backwards) else { return name }
        return String(name[..<open.lowerBound])
    }

    /// 橫幅用的短名稱：去掉開頭的縣市區（例如「新北市中和區 台64線 1.6K–5.4K」→「台64線 1.6K–5.4K」）。
    public var shortName: String {
        let parts = displayGroupName.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let last = parts[0].last, "縣市區鄉鎮".contains(last) else { return displayGroupName }
        return parts[1]
    }

    /// 以速限行駛完整區間所需的最短秒數（不含安全餘裕）。
    public var minimumSeconds: Double {
        minimumSeconds(atKmh: Double(speedLimit))
    }

    /// 以指定時速（例如速限＋容許值）行駛完整區間所需的最短秒數。
    public func minimumSeconds(atKmh kmh: Double) -> Double {
        guard kmh > 0 else { return 0 }
        return lengthMeters / SpeedUnit.mps(fromKmh: kmh)
    }
}

/// App 內建的資料庫檔案（cameras.json）。
public struct CameraDatabase: Codable, Sendable {
    public var version: String
    public var generatedAt: String
    /// 資料來源與授權標示。
    public var sources: [String]
    public var cameras: [Camera]
    public var sections: [SpeedSection]

    public init(version: String, generatedAt: String, sources: [String],
                cameras: [Camera], sections: [SpeedSection]) {
        self.version = version
        self.generatedAt = generatedAt
        self.sources = sources
        self.cameras = cameras
        self.sections = sections
    }

    public static func decode(from data: Data) throws -> CameraDatabase {
        try JSONDecoder().decode(CameraDatabase.self, from: data)
    }

    public static let empty = CameraDatabase(version: "empty", generatedAt: "",
                                             sources: [], cameras: [], sections: [])
}

/// 車種模式。機車分兩種，規劃路線的方式不同（見 `RouteRules`）。
public enum VehicleMode: String, Codable, CaseIterable, Sendable {
    case car
    /// 紅黃牌：避開國道和收費道路，可以走快速道路和市區高架。
    case motorcycleRedYellow
    /// 白牌：只走平面道路。
    case motorcycleWhite

    public var displayName: String {
        switch self {
        case .car: return "汽車"
        case .motorcycleRedYellow: return "紅黃牌機車"
        case .motorcycleWhite: return "白牌機車"
        }
    }

    /// 放不下完整名稱時用（Live Activity 的小字、地圖上的按鈕）。
    public var shortName: String {
        switch self {
        case .car: return "汽車"
        case .motorcycleRedYellow: return "紅黃牌"
        case .motorcycleWhite: return "白牌"
        }
    }

    public var isMotorcycle: Bool { self != .car }

    /// 這個車種規劃路線的方式；汽車沒有限制，不需要說明。
    public var routeNote: String? {
        switch self {
        case .car: return nil
        case .motorcycleRedYellow: return "避開國道"
        case .motorcycleWhite: return "只走平面道路"
        }
    }

    /// 車種名稱加上規劃路線的方式，例如「白牌機車：只走平面道路」。
    public var routeTitle: String {
        routeNote.map { "\(displayName)：\($0)" } ?? displayName
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        // 舊版只有一種機車模式（"motorcycle"），規劃的路線只走平面道路，所以對應到白牌。
        self = raw == "motorcycle" ? .motorcycleWhite : (VehicleMode(rawValue: raw) ?? .car)
    }
}

/// 一筆定位資料（由 App 從 CLLocation 轉換而來）。
public struct VehicleFix: Sendable, Equatable {
    public var point: GeoPoint
    /// 速度（m/s），負值表示無效。
    public var speedMps: Double
    /// 行進方位角，nil 表示無效。
    public var course: Double?
    /// 水平精度（公尺）。
    public var horizontalAccuracy: Double
    public var timestamp: Date

    public init(point: GeoPoint, speedMps: Double, course: Double?,
                horizontalAccuracy: Double = 5, timestamp: Date) {
        self.point = point
        self.speedMps = speedMps
        self.course = course
        self.horizontalAccuracy = horizontalAccuracy
        self.timestamp = timestamp
    }

    public var speedKmh: Double { max(0, SpeedUnit.kmh(fromMps: speedMps)) }

    /// 可以拿來判斷照相點和區間的最大誤差（公尺）。
    public static let maximumReliableAccuracy: Double = 100

    /// 是不是 GPS 等級的定位。隧道裡 iOS 可能改給基地台定位：誤差幾百公尺，也沒有車速和方向。
    /// 這種定位要當作沒有定位，否則「多久沒有定位」一直歸零，推算不會開始，車速也會變成 0。
    public var isReliable: Bool {
        speedMps >= 0 && horizontalAccuracy > 0 && horizontalAccuracy <= Self.maximumReliableAccuracy
    }
}

import Foundation

/// 行車紀錄裡 App 自己的資源用量（每 10 秒一列 `perf`），用來在實機上看耗電與發熱，模擬器量不準。
public struct ResourceSample: Equatable, Sendable {
    /// 上一列到這一列之間 App 用掉的 CPU，以一個核心為 100%（多核心可超過 100）。第一列沒有。
    public var cpuPercent: Double?
    /// 系統算給 App 的記憶體（phys_footprint，MB），和設定裡看到的、被系統強制結束的依據相同。
    public var footprintMB: Double?
    /// 距離被系統因記憶體不足結束還剩多少（MB）；系統不提供時沒有。
    public var availableMB: Double?
    /// `nominal`／`fair`／`serious`／`critical`。
    public var thermal: String
    public var lowPower: Bool
    /// 0～1；系統只給到 5% 一格，讀不到時沒有。
    public var batteryLevel: Double?
    public var charging: Bool?
    /// 螢幕亮度 0～1，背景時沒有。
    public var brightness: Double?
    /// `map`／`speed`（測速頁）／`background`（App 不在前景，含鎖定畫面）。
    public var screen: String
    public var navigating: Bool
    /// 地圖跟隨方式（`headingUp`／`northUp`／`headingUp3D`），不知道時留空。
    public var followMode: String?

    public init(cpuPercent: Double?, footprintMB: Double?, availableMB: Double?, thermal: String, lowPower: Bool,
                batteryLevel: Double?, charging: Bool?, brightness: Double?, screen: String, navigating: Bool,
                followMode: String?) {
        self.cpuPercent = cpuPercent
        self.footprintMB = footprintMB
        self.availableMB = availableMB
        self.thermal = thermal
        self.lowPower = lowPower
        self.batteryLevel = batteryLevel
        self.charging = charging
        self.brightness = brightness
        self.screen = screen
        self.navigating = navigating
        self.followMode = followMode
    }
}

/// 由累計 CPU 秒數換算兩次讀取之間的 CPU 百分比。
public struct CPUUsageMeter: Sendable {
    private var last: (cpuSeconds: Double, uptime: Double)?

    public init() {}

    /// `cpuSeconds`：程序累計的 user＋system 秒數；`uptime`：開機後秒數（不受改時間影響）。
    /// 第一次、間隔太短或數字不合理時回傳 nil；不合理的讀數不會蓋掉上一次的基準。
    public mutating func percent(cpuSeconds: Double, uptime: Double) -> Double? {
        guard cpuSeconds.isFinite, uptime.isFinite, cpuSeconds >= 0 else { return nil }
        guard let last else {
            self.last = (cpuSeconds, uptime)
            return nil
        }
        let elapsed = uptime - last.uptime
        let used = cpuSeconds - last.cpuSeconds
        guard elapsed >= 0.5, used >= 0 else {
            // 時間倒退或累計值變小（不該發生）：重新起算，不輸出。
            if elapsed < 0 || used < 0 { self.last = (cpuSeconds, uptime) }
            return nil
        }
        self.last = (cpuSeconds, uptime)
        return used / elapsed * 100
    }
}

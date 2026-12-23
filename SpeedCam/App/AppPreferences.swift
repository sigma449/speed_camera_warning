import Foundation
import UIKit

/// App 層級的偏好設定。跟提醒邏輯無關，所以不放在 SpeedCamCore 的 AlertSettings。
enum AppPreferences {
    /// 開啟 App 時自動開始巡航（測速偵測）。SettingsView 用同一個 key 的 @AppStorage。
    static let autoStartCruiseKey = "autoStartCruise"
    static let bannerCombineStyleKey = "bannerCombineStyle"
    static let mapBaseStyleKey = "mapBaseStyle"
    static let rideRouteColorsKey = "rideRouteColors"
    static let speedMotionStyleKey = "speedMotionStyle"
    static let tripLogEnabledKey = "tripLogEnabled"

    static var autoStartCruise: Bool {
        // bool(forKey:) 也接受啟動參數「-autoStartCruise NO」（CI 截圖用）
        UserDefaults.standard.object(forKey: autoStartCruiseKey) == nil ? true : UserDefaults.standard.bool(forKey: autoStartCruiseKey)
    }
}

/// 路線記錄地圖上的路線顏色（2026-12-22 使用者：做兩種給使用者選，預設分色）。
enum RideRouteColors: String, CaseIterable, Identifiable {
    /// 一般道路藍、國道深灰藍、快速道路與高架淺青綠（設計圖方案 D）。
    case byRoadType
    /// 整條藍色，跟 2026-12-22 之前一樣；快速道路・高架只看清單和編號。
    case singleBlue

    static let defaultValue = RideRouteColors.byRoadType

    var id: String { rawValue }

    var title: String {
        switch self {
        case .byRoadType: return "依道路種類分色"
        case .singleBlue: return "整條藍色"
        }
    }
}

/// 地圖標示與搜尋結果使用的語言。
///
/// MapKit 沒有單獨指定語言的 API，地圖上的地名和搜尋結果都跟著 App 的語言走。
/// 這裡用的是 iOS「個別 App 語言」同一個機制：寫入 App 自己的 `AppleLanguages`，
/// 重新開啟 App 後生效。App 內的文字是寫死的中文，不受影響。
enum MapLanguage: String, CaseIterable, Identifiable {
    case system
    case traditionalChinese = "zh-Hant-TW"
    case english = "en"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟隨 iPhone 設定"
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        }
    }

    /// 設定頁按鈕上的短名稱。
    var shortName: String {
        switch self {
        case .traditionalChinese: return "中文"
        case .english: return "English"
        case .system: return "跟隨 iPhone"
        }
    }

    /// 地區設定：地址的格式（例如「中正區」還是「Zhongzheng District」）跟著地區走，不是跟著語言。
    private var localeIdentifier: String? {
        switch self {
        case .traditionalChinese: return "zh_TW"
        case .english: return "en_TW"
        case .system: return nil
        }
    }

    private static let appleLanguagesKey = "AppleLanguages"
    private static let appleLocaleKey = "AppleLocale"

    /// App 啟動時的選擇（用來判斷改了之後是不是還沒重新開啟）。AppModel 啟動時會先讀一次。
    static let atLaunch: MapLanguage = selected

    /// 目前儲存的選擇。直接讀 App 自己的設定檔，所以在 iPhone「設定 → App → 語言」改的也讀得到。
    static var selected: MapLanguage {
        guard let id = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: id)?[appleLanguagesKey] as? [String],
              let first = languages.first else {
            return .system
        }
        if first.hasPrefix("zh") { return .traditionalChinese }
        if first.hasPrefix("en") { return .english }
        return .system
    }

    static func select(_ language: MapLanguage) {
        let defaults = UserDefaults.standard
        if language == .system {
            defaults.removeObject(forKey: appleLanguagesKey)
            defaults.removeObject(forKey: appleLocaleKey)
        } else {
            defaults.set([language.rawValue], forKey: appleLanguagesKey)
            defaults.set(language.localeIdentifier, forKey: appleLocaleKey)
        }
    }

    /// 這次執行實際使用的語言（改了設定要重新開啟 App 才會變）。
    static var active: String {
        Locale.preferredLanguages.first ?? "—"
    }
}

/// iOS 不允許 App 自己重新啟動。這裡讓 App 先回到主畫面再結束，使用者再點一次圖示就會用新的設定開啟。
enum AppRelauncher {
    @MainActor
    static func closeToHomeScreen() {
        UIControl().sendAction(#selector(URLSessionTask.suspend), to: UIApplication.shared, for: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            exit(0)
        }
    }
}

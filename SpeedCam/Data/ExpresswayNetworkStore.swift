import Foundation
import OSLog
import SpeedCamCore

/// App 內建的快速道路・高架路網（Resources/expressway_network.json，約 2.9 MB）。
/// 只在路線記錄要判斷時讀，用完就釋放，不常駐記憶體。
enum ExpresswayNetworkStore {
    /// 設定頁顯示的出處，內容和 data-pipeline 的 `ATTRIBUTION` 一樣。
    static let attribution = "快速道路與匝道路網：© OpenStreetMap 貢獻者（ODbL，openstreetmap.org/copyright）"

    struct Unavailable: LocalizedError {
        var errorDescription: String? { "App 內建的快速道路資料讀不到" }
    }

    /// 同步讀檔，呼叫端要在背景執行緒。
    static func load() throws -> ExpresswayNetwork {
        guard let url = Bundle.main.url(forResource: "expressway_network", withExtension: "json") else {
            Logger(subsystem: "tw.speedcammap.app", category: "rides").error("找不到 expressway_network.json")
            throw Unavailable()
        }
        do {
            return try ExpresswayNetwork.decode(from: Data(contentsOf: url))
        } catch {
            Logger(subsystem: "tw.speedcammap.app", category: "rides")
                .error("expressway_network.json 讀取失敗：\(String(describing: error), privacy: .public)")
            throw Unavailable()
        }
    }
}

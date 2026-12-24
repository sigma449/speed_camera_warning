import os
import SwiftUI

/// 只用來接「App 即將結束」：SwiftUI 的 scenePhase 不會通知這件事。
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    weak var model: AppModel?

    func applicationWillTerminate(_ application: UIApplication) {
        model?.prepareForTermination()
    }
}

@main
struct SpeedCamApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.showGallery, ProcessInfo.processInfo.arguments.contains("-galleryUserCameras") {
                    UserCameraGalleryView()
                } else if model.showGallery, ProcessInfo.processInfo.arguments.contains("-galleryBeepInterval") {
                    BeepSettingsGalleryView()
                } else if model.showGallery, ProcessInfo.processInfo.arguments.contains("-gallerySavedPlaces") {
                    SavedPlacesGalleryView()
                } else if model.showGallery, ProcessInfo.processInfo.arguments.contains("-galleryTripLog") {
                    TripLogGalleryView()
                } else if model.showGallery, ProcessInfo.processInfo.arguments.contains("-galleryRide") {
                    RideGalleryView()
                } else if model.showGallery, let scenario = galleryArgument("-gallerySpeedPage") {
                    SpeedPageGalleryView(scenario: scenario)
                } else if model.showGallery, let scenario = galleryArgument("-galleryControls") {
                    BottomControlsGalleryView(scenario: scenario)
                } else if model.showGallery, #available(iOS 17, *) {
                    GalleryRoot()
                } else {
                    RootView()
                }
            }
            .environmentObject(model)
            .onAppear {
                appDelegate.model = model
                model.onAppear()
                #if targetEnvironment(simulator)
                markFirstScreen()
                #endif
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { model.sceneBecameActive() }
                if phase == .background { model.sceneEnteredBackground() }
            }
            .preferredColorScheme(.dark)
        }
    }

    /// 啟動參數後面的情境名稱；沒有這個參數回 nil。
    private func galleryArgument(_ flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag) else { return nil }
        return arguments.dropFirst(index + 1).first ?? ""
    }

    #if targetEnvironment(simulator)
    /// CI 截圖用：第一個畫面送出後，把程序編號寫到環境變數指定的檔案，腳本才知道 App 已經有畫面。
    /// 模擬器剛開機時很忙，App 可能十幾秒還沒開始執行，只等固定秒數會拍到全白或主畫面。實機不編譯這段。
    private func markFirstScreen() {
        guard let path = ProcessInfo.processInfo.environment["SPEEDCAM_FIRST_SCREEN"],
              !FileManager.default.fileExists(atPath: path) else { return }
        // onAppear 時畫面還沒送出；排到這一輪之後才寫。
        DispatchQueue.main.async {
            do {
                try "\(ProcessInfo.processInfo.processIdentifier)".write(toFile: path, atomically: true, encoding: .utf8)
            } catch {
                Logger(subsystem: "tw.speedcammap.app", category: "launch")
                    .error("無法寫入第一個畫面的記號：\(error.localizedDescription, privacy: .public)")
            }
        }
    }
    #endif
}

/// CI 截圖用的預覽頁。
@available(iOS 17, *)
private struct GalleryRoot: View {
    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("-galleryStale") {
            StaleActivityGalleryView()
        } else if ProcessInfo.processInfo.arguments.contains("-galleryPlaces") {
            MapPlaceGalleryView()
        } else if ProcessInfo.processInfo.arguments.contains("-galleryBanners") {
            BannerGalleryView()
        } else if ProcessInfo.processInfo.arguments.contains("-galleryLock") {
            LockScreenGalleryView()
        } else {
            ActivityGalleryView()
        }
    }
}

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

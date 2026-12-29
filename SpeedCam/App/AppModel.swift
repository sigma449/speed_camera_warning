import AVFoundation
import Combine
import CoreLocation
import Foundation
import MapKit
import os
import SpeedCamCore
import UIKit

/// App 的中心狀態：串起定位 → 測速提醒引擎 → 區間測速 → 導航 → 語音 → Live Activity。
/// 用 ObservableObject 而不是 @Observable：App 最低支援 iOS 15，@Observable 要 iOS 17。
@MainActor
final class AppModel: ObservableObject {

    // MARK: 對外狀態（畫面會觀察這些值）

    @Published private(set) var database: CameraDatabase = .empty
    @Published private(set) var index = SpatialIndex(cameras: [])
    /// 使用者設定。透過計算屬性包裝，寫入時自動存檔並套用到各元件。
    @Published private var storedSettings: AlertSettings
    var settings: AlertSettings {
        get { storedSettings }
        set {
            let old = storedSettings
            storedSettings = newValue
            settingsChanged(from: old)
        }
    }

    @Published private(set) var isCruising = false
    /// 目前是不是白天：地圖樣式「自動」用來決定深淺。
    @Published private(set) var isDaylight = true
    @Published private(set) var tripLogEnabled = false
    let tripRecorder = TripRecorder()
    private let barometer = BarometerRecorder()
    private let motion = MotionRecorder()
    private let resources = ResourceRecorder()
    /// 目前是不是在測速頁（RootView 告知；只給行車紀錄用，不發布、不重畫）。
    private var speedPageVisible = false
    private var tripLogStartsOnNextRecord = false
    let rideRecorder = RideRecorder()
    /// 使用者按「記錄」的時間；nil 表示沒有在記錄路線。
    /// 記錄中才讀氣壓計；結束、刪除、寫檔失敗都在這裡一起停。
    @Published private(set) var rideStart: Date? {
        didSet {
            guard (oldValue == nil) != (rideStart == nil) else { return }
            if rideStart == nil { barometer.stopRide() } else { barometer.startRide() }
            updateMotionRecording()
        }
    }
    /// 剛結束的一趟，主畫面跳出摘要。
    @Published var finishedRide: RideEntry?
    @Published private(set) var lastFix: VehicleFix?
    @Published private(set) var cameraTarget: CameraTarget?
    @Published private(set) var sectionStatus: SectionStatus?
    /// 正在接近、還沒進入的區間。
    @Published private(set) var sectionApproach: SectionApproach?
    @Published private(set) var routeProgress: RouteProgress? {
        didSet { updateTraveledRoute() }
    }
    @Published private(set) var route: MKRoute?
    /// 導航中已經走過的路線，地圖畫成灰色蓋在藍線上（2026-12-07 使用者要求）。
    @Published private(set) var traveledRoute: MKPolyline?
    private var traveledDistance = 0.0
    private weak var traveledRouteSource: MKRoute?
    @Published private(set) var destinationName: String?
    @Published private(set) var destinationCoordinate: CLLocationCoordinate2D?
    @Published private(set) var isCalculatingRoute = false
    /// 開始導航前的預覽（先看地點，再看路線，最後開始導航）。
    @Published private(set) var preview: NavigationPreview?
    @Published private(set) var authorizationDenied = false
    @Published private(set) var recentDestinations: [RecentDestination] = []
    @Published private(set) var savedPlaces = SavedPlaces()
    @Published private(set) var savedPlacesWarning: String?
    private var savedPlacesPersist = true
    private var savedPlacesEdited = false
    @Published var statusMessage: String?
    @Published private var mapPlaceSelection = MapPlaceSelection()
    @Published private(set) var userCameraEdits = UserCameraEdits()
    @Published private(set) var userCameraEditsWarning: String?
    @Published private(set) var quickCameraCapture = QuickCameraCapture()
    private(set) var originalCameras: [Camera] = []

    var canQuickCaptureCamera: Bool {
        (isCruising || route != nil) && preview == nil && selectedMapPlace == nil
            && mapAppearance.comparison == nil && QuickCameraCapture.hasCurrentFix(lastFix, at: Date())
    }

    var quickCameraConfirmation: Camera? {
        guard let id = quickCameraCapture.confirmationID else { return nil }
        return userCameraEdits.added.first { $0.id == id }
    }

    var selectedMapPlace: MapPlaceSelection.Place? { mapPlaceSelection.place }
    var canSelectMapPlace: Bool { mapAppearance.comparison == nil && mapPlaceMode == .browsing }
    private var mapPlaceMode: MapPlaceSelection.Mode {
        if preview != nil { return .previewing }
        return route != nil ? .navigating : .browsing
    }

    /// 展示模式：用假資料與假軌跡跑一遍（CI 截圖、沒有真實資料時使用）。
    let demoMode: Bool
    /// 顯示 Live Activity 預覽頁（CI 截圖用）。
    let showGallery: Bool
    /// 啟動時直接打開搜尋並輸入這段文字（CI 截圖用：`-search 台北車站`）。
    let initialSearchQuery: String?
    /// 啟動時地圖顯示的範圍（CI 截圖用：`-mapCenter 24.905,121.695 -mapSpan 0.16`）。
    let initialMapRegion: MKCoordinateRegion?
    /// 啟動後直接打開設定頁（CI 截圖用：`-settings`）。
    let initialShowSettings: Bool
    /// 搜尋壓力測試：打開搜尋，反覆輸入、刪除這段文字（CI 用來重現打字時閃退：`-typeSearch 台北車站`）。
    let searchTypingTest: String?
    /// 啟動後直接預覽到這個地點的導航（CI 截圖用：`-previewTo 25.0478,121.5170,台北車站`）。
    let initialPreviewTarget: (coordinate: CLLocationCoordinate2D, name: String)?
    let initialSelectedPlace: (coordinate: CLLocationCoordinate2D, name: String)?
    let mapAppearance: MapAppearance

    var vehicleMode: VehicleMode {
        get { settings.vehicleMode }
        set { settings.vehicleMode = newValue }
    }

    /// 隧道裡 iOS 可能給沒有車速的基地台定位（車速 -1）：畫面沿用最後一筆可靠定位的車速，不顯示 0。
    var currentSpeedKmh: Int {
        let fix = lastFix?.isReliable == true ? lastFix : lastReliableFix
        return Int((fix?.speedKmh ?? 0).rounded())
    }

    /// 目前畫面要顯示的速限：區間中用區間速限，否則用前方照相點的速限。
    var displayedSpeedLimit: Int? {
        if let s = sectionStatus { return s.section.speedLimit }
        if let camera = cameraTarget?.camera, camera.enforcesSpeed { return camera.speedLimit }
        return sectionApproach?.section.speedLimit
    }

    /// 上方橫幅要顯示的照相點：預告過的照相點優先，其次是接近中的區間。
    var bannerTarget: CameraTarget? {
        if let target = cameraTarget, target.phase >= .pre { return target }
        return sectionApproach?.asCameraTarget
    }

    /// Live Activity 目前的狀態（設定頁顯示，實機看不到時才知道原因）。
    var liveActivityStatusText: String { activity.statusText }

    var isOverspeed: Bool {
        if cameraTarget?.isOverspeed == true { return true }
        return sectionStatus?.isOverspeed == true
    }

    // MARK: 內部元件

    private let location = LocationProvider()
    private let announcer = VoiceAnnouncer()
    private let activity = LiveActivityFactory.make()
    private let navigation = NavigationController()
    private let placeGeocoder = CLGeocoder()
    private var placeLookupTask: Task<Void, Never>?
    private let quickCameraGeocoder = CLGeocoder()
    private var quickCameraLookupTask: Task<Void, Never>?
    private let pathSnapper = SectionPathSnapper()
    private var alertEngine: CameraAlertEngine
    private var sectionTracker: SectionSpeedTracker
    private var demoTask: Task<Void, Never>?
    private var didAppear = false
    /// 背景被系統叫起時延後的自動巡航，畫面進到前景才開始（見 onAppear）。
    private var autoStartPending = false
    /// 巡航中每秒執行：沒有定位時讓區間倒數繼續跑，Live Activity 沒開始成功時再試一次。
    private var tickTask: Task<Void, Never>?
    private var lastActivityAttempt = Date.distantPast
    private var rerouteTask: Task<Void, Never>?
    private var reroutePlanning = RoutePlanningState()
    private var navigationVehicleMode: VehicleMode?
    private var lastRerouteAttempt = Date.distantPast
    private var lastRerouteAnnouncement = Date.distantPast
    private var audioRouteObserver: NSObjectProtocol?
    private var isInCar = false
    private var userCameraEditsFile: UserCameraEditsFile?
    private var userCameraEditsWriteError: String?
    private var lastHeadingFix: VehicleFix?
    /// 最後一筆可靠定位（畫面車速、重新規劃後立即對齊路線用）。
    private var lastReliableFix: VehicleFix?
    /// 快速記點補路名：依序反查，新的一筆不能取消前一筆。
    private var quickCameraLookupQueue: [Camera] = []

    private static let settingsKey = "alertSettings.v2"
    private static let legacySettingsKey = "alertSettings.v1"

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        demoMode = arguments.contains("-demo")
        showGallery = arguments.contains("-gallery")
        if let i = arguments.firstIndex(of: "-search"), i + 1 < arguments.count {
            initialSearchQuery = arguments[i + 1]
        } else {
            initialSearchQuery = nil
        }
        initialMapRegion = Self.parseMapRegion(arguments)
        initialPreviewTarget = Self.parsePlaceTarget(arguments, flag: "-previewTo", defaultName: "目的地")
        initialSelectedPlace = Self.parsePlaceTarget(arguments, flag: "-selectPlace", defaultName: "所選位置")
        mapAppearance = MapAppearance(arguments: arguments)
        initialShowSettings = arguments.contains("-settings")
        if let i = arguments.firstIndex(of: "-typeSearch"), i + 1 < arguments.count {
            searchTypingTest = arguments[i + 1]
        } else {
            searchTypingTest = nil
        }
        _ = MapLanguage.atLaunch   // 記下啟動時的語言設定
        Logger(subsystem: "tw.speedcammap.app", category: "launch")
            .notice("arguments: \(arguments.dropFirst().joined(separator: " "), privacy: .public); languages: \(Locale.preferredLanguages.joined(separator: ","), privacy: .public)")
        var loaded = showGallery ? AlertSettings() : Self.loadSettings()
        if let i = arguments.firstIndex(of: "-vehicleMode"), i + 1 < arguments.count,
           let mode = VehicleMode(rawValue: arguments[i + 1]) {
            loaded.vehicleMode = mode
        }
        storedSettings = loaded
        alertEngine = CameraAlertEngine(index: SpatialIndex(cameras: []), settings: loaded)
        sectionTracker = SectionSpeedTracker(sections: [], settings: loaded)

        if !showGallery && !demoMode {
            tripLogEnabled = UserDefaults.standard.bool(forKey: AppPreferences.tripLogEnabledKey)
            tripRecorder.discardShare()
        }
        savedPlacesPersist = !showGallery && !arguments.contains("-gallerySavedPlaces")
        if savedPlacesPersist {
            let stored = SavedPlaceStore.load()
            savedPlaces = stored.0
            savedPlacesWarning = stored.warning
            recentDestinations = RecentDestinationStore.load()
        } else if arguments.contains("-gallerySavedPlaces") {
            do {
                let samples = try SavedPlacesGalleryData.samples()
                savedPlaces = samples.0
                recentDestinations = samples.1
                lastFix = VehicleFix(point: SavedPlacesGalleryData.searchCenter, speedMps: 0, course: nil, timestamp: Date())
            } catch {
                savedPlacesWarning = "常用地點示例無效：\(error.localizedDescription)"
            }
        }
        if !showGallery && !demoMode {
            do {
                let support = try FileManager.default.url(for: .applicationSupportDirectory,
                    in: .userDomainMask, appropriateFor: nil, create: true)
                let file = UserCameraEditsFile(url: support.appendingPathComponent("userCameraEdits.v1.json"))
                let result = try file.load()
                userCameraEditsFile = file
                userCameraEdits = result.edits
                if let warning = result.warning {
                    let message = "我的照相點讀取失敗，已改名保留原檔。本次先用原始資料，可重新新增。"
                    userCameraEditsWarning = message
                    statusMessage = message
                    Logger(subsystem: "tw.speedcammap.app", category: "userCameras")
                        .warning("\(warning, privacy: .public)")
                }
            } catch {
                let message = "我的照相點無法讀取，暫用原始資料並停止寫入，以免覆蓋原檔。"
                userCameraEditsWriteError = message
                userCameraEditsWarning = message
                statusMessage = message
                Logger(subsystem: "tw.speedcammap.app", category: "userCameras")
                    .error("\(message, privacy: .public) 原因：\(error.localizedDescription, privacy: .public)")
            }
        }
        var db = CameraStore.loadBundled()
        if demoMode || db.cameras.isEmpty && arguments.contains("-demoIfEmpty") {
            db = CameraStore.demoDatabase()
        }
        if showGallery, let i = arguments.firstIndex(of: "-galleryUserCameras") {
            db = UserCameraGalleryData.database
            do {
                if i + 1 < arguments.count && arguments[i + 1] == "empty" {
                    userCameraEdits = UserCameraEdits()
                } else {
                    userCameraEdits = try UserCameraGalleryData.edits()
                }
            } catch {
                statusMessage = "照相點示例資料無效：\(error.localizedDescription)"
                Logger(subsystem: "tw.speedcammap.app", category: "userCameras")
                    .error("示例資料無效：\(error.localizedDescription, privacy: .public)")
            }
        }
        applyDatabase(db)
        if showGallery, let i = arguments.firstIndex(of: "-galleryUserCameras"),
           i + 1 < arguments.count, arguments[i + 1].hasPrefix("quick-") {
            isCruising = true
            let fix = VehicleFix(point: UserCameraGalleryData.point, speedMps: 40 / 3.6,
                course: 240.61066, timestamp: Date())
            lastFix = fix
            lastHeadingFix = fix
            if arguments[i + 1] != "quick-button" {
                do {
                    try captureCurrentCamera()
                } catch {
                    statusMessage = "快速新增示例無效：\(error.localizedDescription)"
                    Logger(subsystem: "tw.speedcammap.app", category: "userCameras")
                        .error("快速新增示例無效：\(error.localizedDescription, privacy: .public)")
                }
            }
        }

        location.onFix = { [weak self] fix in
            guard let self, !self.demoMode, !self.showGallery else { return }
            self.handle(fix)
        }
        location.onAuthorizationChange = { [weak self] status in
            self?.authorizationChanged(status)
        }
        pathSnapper.onSnapped = { [weak self] sectionID, path in
            self?.applySnappedPath(path, toSection: sectionID)
        }
        applySettingsToComponents()
        audioRouteObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.audioRouteChanged() }
            }
    }

    private static func parsePlaceTarget(_ arguments: [String], flag: String, defaultName: String)
        -> (coordinate: CLLocationCoordinate2D, name: String)? {
        guard let i = arguments.firstIndex(of: flag) else { return nil }
        guard i + 1 < arguments.count else {
            Logger(subsystem: "tw.speedcammap.app", category: "launch").error("地點啟動參數缺少座標：\(flag, privacy: .public)")
            return nil
        }
        let parts = arguments[i + 1].split(separator: ",", maxSplits: 2).map(String.init)
        guard parts.count >= 2, let lat = Double(parts[0]), let lon = Double(parts[1]),
              lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) else {
            Logger(subsystem: "tw.speedcammap.app", category: "launch").error("無效的地點啟動參數：\(flag, privacy: .public)")
            return nil
        }
        return (CLLocationCoordinate2D(latitude: lat, longitude: lon), parts.count > 2 ? parts[2] : defaultName)
    }

    private static func parseMapRegion(_ arguments: [String]) -> MKCoordinateRegion? {
        guard let i = arguments.firstIndex(of: "-mapCenter"), i + 1 < arguments.count else { return nil }
        let parts = arguments[i + 1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 else { return nil }
        var span = 0.05
        if let j = arguments.firstIndex(of: "-mapSpan"), j + 1 < arguments.count, let s = Double(arguments[j + 1]) {
            span = s
        }
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: parts[0], longitude: parts[1]),
                                  span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span * 1.4))
    }

    // MARK: 生命週期

    func onAppear() {
        guard !didAppear else { return }
        didAppear = true
        updateDaylight()
        guard !showGallery else { return }
        if demoMode {
            startDemo()
        } else if mapAppearance.comparison == nil {
            refineSectionLengths()
            requestRoadSnapping(near: searchCenter.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) })
            // 打開 App 就開始測速偵測（可在設定關閉），但只算使用者真的打開畫面。
            // 從多工畫面滑掉 App 後，背景定位會讓系統立刻在背景把 App 叫起來；這時若又開始巡航，
            // 定位就一直關不掉（2026-12-07 實測：滑掉後多出一趟 17 分鐘的行車紀錄）。
            // 背景啟動先記著、等畫面進到前景才開始；沒有重新建立背景定位，系統幾秒內就會收掉。
            // 代價：iOS 自己在背景結束 App（例如記憶體不足）後也不會自動接回，要再打開 App。
            if AppPreferences.autoStartCruise && !showGallery {
                if UIApplication.shared.applicationState == .background {
                    autoStartPending = true
                    Logger(subsystem: "tw.speedcammap.app", category: "launch")
                        .notice("背景啟動：不自動巡航，等打開畫面再開始")
                } else {
                    startCruise()
                }
            }
        }
        if !isCruising || !settings.liveActivityEnabled || demoMode {
            activity.end()
        }
    }

    func sceneEnteredBackground() {
        if tripLogEnabled { tripRecorder.flush() }
    }

    func sceneBecameActive() {
        updateDaylight()
        guard !showGallery else { return }
        if autoStartPending {
            autoStartPending = false
            if AppPreferences.autoStartCruise { startCruise() }
        }
        if savedPlacesPersist && !savedPlacesEdited {
            let stored = SavedPlaceStore.load()
            savedPlaces = stored.0
            savedPlacesWarning = stored.warning
        }
        if isCruising && !demoMode { location.restartIfNeeded() }
        restartLiveActivityIfNeeded()
    }

    /// 還沒有定位時用臺灣中部；本島各地日出日落只差幾分鐘。
    func updateDaylight() {
        let day = Daylight.isDay(at: Date(), point: lastFix?.point ?? GeoPoint(lat: 23.97, lon: 120.97))
        if day != isDaylight { isDaylight = day }
    }

    /// Live Activity 最長 8 小時，而且只能在前景開始；剛開 App 時太早要求也可能被系統拒絕。
    /// 所以回到 App 時、以及在前景的每隔幾秒都檢查一次，沒有在跑就再開。
    private func restartLiveActivityIfNeeded() {
        guard isCruising, !demoMode, settings.liveActivityEnabled, activity.needsRestart,
              UIApplication.shared.applicationState != .background,
              Date().timeIntervalSince(lastActivityAttempt) >= 5 else { return }
        lastActivityAttempt = Date()
        activity.start(initial: activityState())
    }

    /// 接上 CarPlay 時主動更新一次：Live Activity 可能是連上之前開始的，內容也可能已經過期。
    private func audioRouteChanged() {
        guard !showGallery else { return }
        let inCar = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
        defer { isInCar = inCar }
        guard inCar, !isInCar, isCruising, settings.liveActivityEnabled else { return }
        activity.refresh(activityState())
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    private func tick() {
        guard isCruising else { return }
        if !demoMode { location.restartIfNeeded() }
        restartLiveActivityIfNeeded()
        // 隧道裡沒有定位：照相提醒、區間倒數和語音都依時間繼續
        let now = Date()
        quickCameraCapture.expireConfirmation(at: now)
        let sec = sectionTracker.tick(now: now)
        let cam = alertEngine.tick(now: now)
        guard cam != nil || sec != nil else { return }
        recordTrip(fix: nil, time: now, section: sec, camera: cam)

        if let cam { cameraTarget = cam.target }
        if let sec {
            sectionStatus = sec.status
            sectionApproach = sec.approach
        }
        handleAlertResults(camera: cam, section: sec, fix: alertEngine.lastFix)

        let alert = settings.liveActivityAlertsEnabled
            ? ActivityAlertPolicy.alert(cameraEvents: cam?.events ?? [], sectionEvents: sec?.events ?? [],
                                        cameraOverspeedActive: cameraTarget?.isOverspeed == true)
            : nil
        activity.update(activityState(), alert: alert)
    }

    // MARK: 巡航

    func setTripLogEnabled(_ enabled: Bool) {
        guard !showGallery, !demoMode, enabled != tripLogEnabled else { return }
        tripLogEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: AppPreferences.tripLogEnabledKey)
        tripLogStartsOnNextRecord = enabled && isCruising
        if enabled { barometer.requestPermissionIfNeeded() } else { stopTripLog() }
    }

    /// 行車紀錄、氣壓計、陀螺儀（機車）與 App 資源用量一起開關；都只寫進紀錄，不影響提醒。
    private func startTripLog() {
        tripRecorder.start(dataGeneratedAt: database.generatedAt, vehicle: settings.vehicleMode)
        barometer.start(recorder: tripRecorder)
        resources.start()
        updateMotionRecording()
    }

    /// 陀螺儀只在機車模式、有地方要用時才讀：路線記錄算最大傾角，行車紀錄留原始資料。
    private func updateMotionRecording() {
        let isMotorcycle = settings.vehicleMode.isMotorcycle
        motion.update(ride: isMotorcycle && rideStart != nil ? rideRecorder : nil,
                      trip: isMotorcycle && tripLogEnabled && isCruising ? tripRecorder : nil)
    }

    private func stopTripLog() {
        updateMotionRecording()
        resources.stop()
        barometer.stop()
        tripRecorder.stop()
    }

    /// RootView 切換測速頁／地圖時呼叫；行車紀錄開著時記下切換時間。
    func setSpeedPageVisible(_ visible: Bool) {
        guard visible != speedPageVisible else { return }
        speedPageVisible = visible
        if tripLogEnabled { tripRecorder.record(note: "page \(visible ? "speed" : "map")") }
    }

    private func recordTrip(fix: VehicleFix?, time: Date, section: SectionResult?, camera: CameraAlertResult?) {
        guard tripLogEnabled else { return }
        if tripLogStartsOnNextRecord {
            tripLogStartsOnNextRecord = false
            startTripLog()
        }
        tripRecorder.record(fix: fix, time: time, sections: section?.events ?? [], cameras: camera?.events ?? [],
                            skipped: camera?.skipped ?? [])
        resources.recordIfDue(to: tripRecorder, time: time,
                              context: .init(speedPageVisible: speedPageVisible, navigating: route != nil))
    }

    // MARK: 路線記錄（使用者按「記錄」）

    /// 定位由巡航提供，沒有在巡航就一起開始。
    func startRide() {
        guard !showGallery, !demoMode, rideStart == nil else { return }
        if !isCruising { startCruise() }
        guard isCruising else { return }   // 沒有定位權限：startCruise 已跳出說明
        let now = Date()
        do {
            try rideRecorder.start(at: now, vehicle: settings.vehicleMode)
            rideStart = now
        } catch {
            rideFailed("無法開始記錄路線", error)
        }
    }

    func finishRide() {
        guard let entry = saveRide() else { return }
        finishedRide = entry
    }

    func discardRide() {
        guard rideStart != nil else { return }
        rideStart = nil
        do { try rideRecorder.discard() }
        catch { rideFailed("刪除這次路線記錄失敗", error) }
    }

    private func saveRide() -> RideEntry? {
        guard rideStart != nil else { return nil }
        rideStart = nil
        do {
            switch try rideRecorder.finish(at: Date()) {
            case .saved(let entry): return entry
            case .empty: statusMessage = "這次沒有收到定位，路線記錄沒有存檔。"
            case nil: break
            }
        } catch {
            rideFailed("路線記錄存檔失敗", error)
        }
        return nil
    }

    private func recordRide(_ fix: VehicleFix) {
        // 按「記錄」之前的快取定位不算這一趟
        guard let rideStart, fix.timestamp >= rideStart, var point = RidePoint(fix: fix) else { return }
        point.altitude = barometer.rideAltitude(at: fix.timestamp)
        rideRecorder.add(point) { [weak self] error in
            guard let self, self.rideStart != nil else { return }
            self.rideStart = nil
            self.rideFailed("路線記錄已停止，先前的路線保留", error)
        }
    }

    private func rideFailed(_ message: String, _ error: Error) {
        statusMessage = "\(message)：\(error.localizedDescription)"
        Logger(subsystem: "tw.speedcammap.app", category: "rides")
            .error("\(message, privacy: .public)：\(error.localizedDescription, privacy: .private)")
    }

    func startCruise() {
        guard !isCruising else { return }
        if demoMode {
            isCruising = true
            return
        }
        switch location.authorizationStatus {
        case .notDetermined:
            location.requestAuthorization()
        case .denied, .restricted:
            authorizationDenied = true
            return
        default:
            break
        }
        isCruising = true
        loadFreewaysIfNeeded()
        if tripLogEnabled { startTripLog() }
        UIApplication.shared.isIdleTimerDisabled = true
        alertEngine.reset()
        lastHeadingFix = nil
        quickCameraCapture.dismissConfirmation()
        sectionTracker.reset()
        location.start()
        if settings.liveActivityEnabled {
            lastActivityAttempt = Date()
            activity.start(initial: activityState())
        }
        startTicking()
        announcer.speak("開始巡航，測速提醒已開啟")
        if !showGallery { retryUnresolvedUserCameraAddresses() }
    }

    func stopCruise() {
        // 路線記錄靠巡航的定位，停止巡航就一起存檔。
        if saveRide() != nil { statusMessage = "路線記錄已存檔，可到設定的「路線記錄」查看。" }
        dismissMapPlace()
        cancelPreview()
        endNavigation(silently: true)
        isCruising = false
        tripLogStartsOnNextRecord = false
        if tripLogEnabled { stopTripLog() }
        demoTask?.cancel()
        demoTask = nil
        tickTask?.cancel()
        tickTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        location.stop()
        activity.end()
        announcer.stopAll()
        alertEngine.reset()
        lastHeadingFix = nil
        quickCameraCapture.dismissConfirmation()
        sectionTracker.reset()
        cameraTarget = nil
        sectionStatus = nil
        sectionApproach = nil
        // 停止巡航後不再更新定位：清掉才不會一直顯示停止前的車速
        lastFix = nil
        lastReliableFix = nil
    }

    // MARK: 導航

    /// 搜尋的中心點：巡航中用最新定位，否則用系統記得的最後位置。
    var searchCenter: CLLocationCoordinate2D? {
        if let fix = lastFix { return fix.point.coordinate }
        return location.lastKnownCoordinate
    }

    func search(_ query: String) async throws -> [MKMapItem] {
        try await navigation.search(query, near: searchCenter)
    }

    func search(completion: MKLocalSearchCompletion) async throws -> [MKMapItem] {
        try await navigation.search(completion: completion)
    }

    // MARK: 地圖選點

    func selectMapPlace(at coordinate: CLLocationCoordinate2D, name: String? = nil) {
        let id: UUID
        do {
            guard let selected = try mapPlaceSelection.select(
                point: GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude),
                name: name, mode: mapPlaceMode) else { return }
            id = selected
        } catch {
            statusMessage = error.localizedDescription
            Logger(subsystem: "tw.speedcammap.app", category: "mapPlace").error("\(error.localizedDescription, privacy: .public)")
            return
        }
        placeLookupTask?.cancel()
        placeGeocoder.cancelGeocode()
        placeLookupTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.selectedMapPlace?.id == id else { return }
            do {
                let placemarks = try await self.placeGeocoder.reverseGeocodeLocation(
                    CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude))
                guard !Task.isCancelled else { return }
                let placemark = placemarks.first
                let address = placemark.flatMap { MKPlacemark(placemark: $0).title }
                let applied = self.mapPlaceSelection.resolveAddress(id: id, name: placemark?.name, address: address)
                if applied, self.selectedMapPlace?.addressUnavailable == true {
                    Logger(subsystem: "tw.speedcammap.app", category: "mapPlace").warning("反查沒有地址，選點卡保留座標並顯示提醒")
                }
            } catch {
                guard !Task.isCancelled else { return }
                if self.mapPlaceSelection.resolveAddress(id: id, name: nil, address: nil) {
                    Logger(subsystem: "tw.speedcammap.app", category: "mapPlace")
                        .warning("反查地址失敗，選點卡保留座標：\(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    func dismissMapPlace() {
        placeLookupTask?.cancel()
        placeLookupTask = nil
        placeGeocoder.cancelGeocode()
        mapPlaceSelection.cancel()
    }

    func previewSelectedMapPlace() {
        guard let place = mapPlaceSelection.takeForPreview(mode: mapPlaceMode) else { return }
        beginPreview(to: MapItems.item(name: place.name, coordinate: place.point.coordinate),
                     subtitle: place.address ?? place.coordinateText)
    }

    // MARK: 我的照相點

    func isUserAddedCamera(_ id: String) -> Bool {
        userCameraEdits.added.contains { $0.id == id }
    }

    func originalCamera(_ id: String) -> Camera? {
        originalCameras.first { $0.id == id } ?? userCameraEdits.originals[id]
    }

    func suggestedCameraHeading(at point: GeoPoint) -> Double? {
        UserCameraEdits.suggestedHeading(at: point, isCruising: isCruising,
            lastFix: lastFix, lastHeadingFix: lastHeadingFix)
    }

    func newUserCamera(at place: MapPlaceSelection.Place) -> Camera {
        UserCameraEdits.newCamera(at: place.point, address: place.userCameraAddress)
    }

    func captureCurrentCamera() throws {
        guard canQuickCaptureCamera, let fix = lastFix else {
            throw UserCameraEdits.EditError.invalid("目前無法在此記點，請確認巡航與定位狀態")
        }
        var capture = quickCameraCapture
        var edits = userCameraEdits
        let now = Date()
        let result = try capture.capture(fix: fix, lastHeadingFix: lastHeadingFix, edits: &edits, at: now)
        if result.isNew {
            try commitUserCameraEdits(edits)
            alertEngine.markPassed(result.camera, at: now)
        }
        quickCameraCapture = capture
        if result.isNew && !showGallery && !demoMode { resolveQuickCameraAddress(result.camera) }
    }

    func setQuickCameraSpeedLimit(_ limit: Int, id: String) throws {
        guard quickCameraCapture.confirmationID == id,
              var camera = userCameraEdits.added.first(where: { $0.id == id }) else {
            throw UserCameraEdits.EditError.invalid("這張測速點確認卡已失效")
        }
        camera.speedLimit = limit
        try saveUserCamera(camera, isNew: false)
        quickCameraCapture.dismissConfirmation()
    }

    func undoQuickCamera(id: String) throws {
        guard quickCameraCapture.confirmationID == id else {
            throw UserCameraEdits.EditError.invalid("這張測速點確認卡已失效")
        }
        try deleteUserCamera(id)
    }

    func dismissQuickCameraConfirmation() {
        quickCameraCapture.dismissConfirmation()
    }

    /// 補路名排進佇列依序反查（CLGeocoder 一次只能查一筆）。連續記兩個點時，
    /// 舊做法會取消前一筆，前一支就永遠只有座標文字。
    private func resolveQuickCameraAddress(_ camera: Camera) {
        guard !quickCameraLookupQueue.contains(where: { $0.id == camera.id }) else { return }
        quickCameraLookupQueue.append(camera)
        guard quickCameraLookupTask == nil else { return }
        quickCameraLookupTask = Task { [weak self] in
            while let self, !Task.isCancelled, !self.quickCameraLookupQueue.isEmpty {
                let next = self.quickCameraLookupQueue.removeFirst()
                await self.lookUpUserCameraAddress(next)
            }
            self?.quickCameraLookupTask = nil
        }
    }

    private func lookUpUserCameraAddress(_ camera: Camera) async {
        do {
            let placemarks = try await quickCameraGeocoder.reverseGeocodeLocation(
                CLLocation(latitude: camera.lat, longitude: camera.lon))
            guard let placemark = placemarks.first,
                  let road = placemark.thoroughfare, !road.isEmpty else {
                Logger(subsystem: "tw.speedcammap.app", category: "userCameras")
                    .notice("快速記點反查沒有路名，保留座標文字")
                return
            }
            var edits = userCameraEdits
            if try edits.resolveAddedAddress(id: camera.id, point: camera.point,
                address: MKPlacemark(placemark: placemark).title ?? road) {
                try commitUserCameraEdits(edits)
            }
        } catch {
            Logger(subsystem: "tw.speedcammap.app", category: "userCameras")
                .warning("快速記點補路名失敗，保留原值：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 沒網路或 App 在反查完成前結束時，自行新增的點會留著座標文字；開始巡航時再補一次。
    private func retryUnresolvedUserCameraAddresses() {
        for camera in userCameraEdits.added where camera.address == UserCameraEdits.coordinateAddress(camera.point) {
            resolveQuickCameraAddress(camera)
        }
    }

    func saveUserCamera(_ camera: Camera, isNew: Bool) throws {
        var camera = camera
        if isNew, let place = selectedMapPlace, place.point == camera.point {
            camera.address = place.userCameraAddress
        }
        var edits = userCameraEdits
        if isNew {
            try edits.add(camera)
        } else if isUserAddedCamera(camera.id) {
            try edits.updateAdded(camera)
        } else {
            guard let original = originalCameras.first(where: { $0.id == camera.id }) else {
                throw UserCameraEdits.EditError.invalid("目前資料已無此照相點，原設定仍保留")
            }
            try edits.modify(original, speedLimit: camera.speedLimit, direction: UserCameraDirection(camera: camera))
        }
        try commitUserCameraEdits(edits)
    }

    func hideCamera(_ camera: Camera) throws {
        guard let original = originalCameras.first(where: { $0.id == camera.id }) else {
            throw UserCameraEdits.EditError.invalid("找不到要隱藏的原始照相點")
        }
        var edits = userCameraEdits
        try edits.hide(original)
        try commitUserCameraEdits(edits)
        statusMessage = "已隱藏，可到設定復原"
    }

    func unhideCamera(_ id: String) throws {
        var edits = userCameraEdits
        edits.unhide(id: id)
        try commitUserCameraEdits(edits)
    }

    func restoreCamera(_ id: String) throws {
        var edits = userCameraEdits
        edits.restoreOriginal(id: id)
        try commitUserCameraEdits(edits)
    }

    func deleteUserCamera(_ id: String) throws {
        var edits = userCameraEdits
        edits.deleteAdded(id: id)
        try commitUserCameraEdits(edits)
        quickCameraCapture.forget(id: id)
    }

    private func commitUserCameraEdits(_ edits: UserCameraEdits) throws {
        do {
            if let error = userCameraEditsWriteError { throw UserCameraEdits.EditError.invalid(error) }
            if let file = userCameraEditsFile {
                try file.save(edits)
            } else if !showGallery && !demoMode {
                throw UserCameraEdits.EditError.invalid("我的照相點儲存位置尚未就緒")
            } else {
                try edits.validate()
            }
        } catch {
            statusMessage = "我的照相點儲存失敗：\(error.localizedDescription)"
            Logger(subsystem: "tw.speedcammap.app", category: "userCameras")
                .error("儲存失敗：\(error.localizedDescription, privacy: .public)")
            throw error
        }
        userCameraEdits = edits
        database.cameras = edits.apply(to: originalCameras)
        index = SpatialIndex(cameras: database.cameras)
        alertEngine.replaceIndex(index, preservingState: true)
        if let target = cameraTarget, index.camera(id: target.camera.id) != target.camera {
            cameraTarget = nil
        }
        refreshFixedCameraBeep()
        if isCruising && !showGallery { activity.update(activityState(), alert: nil) }
    }

    // MARK: 導航預覽

    struct NavigationPreview {
        enum Stage: Equatable { case place, route }
        let item: MKMapItem
        let name: String
        let subtitle: String
        let coordinate: CLLocationCoordinate2D
        let request: RoutePlanningState.Request
        var route: MKRoute?
        /// 找不到符合車種規則的路線時，給使用者看的提醒。
        var routeWarning: String?
        /// 怎麼規劃的，例如「避開國道」；汽車沒有。
        var routeNote: String?
        var stage: Stage = .place
        /// 使用者已經要看路線（或時間到了），路線算好就切換過去。
        var wantsRoute = false
        var errorText: String?
        /// 每次預覽不同（地點或階段）都會變，畫面用來重新觸發計時與鏡頭移動。
        var key: String { "\(request.id)-\(stage == .place ? "place" : "route")" }
    }

    private var previewTask: Task<Void, Never>?
    private var previewPlanning = RoutePlanningState()

    /// 選好目的地：先預覽地點，同時在背景規劃路線。
    func beginPreview(to item: MKMapItem, subtitle: String? = nil) {
        dismissMapPlace()
        endNavigation(silently: true)
        previewTask?.cancel()
        let request = previewPlanning.begin(mode: settings.vehicleMode)
        preview = NavigationPreview(item: item, name: item.name ?? "未命名地點",
                                    subtitle: subtitle ?? MapItems.subtitle(of: item),
                                    coordinate: MapItems.coordinate(of: item), request: request)
        isCalculatingRoute = true
        previewTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.previewPlanning.request == request {
                    self.previewTask = nil
                    self.isCalculatingRoute = false
                }
            }
            do {
                let plan = try await self.navigation.calculateRoute(to: item, mode: request.mode)
                guard !Task.isCancelled, self.preview?.request == request,
                      self.previewPlanning.complete(request, currentMode: self.settings.vehicleMode) else { return }
                self.preview?.route = plan.route
                self.preview?.routeWarning = plan.warning?.text
                self.preview?.routeNote = plan.note(for: request.mode)
                if self.preview?.wantsRoute == true { self.preview?.stage = .route }
            } catch {
                guard !Task.isCancelled, self.preview?.request == request,
                      self.previewPlanning.fail(request, currentMode: self.settings.vehicleMode) else { return }
                self.preview?.errorText = "路線規劃失敗：\(error.localizedDescription)"
            }
        }
    }

    func beginPreview(to recent: RecentDestination) {
        beginPreview(to: MapItems.item(name: recent.name, coordinate: recent.coordinate), subtitle: recent.subtitle)
    }

    func beginPreview(to place: SavedPlace) {
        beginPreview(to: MapItems.item(name: place.displayTitle, coordinate: place.point.coordinate),
                     subtitle: place.subtitle.isEmpty ? place.placeName : place.subtitle)
    }

    private func editSavedPlaces<T>(_ edit: (inout SavedPlaces) throws -> T) throws -> T {
        var updated = savedPlaces
        let result = try edit(&updated)
        if savedPlacesPersist { try SavedPlaceStore.save(updated) }
        savedPlacesEdited = true
        savedPlaces = updated
        savedPlacesWarning = nil
        return result
    }

    @discardableResult
    func savePlace(_ kind: SavedPlace.Kind, placeName: String, subtitle: String,
                   coordinate: CLLocationCoordinate2D) throws -> SavedPlace {
        try editSavedPlaces {
            try $0.save(kind, placeName: placeName, subtitle: subtitle,
                        point: GeoPoint(lat: coordinate.latitude, lon: coordinate.longitude), now: Date())
        }
    }

    @discardableResult
    func savePlace(_ kind: SavedPlace.Kind, item: MKMapItem, subtitle: String? = nil) throws -> SavedPlace {
        try savePlace(kind, placeName: item.name ?? "", subtitle: subtitle ?? MapItems.subtitle(of: item),
                      coordinate: MapItems.coordinate(of: item))
    }

    @discardableResult
    func savePlace(_ kind: SavedPlace.Kind, mapPlace: MapPlaceSelection.Place) throws -> SavedPlace {
        try savePlace(kind, placeName: mapPlace.name, subtitle: mapPlace.address ?? "", coordinate: mapPlace.point.coordinate)
    }

    func renameSavedPlace(id: UUID, title: String) throws {
        try editSavedPlaces { try $0.rename(id: id, to: title) }
    }

    func removeSavedPlace(id: UUID) {
        do { try editSavedPlaces { $0.remove(id: id) } }
        catch { savedPlacesWarning = "常用地點移除失敗：\(error.localizedDescription)" }
    }

    func moveFavorites(fromOffsets: IndexSet, toOffset: Int) {
        do { try editSavedPlaces { $0.moveFavorites(fromOffsets: fromOffsets, toOffset: toOffset) } }
        catch { savedPlacesWarning = "常用地點排序失敗：\(error.localizedDescription)" }
    }

    /// 從地點預覽切換到路線預覽（路線還在規劃的話，算好就切換）。
    func showRoutePreview() {
        guard var p = preview else { return }
        p.wantsRoute = true
        if p.route != nil { p.stage = .route }
        preview = p
    }

    /// 開始導航（使用者按下，或倒數結束）。
    func confirmPreview() {
        guard !isCalculatingRoute, let p = preview, let route = p.route,
              previewPlanning.request == p.request,
              previewPlanning.canStart(currentMode: settings.vehicleMode) else { return }
        previewPlanning.cancel()
        preview = nil
        startNavigation(route: route, destination: p.item, subtitle: p.subtitle, mode: p.request.mode)
    }

    func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewPlanning.cancel()
        preview = nil
        isCalculatingRoute = false
    }

    func removeRecent(_ recent: RecentDestination) {
        recentDestinations.removeAll { $0.id == recent.id }
        if savedPlacesPersist { RecentDestinationStore.save(recentDestinations) }
    }

    func clearRecents() {
        recentDestinations = []
        if savedPlacesPersist { RecentDestinationStore.save([]) }
    }

    private func rememberDestination(_ item: MKMapItem, subtitle: String?) {
        let entry = RecentDestination(name: item.name ?? "未命名地點",
                                      subtitle: subtitle ?? MapItems.subtitle(of: item),
                                      lat: MapItems.coordinate(of: item).latitude,
                                      lon: MapItems.coordinate(of: item).longitude,
                                      date: Date())
        recentDestinations = RecentDestinationStore.adding(entry, to: recentDestinations)
        if savedPlacesPersist { RecentDestinationStore.save(recentDestinations) }
    }

    private func startNavigation(route newRoute: MKRoute, destination item: MKMapItem, subtitle: String?,
                                 mode: VehicleMode) {
        navigation.start(route: newRoute, destination: item, cameras: index)
        navigationVehicleMode = mode
        route = newRoute
        showNextStepOnNewRoute()
        destinationName = item.name
        destinationCoordinate = MapItems.coordinate(of: item)
        rememberDestination(item, subtitle: subtitle)
        if isCruising {
            activity.update(activityState(), alert: nil)
        } else {
            startCruise()
        }
        let km = newRoute.distance / 1_000
        var text = "開始導航，全程\(String(format: "%.1f", km))公里"
        if let first = navigation.firstInstruction { text += "，\(first)" }
        announcer.speak(text)
        statusMessage = navigation.routeHintWarning
    }

    /// 換上路線（開始導航、重新規劃）就顯示下一步，不等下一筆定位：室內或剛開 App 時，可靠定位可能很久才來。
    /// 轉彎語音由下一筆可靠定位念，才不會漏。
    private func showNextStepOnNewRoute() {
        routeProgress = navigation.initialProgress(lastReliableFix: lastReliableFix)
    }

    /// 使用者從多工畫面滑掉 App 時，iOS 可能先通知（Apple 不保證每次都有）。
    /// 趁這時關掉定位和背景定位：結束前已關掉，系統就不會再把 App 叫回來；行車紀錄寫完，卡片盡量收掉。
    func prepareForTermination() {
        guard !showGallery, !demoMode, isCruising else { return }
        Logger(subsystem: "tw.speedcammap.app", category: "launch").notice("App 即將結束：停止巡航")
        if tripLogEnabled { tripRecorder.record(note: "app terminating") }
        activity.endBeforeTermination()
        stopCruise()
    }

    /// 改語言後重新開啟 App 之前：結束巡航（Live Activity 也一起結束）。
    func prepareForRelaunch() {
        cancelPreview()
        stopCruise()
    }

    /// 依導航進度更新灰色的已走路段。每前進 10 m 才換一次折線，避免每秒重畫整條。
    /// 偏離路線時保留上一次的灰線；換了新路線（重新規劃）就從新路線起點重算。
    private func updateTraveledRoute() {
        guard let progress = routeProgress, let route, navigation.isActive else {
            if traveledRoute != nil { traveledRoute = nil }
            traveledRouteSource = nil
            traveledDistance = 0
            return
        }
        guard !progress.isOffRoute, let distance = navigation.traveledDistance(for: progress),
              distance.isFinite else { return }
        guard traveledRouteSource !== route || abs(distance - traveledDistance) >= 10 else { return }
        traveledRouteSource = route
        traveledDistance = distance
        let points = navigation.traveledPath(upTo: distance)
        traveledRoute = points.count > 1
            ? MKPolyline(coordinates: points.map(\.coordinate), count: points.count) : nil
    }

    func endNavigation(silently: Bool = false) {
        rerouteTask?.cancel()
        rerouteTask = nil
        reroutePlanning.cancel()
        navigationVehicleMode = nil
        lastRerouteAttempt = .distantPast
        guard navigation.isActive else { return }
        navigation.stop()
        alertEngine.route = nil
        alertEngine.suppressedCameraIDs = []
        route = nil
        routeProgress = nil
        destinationName = nil
        destinationCoordinate = nil
        // 停著時 iOS 會暫停定位更新：不能等下一筆定位，才收掉鎖定畫面上的下一步
        if isCruising { activity.update(activityState(), alert: nil) }
        if !silently { announcer.speak("導航結束") }
    }

    /// 偏離路線時由 `RouteProgressTracker` 觸發；還沒回到路線上會每 15 秒再觸發一次，
    /// 所以這次失敗（沒有網路）或新路線又走錯，都不會卡在舊路線上。
    private func reroute(force: Bool = false) {
        guard let destination = navigation.destination, rerouteTask == nil else { return }
        let now = Date()
        if !force, navigationVehicleMode != settings.vehicleMode,
           now.timeIntervalSince(lastRerouteAttempt) < 15 { return }
        lastRerouteAttempt = now
        let request = reroutePlanning.begin(mode: settings.vehicleMode)
        // 重試時不要一直念
        if Date().timeIntervalSince(lastRerouteAnnouncement) >= 60 {
            lastRerouteAnnouncement = Date()
            announcer.speak(AnnouncementFormatter.rerouting)
        }
        let source = (lastFix?.isReliable == true ? lastFix : lastReliableFix).map { MapItems.item(at: $0.point) }
        rerouteTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.reroutePlanning.request == request { self.rerouteTask = nil }
            }
            do {
                let plan = try await self.navigation.calculateRoute(to: destination, mode: request.mode,
                                                                    from: source)
                // 等待期間使用者可能已經結束導航
                guard !Task.isCancelled, self.navigation.destination === destination,
                      self.reroutePlanning.complete(request, currentMode: self.settings.vehicleMode) else { return }
                self.navigation.start(route: plan.route, destination: destination, cameras: self.index)
                self.navigationVehicleMode = request.mode
                self.route = plan.route
                let warnings = [plan.warning?.text, self.navigation.routeHintWarning].compactMap { $0 }
                self.statusMessage = warnings.isEmpty ? nil : warnings.joined(separator: "\n")
                self.showNextStepOnNewRoute()
                self.activity.update(self.activityState(), alert: nil)
            } catch {
                guard !Task.isCancelled, self.navigation.destination === destination,
                      self.reroutePlanning.fail(request, currentMode: self.settings.vehicleMode) else { return }
                self.statusMessage = "重新規劃失敗，稍後再試：\(error.localizedDescription)"
            }
        }
    }

    // MARK: 定位處理（核心流程）

    func handle(_ fix: VehicleFix) {
        guard isCruising else { return }
        if fix.isReliable { lastReliableFix = fix }
        lastFix = fix
        if fix.isReliable, fix.speedMps.isFinite, fix.speedKmh >= 8,
           let course = fix.course, course.isFinite, course >= 0 {
            lastHeadingFix = fix
        }

        // 隧道裡的基地台定位不能判斷照相點和區間，當作沒有定位，由 tick 依時間推算
        let sec = fix.isReliable ? sectionTracker.process(fix) : nil
        let modeMatches = navigationVehicleMode == settings.vehicleMode
        // 導航也一樣：誤差幾百公尺的定位會投影到後面的路段，提早念轉彎或誤判偏離；保留上一次的進度。
        let nav = modeMatches && fix.isReliable ? navigation.process(fix) : nil
        if fix.isReliable {
            // 走在高架上：正下方平面路口的非測速照相不提醒。確定沿著路線走：別條路上的照相點不提醒。
            alertEngine.suppressedCameraIDs = navigation.suppressedCameraIDs(for: nav?.progress)
            alertEngine.route = navigation.cameraFilter(for: nav?.progress)
        }
        let cam = fix.isReliable ? alertEngine.process(fix) : nil
        recordTrip(fix: fix, time: fix.timestamp, section: sec, camera: cam)
        recordRide(fix)

        if let cam { cameraTarget = cam.target }
        if let sec {
            sectionStatus = sec.status
            sectionApproach = sec.approach
        }
        if modeMatches {
            if fix.isReliable { routeProgress = nav?.progress }
        } else {
            routeProgress?.isOffRoute = true
            if navigation.isActive { reroute() }
        }

        // 語音優先順序：近距 / 超速 > 區間 > 預告 > 導航
        handleAlertResults(camera: cam, section: sec, fix: fix)
        if let nav {
            for event in nav.events { handleRouteEvent(event) }
        }

        let alert = settings.liveActivityAlertsEnabled
            ? ActivityAlertPolicy.alert(cameraEvents: cam?.events ?? [], sectionEvents: sec?.events ?? [],
                                        cameraOverspeedActive: cameraTarget?.isOverspeed == true)
            : nil
        activity.update(activityState(), alert: alert)
    }

    private func handleAlertResults(camera: CameraAlertResult?, section: SectionResult?, fix: VehicleFix?) {
        for speech in AlertAnnouncementPolicy.speech(
            camera: camera, section: section, speedKmh: fix?.speedKmh, settings: settings,
            suggestedKmh: sectionStatus?.suggestedWholeKmh,
            cameraOverspeedActive: cameraTarget?.isOverspeed == true) {
            announcer.speak(speech.text, urgent: speech.urgent, priority: speech.priority)
        }
        refreshFixedCameraBeep()
        let cameraEvents = fix == nil ? [] : camera?.events ?? []
        for event in cameraEvents {
            switch event {
            case .passed: announcer.passTone()
            case .preAlert, .nearAlert, .overspeedStarted, .overspeedBeep, .overspeedEnded: break
            }
        }
        for event in section?.events ?? [] {
            if case .overspeedBeep = event, cameraTarget?.isOverspeed != true { announcer.beep() }
        }
    }

    private func refreshFixedCameraBeep() {
        announcer.synchronizeFixedCameraBeep(target: isCruising && !showGallery ? cameraTarget : nil,
            fix: lastFix, interval: settings.overspeedBeepInterval, gpsGapSeconds: alertEngine.gpsGapSeconds)
    }

    private func handleRouteEvent(_ event: RouteEvent) {
        switch event {
        case let .announce(_, instruction, distance):
            announcer.speak(AnnouncementFormatter.maneuver(instruction: instruction, distance: distance))
        case .offRoute:
            reroute()
        case .arrived:
            announcer.speak(AnnouncementFormatter.arrived)
            endNavigation(silently: true)
        }
    }

    // MARK: Live Activity 內容

    func activityState() -> SpeedCamActivityState {
        var s = SpeedCamActivityState()
        s.currentSpeedKmh = currentSpeedKmh
        s.vehicleModeName = settings.vehicleMode.shortName
        // 導航資訊一律放進去：區間和照相模式快到轉彎時，小字也要顯示下一步（見 navHint）
        if let p = routeProgress {
            s.maneuverText = p.isOffRoute ? "重新規劃中" : p.maneuverText
            s.maneuverSymbol = p.isOffRoute ? "arrow.triangle.2.circlepath" : NavigationController.symbol(for: p.nextInstruction)
            s.maneuverDistance = p.isOffRoute ? nil : p.distanceToNextManeuver
        }
        if let sec = sectionStatus {
            s.mode = .section
            s.sectionEarliestExit = sec.earliestExit
            s.sectionAverageKmh = Int(sec.averageKmh.rounded())
            s.sectionSuggestedKmh = sec.suggestedWholeKmh
            if sec.remainingMeters.isFinite {
                s.sectionRemainingMeters = max(0, (sec.remainingMeters / 100).rounded() * 100)
            }
            s.sectionLimit = sec.section.speedLimit
            s.sectionZero = sec.remainingSeconds <= 0
            s.isOverspeed = isOverspeed
        } else if let target = cameraTarget, target.phase >= .pre {
            s.mode = .camera
            s.cameraTypeName = target.camera.displayTypeName
            s.cameraSymbol = target.camera.symbolName
            s.cameraDetail = target.camera.reminderDetail
            s.distanceMeters = target.distance
            s.speedLimit = target.camera.enforcesSpeed ? target.camera.speedLimit : nil
            s.isOverspeed = target.isOverspeed
        } else if let approach = sectionApproach {
            s.mode = .camera
            s.cameraTypeName = CameraType.section.displayName
            s.cameraSymbol = "timer"
            s.distanceMeters = approach.distance
            s.speedLimit = approach.section.speedLimit
        } else if routeProgress != nil {
            s.mode = .navigation
        } else {
            s.mode = .idle
        }
        return s
    }

    // MARK: 資料與設定

    var visibleCameraLimit: Int { 400 }

    /// 地圖上要畫的區間：同一段的兩個方向（-f／-r）路線相同，只畫一次。
    var sectionOverlays: [SpeedSection] {
        var seen = Set<String>()
        return database.sections.filter { seen.insert($0.groupID).inserted }
    }

    func cameras(in region: MKCoordinateRegion) -> [Camera] {
        // 地圖縮得太小時不畫照相點，避免畫面塞滿、也省效能。
        guard region.span.latitudeDelta < 0.35 else { return [] }
        let c = region.center
        let latHalf = region.span.latitudeDelta / 2
        let lonHalf = region.span.longitudeDelta / 2
        let candidates = index.cameras(minLat: c.latitude - latHalf, maxLat: c.latitude + latHalf,
                                       minLon: c.longitude - lonHalf, maxLon: c.longitude + lonHalf,
                                       limit: database.cameras.count)
        let enabled = candidates.filter { settings.isEnabled($0) }
        guard enabled.count > visibleCameraLimit else { return enabled }
        // 太多時留離畫面中心最近的（索引的順序是格子由南往北，直接截斷會讓北半邊整片消失）
        let center = GeoPoint(lat: c.latitude, lon: c.longitude)
        return enabled.map { ($0, GeoMath.distance(center, $0.point)) }
            .sorted { $0.1 < $1.1 }
            .prefix(visibleCameraLimit)
            .map { $0.0 }
    }

    // MARK: 區間路形貼齊道路

    /// 請 Apple 地圖把區間路形貼齊道路（只處理還沒做過的，近的先做）。地圖移動後由 RootView 呼叫。
    func requestRoadSnapping(near center: GeoPoint?) {
        guard !demoMode, mapAppearance.comparison == nil, !database.sections.isEmpty else { return }
        pathSnapper.enqueue(database.sections, near: center ?? lastFix?.point)
    }

    private func applySnappedPath(_ path: [GeoPoint], toSection sectionID: String) {
        for i in database.sections.indices where database.sections[i].id == sectionID {
            database.sections[i].path = path
        }
        sectionTracker.updatePath(path, forSectionID: sectionID)
        alertEngine.sections = database.sections
    }

    private func applyDatabase(_ db: CameraDatabase) {
        var db = db
        if !showGallery { db.sections = SectionLengthRefiner.applyCached(to: db.sections) }
        if !demoMode && !showGallery {
            db.sections = db.sections.map { s in
                guard let snapped = pathSnapper.cachedPath(for: s) else { return s }
                var copy = s
                copy.path = snapped
                return copy
            }
        }
        originalCameras = db.cameras
        db.cameras = userCameraEdits.apply(to: db.cameras)
        database = db
        index = SpatialIndex(cameras: db.cameras)
        alertEngine.replaceIndex(index)
        alertEngine.sections = db.sections
        sectionTracker.replaceSections(db.sections)
    }

    private func refineSectionLengths() {
        guard database.sections.contains(where: { $0.lengthEstimated }) else { return }
        Task {
            let refined = await SectionLengthRefiner.refine(database.sections)
            // 只更新長度（等待期間路形可能已經貼齊道路，不要被舊的覆蓋）
            let lengths = Dictionary(refined.map { ($0.id, $0.lengthMeters) }, uniquingKeysWith: { a, _ in a })
            for i in database.sections.indices {
                let id = database.sections[i].id
                guard let length = lengths[id], length != database.sections[i].lengthMeters else { continue }
                do {
                    try sectionTracker.updateLength(length, forSectionID: id)
                    database.sections[i].lengthMeters = length
                } catch {
                    statusMessage = "區間長度更新失敗：\(error.localizedDescription)"
                    Logger(subsystem: "tw.speedcammap.app", category: "sectionLength")
                        .error("區間 \(id, privacy: .public) 長度 \(length) 更新失敗：\(error.localizedDescription, privacy: .public)")
                }
            }
            alertEngine.sections = database.sections
        }
    }

    private func settingsChanged(from old: AlertSettings) {
        guard settings != old else { return }
        guard !showGallery else { return }
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
        applySettingsToComponents()
        if old.vehicleMode != settings.vehicleMode {
            loadFreewaysIfNeeded()
            rideRecorder.change(vehicle: settings.vehicleMode)
            updateMotionRecording()
            if tripLogEnabled { tripRecorder.record(note: "vehicle \(settings.vehicleMode.rawValue)") }
            if let p = preview {
                beginPreview(to: p.item, subtitle: p.subtitle)
                preview?.wantsRoute = p.wantsRoute || p.stage == .route
            } else if navigation.isActive {
                rerouteTask?.cancel()
                rerouteTask = nil
                reroutePlanning.cancel()
                routeProgress?.isOffRoute = true
                reroute(force: true)
            }
        }
        if let target = cameraTarget, !settings.isEnabled(target.camera) {
            cameraTarget = nil
            activity.update(activityState(), alert: nil)
        }
        if old.liveActivityEnabled != settings.liveActivityEnabled && isCruising {
            settings.liveActivityEnabled ? activity.start(initial: activityState()) : activity.end()
        }
        refreshFixedCameraBeep()
    }

    /// 國道線形只有機車用得到：確定沒有走在國道上，才不提醒國道的照相點。載入完之前照常提醒。
    private func loadFreewaysIfNeeded() {
        guard settings.vehicleMode.isMotorcycle, alertEngine.freeways.isEmpty else { return }
        Task {
            let freeways = await RoadLineStore.loadFreeways()
            alertEngine.freeways = freeways.lines
            alertEngine.freewayCameraIDs = freeways.cameraIDs
        }
    }

    private func applySettingsToComponents() {
        alertEngine.settings = settings
        sectionTracker.settings = settings
        announcer.voiceEnabled = settings.voiceEnabled
        announcer.beepEnabled = settings.beepEnabled
        activity.enabled = settings.liveActivityEnabled
    }

    private static func loadSettings() -> AlertSettings {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: settingsKey),
           let s = try? JSONDecoder().decode(AlertSettings.self, from: data) {
            return s
        }
        // 從 v1 遷移：v1 的區間容許值預設是 0，改成新的預設 +10（使用者若自己調過其他值則保留）。
        if let data = defaults.data(forKey: legacySettingsKey),
           var s = try? JSONDecoder().decode(AlertSettings.self, from: data) {
            if s.sectionToleranceKmh == 0 {
                s.sectionToleranceKmh = AlertSettings().sectionToleranceKmh
            }
            if let migrated = try? JSONEncoder().encode(s) {
                defaults.set(migrated, forKey: settingsKey)
            }
            return s
        }
        return AlertSettings()
    }

    // MARK: 個別區間容許值

    /// 區間群組（同一段的兩個方向合併），設定頁用。
    struct SectionGroup: Identifiable, Hashable {
        let id: String
        let name: String
        let speedLimit: Int
        let lengthMeters: Double
        let bidirectional: Bool
    }

    var sectionGroups: [SectionGroup] {
        var seen: [String: SectionGroup] = [:]
        var order: [String] = []
        for s in database.sections {
            if let existing = seen[s.groupID] {
                seen[s.groupID] = SectionGroup(id: existing.id, name: existing.name, speedLimit: existing.speedLimit,
                                               lengthMeters: existing.lengthMeters, bidirectional: true)
            } else {
                seen[s.groupID] = SectionGroup(id: s.groupID, name: s.displayGroupName, speedLimit: s.speedLimit,
                                               lengthMeters: s.lengthMeters, bidirectional: false)
                order.append(s.groupID)
            }
        }
        return order.compactMap { seen[$0] }
    }

    /// 設定（或清除，value = nil）多個區間的個別容許值。
    func setSectionTolerance(_ value: Double?, for groupIDs: Set<String>) {
        var s = settings
        for id in groupIDs {
            if let value {
                s.sectionToleranceOverrides[id] = value
            } else {
                s.sectionToleranceOverrides.removeValue(forKey: id)
            }
        }
        settings = s
    }

    func clearAllSectionOverrides() {
        var s = settings
        s.sectionToleranceOverrides.removeAll()
        settings = s
    }

    func resetSettings() {
        let mode = settings.vehicleMode
        var fresh = AlertSettings()
        fresh.vehicleMode = mode
        settings = fresh
    }

    func testVoice() {
        let sample = Camera(id: "test", type: .fixed, lat: 0, lon: 0, heading: nil, speedLimit: 50)
        announcer.speak(AnnouncementFormatter.cameraAlert(camera: sample, announcedDistance: settings.generalPreDistance),
                        urgent: true, priority: .critical)
    }

    func testBeep() {
        announcer.beep()
    }

    func acknowledgeAuthorizationAlert() {
        authorizationDenied = false
    }

    private func authorizationChanged(_ status: CLAuthorizationStatus) {
        guard !showGallery else { return }
        switch status {
        case .denied, .restricted:
            authorizationDenied = true
            if isCruising { stopCruise() }
        case .authorizedAlways, .authorizedWhenInUse:
            authorizationDenied = false
            if isCruising && !location.isRunning { location.start() }
        default:
            break
        }
    }

    // MARK: 展示模式

    private func startDemo() {
        isCruising = true
        let fixes = CameraStore.demoTrack(startTime: Date())
        demoTask = Task { @MainActor [weak self] in
            for fix in fixes {
                guard let self, !Task.isCancelled else { return }
                // 時間戳記改成現在，讓區間倒數與 Live Activity 計時正確
                var f = fix
                f.timestamp = Date()
                self.handle(f)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}

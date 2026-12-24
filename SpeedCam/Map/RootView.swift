import MapKit
import os
import SpeedCamCore
import SwiftUI
import UIKit

private let uiLog = Logger(subsystem: "tw.speedcammap.app", category: "ui")

/// 主畫面：全螢幕地圖，上方顯示提醒／導航資訊，下方是速度與操作按鈕。
struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @AppStorage(AppPreferences.bannerCombineStyleKey) private var combineStyle: BannerCombineStyle = BannerCombineStyle.defaultStyle
    @AppStorage(AppPreferences.mapBaseStyleKey) private var storedMapStyle: MapBaseStyle = MapBaseStyle.defaultStyle
    @AppStorage(AppPreferences.speedMotionStyleKey) private var storedMotionStyle: SpeedMotionStyle = SpeedMotionStyle.defaultStyle
    @State private var placeFeedback: String?
    @StateObject private var follow = MapFollowController()
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var selectedCameraID: String?
    @State private var showSearch = false
    @State private var showSettings = false
    @State private var showSpeedPage = ProcessInfo.processInfo.arguments.contains("-speedPage")
    @State private var moreMenu: BottomMenuPage?
    @State private var cameraEditor: UserCameraEditorRequest?
    /// 導航預覽的倒數（秒）；nil 表示沒有倒數。
    @State private var previewCountdown: Int?
    /// 拖動地圖或打開更多選單後，停止自動前進，等使用者按。
    @State private var previewPaused = false
    @State private var reportedComparisonReady = false

    var body: some View {
        GeometryReader { viewport in
            ZStack {
                if showSpeedPage {
                    speedPage
                        .transition(.opacity)
                        .zIndex(1)
                } else {
                    mapPage(in: viewport)
                        .transition(.opacity)
                        .zIndex(0)
                }
            }
        }
        .sheet(isPresented: $showSearch) {
            SearchView()
                .environmentObject(model)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(model)
        }
        .sheet(item: $model.finishedRide) { entry in
            AdaptiveNavigationStack {
                RideDetailScreen(entry: entry, recorder: model.rideRecorder, isDaylight: model.isDaylight)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { model.finishedRide = nil }
                        }
                    }
            }
        }
        .sheet(item: $cameraEditor) { request in
            UserCameraEditorView(request: request,
                cameras: model.database.cameras,
                sections: model.database.sections) { camera in
                try model.saveUserCamera(camera, isNew: request.isNew)
                if request.isNew { model.dismissMapPlace() }
            }
        }
        .alert("需要定位權限", isPresented: Binding(get: { model.authorizationDenied },
                                              set: { if !$0 { model.acknowledgeAuthorizationAlert() } })) {
            Button("前往設定") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("請到「設定 → 隱私權與安全性 → 定位服務」允許「測速地圖」使用你的位置。")
        }
        .onAppear {
            model.setSpeedPageVisible(showSpeedPage)
            uiLog.notice("RootView appeared; search=\(model.initialSearchQuery ?? "-", privacy: .public) region=\(model.initialMapRegion != nil, privacy: .public)")
            if model.demoMode {
                follow.setInitial(region: MKCoordinateRegion(center: CameraStore.demoOrigin.coordinate,
                                                             latitudinalMeters: 2_500, longitudinalMeters: 2_500))
            }
        }
        .task {
            await runPageSwitchTest()
            await SpeechProbe.runIfRequested()
            // 剛啟動時畫面還沒準備好，太早開 sheet 或改地圖範圍會被系統忽略，稍等一下再做（CI 截圖用的啟動參數）。
            guard model.initialSearchQuery != nil || model.initialMapRegion != nil
                    || model.initialPreviewTarget != nil || model.initialShowSettings
                    || model.initialSelectedPlace != nil || model.searchTypingTest != nil
                    || model.mapAppearance.comparison != nil else { return }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            if let mode = model.mapAppearance.comparison {
                let distance: Double
                switch mode {
                case .preview: distance = 5_000
                case .navigation2D: distance = 1_500
                case .navigation3D: distance = 3_800
                }
                follow.preview(cameraCenter: mode == .navigation2D ? MapAppearance.demoSplitCoordinate
                                   : MapAppearance.demoCameraCenter, distance: distance,
                               heading: 180, pitch: mode == .navigation3D ? 55 : 0)
                reportComparisonReady(mode: mode)
                return
            }
            if model.initialShowSettings {
                showSettings = true
            }
            if let target = model.initialPreviewTarget {
                model.beginPreview(to: MapItems.item(name: target.name, coordinate: target.coordinate), subtitle: "")
                uiLog.notice("started navigation preview")
            } else if let place = model.initialSelectedPlace {
                model.selectMapPlace(at: place.coordinate, name: place.name)
                follow.show(region: MKCoordinateRegion(center: place.coordinate,
                                                        latitudinalMeters: 900, longitudinalMeters: 900))
            }
            if let region = model.initialMapRegion {
                follow.show(region: region)
                uiLog.notice("applied initial map region")
            }
            if model.initialSearchQuery != nil || model.searchTypingTest != nil {
                openSearch()
                uiLog.notice("opened search sheet")
            }
        }
        .onChange(of: model.lastFix) { fix in
            if let fix { follow.handle(fix) }
        }
        .onChange(of: model.preview?.key) { _ in
            if model.preview != nil {
                selectedCameraID = nil
                setSpeedPage(false)
            }
            movePreviewCamera()
        }
        .onChange(of: selectedCameraID) { id in
            if id != nil { model.dismissMapPlace() }
        }
        .onChange(of: model.selectedMapPlace?.id) { id in
            placeFeedback = nil
            if id != nil {
                selectedCameraID = nil
                follow.beginPlaceSelection()
                let legacy: Bool
                if #available(iOS 17, *), !LegacySupport.forced { legacy = false } else { legacy = true }
                uiLog.notice("place selection ready legacy=\(legacy, privacy: .public)")
            } else if model.preview == nil {
                follow.endPlaceSelection()
            }
        }
        .task(id: model.preview?.key) {
            await runPreviewTimer()
        }
        .task(id: voiceOverEnabled ? nil : moreMenu) {
            await dismissMoreMenuAfterDelay()
        }
        .task {
            // 沒在巡航、畫面一直開著時，日出日落也要換地圖深淺
            while !Task.isCancelled {
                model.updateDaylight()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    private var speedPage: some View {
        let speed = model.currentSpeedKmh
        let target = model.cameraTarget
        let content = SpeedPageContent(isCruising: model.isCruising, section: model.sectionStatus,
                                       cameraTarget: target, approach: model.sectionApproach,
                                       currentSpeedKmh: speed, settings: model.settings)
        return SpeedPageView(content: content, currentSpeedKmh: speed,
                             motionStyle: SpeedMotionStyle.resolved(stored: storedMotionStyle),
                             vehicleModeName: model.vehicleMode.displayName,
                             symbol: target?.camera.symbolName, rideStart: model.rideStart,
                             statusMessage: model.statusMessage, onMap: { setSpeedPage(false) },
                             onStartCruise: { model.startCruise() }, onRideStart: { model.startRide() },
                             onRideFinish: { model.finishRide() }, onRideDiscard: { model.discardRide() },
                             onCloseMessage: { model.statusMessage = nil })
    }

    private func setSpeedPage(_ visible: Bool) {
        guard visible != showSpeedPage else { return }
        if visible {
            guard model.preview == nil else { return }
            selectedCameraID = nil
            setMoreMenu(nil)
        } else {
            visibleRegion = nil
            follow.recenter(animated: false)
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            showSpeedPage = visible
        }
        model.setSpeedPageVisible(visible)
    }

    /// 量記憶體用（`-switchPages 秒數`）：一直在測速頁和地圖之間切換，看反覆掛載地圖會不會累積。平常立刻返回。
    private func runPageSwitchTest() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-switchPages"), i + 1 < arguments.count,
              let seconds = Double(arguments[i + 1]), (1...60).contains(seconds) else { return }
        var count = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            setSpeedPage(!showSpeedPage)
            count += 1
            uiLog.notice("page switch \(count, privacy: .public)")
        }
    }

    private var showsMapControls: Bool {
        model.selectedMapPlace == nil && model.mapAppearance.comparison == nil
    }

    private func mapPage(in viewport: GeometryProxy) -> some View {
        ZStack(alignment: .bottomTrailing) {
            mapWithControls(in: viewport)
                .allowsHitTesting(moreMenu == nil)
                .accessibilityHidden(moreMenu != nil)
            if let moreMenu {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { setMoreMenu(nil) }
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .transition(.identity)
                    .zIndex(1)
                moreMenuItems(moreMenu)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 64)
                    .transition(reduceMotion ? .opacity : .offset(x: 0, y: 12).combined(with: .opacity))
                    .zIndex(2)
                BottomMoreButton(isOpen: true) { setMoreMenu(nil) }
                    .padding(.trailing, 12)
                    .padding(.bottom, 8)
                    .transition(.identity)
                    .zIndex(3)
            }
        }
    }

    private func mapWithControls(in viewport: GeometryProxy) -> some View {
        ZStack {
            map(topInset: viewport.safeAreaInsets.top)
                .ignoresSafeArea()

            if !isMapDark {
                // App 固定深色外觀，狀態列是白字；淺色地圖上要墊暗才看得到時間和電量。
                LinearGradient(colors: [.black.opacity(0.6), .black.opacity(0.35), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: viewport.safeAreaInsets.top + 12)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            VStack(spacing: 8) {
                TopAlertBanners(progress: model.routeProgress, destination: model.destinationName,
                                section: model.sectionStatus, target: model.bannerTarget,
                                currentSpeed: model.currentSpeedKmh, style: BannerCombineStyle.resolved(stored: combineStyle))
                if let message = model.statusMessage {
                    MessageBanner(text: message) { model.statusMessage = nil }
                }
                Spacer()
                if let preview = model.preview {
                    NavigationPreviewCard(preview: preview, countdown: previewCountdown,
                                          onShowRoute: { model.showRoutePreview() },
                                          onStart: { startPreviewedNavigation() }, onCancel: { cancelPreview() })
                } else {
                    mapCards(height: viewport.size.height)
                    if showsMapControls { recenterRow }
                }
                if showsMapControls { bottomBar }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func mapCards(height: CGFloat) -> some View {
        if let camera = model.quickCameraConfirmation, model.selectedMapPlace == nil,
           selectedCamera == nil, cameraEditor == nil {
            MapCardScrollView(maximumHeight: height * 0.4) {
                QuickCameraConfirmationCard(
                    onSpeedLimit: { limit in
                        cameraAction { try model.setQuickCameraSpeedLimit(limit, id: camera.id) }
                    },
                    onEdit: {
                        model.dismissQuickCameraConfirmation()
                        cameraEditor = UserCameraEditorRequest(camera: camera, isNew: false,
                            canChangeType: true, currentHeading: model.suggestedCameraHeading(at: camera.point))
                    },
                    onUndo: { cameraAction { try model.undoQuickCamera(id: camera.id) } })
            }
        }
        if let place = model.selectedMapPlace {
            MapCardScrollView(maximumHeight: height * 0.65) { mapPlaceCard(place) }
        } else if let camera = selectedCamera {
            MapCardScrollView(maximumHeight: height * 0.65) { cameraDetail(camera) }
        }
    }

    private var bottomBar: some View {
        BottomBar(isCruising: model.isCruising, currentSpeedKmh: model.currentSpeedKmh,
                  speedLimit: model.displayedSpeedLimit, isOverspeed: model.isOverspeed,
                  isPreviewing: model.preview != nil, isNavigating: model.route != nil, isMoreOpen: moreMenu != nil,
                  onSpeedPage: { setSpeedPage(true) }, onStartCruise: { model.startCruise() },
                  onSearch: { openSearch() }, onEndNavigation: { model.endNavigation() },
                  onToggleMore: { setMoreMenu(.actions) })
    }

    private func moreMenuItems(_ page: BottomMenuPage) -> some View {
        BottomMoreMenu(page: page, vehicleMode: model.vehicleMode,
                       canStartRide: model.rideStart == nil && model.preview == nil,
                       onRideStart: {
                           setMoreMenu(nil)
                           model.startRide()
                       }, onVehicleMenu: { setMoreMenu(.vehicles) }, onSelectVehicle: { mode in
                           setMoreMenu(nil)
                           model.vehicleMode = mode
                       }, onSettings: {
                           setMoreMenu(nil)
                           showSettings = true
                       })
    }

    private func setMoreMenu(_ page: BottomMenuPage?) {
        guard page != moreMenu else { return }
        if page != nil, model.preview != nil {
            previewPaused = true
            previewCountdown = nil
        }
        withAnimation(.easeOut(duration: 0.18)) { moreMenu = page }
    }

    @MainActor
    private func dismissMoreMenuAfterDelay() async {
        guard !voiceOverEnabled, let page = moreMenu else { return }
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        guard !Task.isCancelled, !voiceOverEnabled, moreMenu == page else { return }
        setMoreMenu(nil)
    }

    private func openSearch() {
        setMoreMenu(nil)
        showSearch = true
    }

    private func mapPlaceCard(_ place: MapPlaceSelection.Place) -> some View {
        MapPlaceCard(place: place, savedMatches: model.savedPlaces.matches(point: place.point, placeName: place.name),
                     home: model.savedPlaces.home, work: model.savedPlaces.work, feedback: placeFeedback,
                     onSave: { kind in
                         do {
                             try model.savePlace(kind, mapPlace: place)
                             placeFeedback = kind.savedMessage
                         } catch {
                             placeFeedback = nil
                             model.statusMessage = error.localizedDescription
                         }
                     }, onRemoveSaved: { match in
                         model.removeSavedPlace(id: match.id)
                         if let warning = model.savedPlacesWarning {
                             placeFeedback = nil
                             model.statusMessage = warning
                         } else { placeFeedback = "已移除" }
                     }, onStart: { model.previewSelectedMapPlace() }, onAddCamera: {
                         cameraEditor = UserCameraEditorRequest(camera: model.newUserCamera(at: place),
                             isNew: true, canChangeType: true, currentHeading: model.suggestedCameraHeading(at: place.point))
                     }, onClose: { model.dismissMapPlace() })
    }

    // MARK: 導航預覽

    /// 地點階段：鏡頭移到目的地；路線階段：整條路線放進畫面（下方留位置給卡片）。
    private func movePreviewCamera() {
        guard let p = model.preview else {
            previewCountdown = nil
            follow.endPreview()
            return
        }
        switch p.stage {
        case .place:
            follow.preview(region: MKCoordinateRegion(center: p.coordinate, latitudinalMeters: 900, longitudinalMeters: 900))
        case .route:
            guard let route = p.route else { return }
            let r = route.polyline.boundingMapRect
            let padded = r.insetBy(dx: -r.width * 0.25 - 600, dy: -r.height * 0.2 - 600)
            // 卡片蓋住畫面下方約三分之一，往下多留空間
            let rect = MKMapRect(x: padded.minX, y: padded.minY, width: padded.width, height: padded.height + r.height * 0.7 + 800)
            follow.preview(rect: rect)
        }
    }

    private func reportComparisonReady(mode: RouteComparisonMode) {
        guard !reportedComparisonReady else { return }
        reportedComparisonReady = true
        let appearance = model.mapAppearance
        let legacy: Bool
        if #available(iOS 17, *), !LegacySupport.forced { legacy = false } else { legacy = true }
        uiLog.notice("map comparison ready mode=\(mode.rawValue, privacy: .public) style=\(appearance.routeLineStyle.rawValue, privacy: .public) emphasis=\(appearance.emphasis.rawValue, privacy: .public) legacy=\(legacy, privacy: .public) source=demo map=\(mapStyle.rawValue, privacy: .public)")
    }

    /// 地點階段停 3 秒後看路線；路線階段倒數 10 秒後開始導航。
    /// `-previewHold place|route` 停在那個階段（CI 截圖用，拍照指令可能晚十幾秒）。
    private func runPreviewTimer() async {
        let hold = UserDefaults.standard.string(forKey: "previewHold")
        previewPaused = moreMenu != nil
        previewCountdown = nil
        guard !previewPaused, let p = model.preview else { return }
        switch p.stage {
        case .place:
            guard hold != "place" else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, !previewPaused, model.preview?.key == p.key else { return }
            model.showRoutePreview()
        case .route:
            for remaining in stride(from: 10, through: 1, by: -1) {
                previewCountdown = remaining
                guard hold != "route" else { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled || model.preview?.key != p.key { return }
                if previewPaused {
                    previewCountdown = nil
                    return
                }
            }
            startPreviewedNavigation()
        }
    }

    private func startPreviewedNavigation() {
        previewCountdown = nil
        model.confirmPreview()
    }

    private func cancelPreview() {
        previewCountdown = nil
        model.cancelPreview()
    }

    /// 記錄中顯示已經過的時間；右側保留地圖操作。
    private var recenterRow: some View {
        RideControlsRow(rideStart: model.rideStart, toast: follow.toast, hideTrailing: moreMenu != nil,
                        onFinish: { model.finishRide() },
                        onDiscard: { model.discardRide() }) {
            if model.canQuickCaptureCamera, selectedCamera == nil, cameraEditor == nil {
                QuickCameraButton(isEnabled: model.quickCameraCapture.canCapture(at: Date())) {
                    cameraAction { try model.captureCurrentCamera() }
                }
            }
            Button {
                follow.buttonTapped()
            } label: {
                Image(systemName: follow.buttonSymbol)
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 48, height: 48)
                    .background(.regularMaterial, in: Circle())
                    .foregroundStyle(follow.isFollowing ? Color.blue : Color.primary)
                    .shadow(radius: 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(follow.buttonAccessibilityLabel)
        }
    }

    private var selectedCamera: Camera? {
        guard let id = selectedCameraID else { return nil }
        return model.database.cameras.first { $0.id == id }
    }

    private func cameraDetail(_ camera: Camera) -> some View {
        CameraDetailCard(camera: camera, isUserAdded: model.isUserAddedCamera(camera.id),
            isUserModified: model.userCameraEdits.modified[camera.id] != nil,
            onEdit: {
                cameraEditor = UserCameraEditorRequest(camera: camera, isNew: false,
                    canChangeType: model.isUserAddedCamera(camera.id),
                    currentHeading: model.suggestedCameraHeading(at: camera.point))
            },
            onHide: { cameraAction { try model.hideCamera(camera); selectedCameraID = nil } },
            onDelete: { cameraAction { try model.deleteUserCamera(camera.id); selectedCameraID = nil } },
            onRestore: { cameraAction { try model.restoreCamera(camera.id) } },
            onClose: { selectedCameraID = nil })
    }

    private func cameraAction(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            model.statusMessage = "照相點操作失敗：\(error.localizedDescription)"
            uiLog.error("照相點操作失敗：\(error.localizedDescription, privacy: .public)")
        }
    }

    private var visibleCameras: [Camera] {
        // 導航預覽時暫時不畫照相點，避免擋住目的地和路線（預覽結束就恢復）
        if model.preview != nil || model.mapAppearance.comparison != nil { return [] }
        if let region = visibleRegion {
            return model.cameras(in: region)
        }
        // 還沒收到地圖範圍時（剛開啟、尚未拖動），先顯示目前位置周圍 3 公里內的照相點。
        if let fix = model.lastFix {
            return model.cameras(in: MKCoordinateRegion(center: fix.point.coordinate,
                                                        latitudinalMeters: 3_000, longitudinalMeters: 3_000))
        }
        return []
    }

    @ViewBuilder
    private func map(topInset: CGFloat) -> some View {
        if #available(iOS 17, *), !LegacySupport.forced {
            modernMap(topInset: topInset)
        } else {
            legacyMap
        }
    }

    /// iOS 15、16 的地圖，內容和 `modernMap` 一樣。
    private var legacyMap: some View {
        LegacyMapView(cameras: visibleCameras,
                      highlightedCameraID: model.cameraTarget?.camera.id,
                      selectedCameraID: $selectedCameraID,
                      routeLine: legacyRouteLine,
                      traveledLine: traveledLine,
                      appearance: model.mapAppearance,
                      baseStyle: mapStyle,
                      isDark: isMapDark,
                      canSelectPlace: model.canSelectMapPlace,
                      pin: legacyPin,
                      sections: model.sectionOverlays,
                      demoPosition: model.demoMode ? model.lastFix?.point.coordinate : nil,
                      request: follow.legacyRequest,
                      onSelectPlace: { coordinate, name in
                          model.selectMapPlace(at: coordinate, name: name)
                      },
                      onRegionChange: { region in
                          visibleRegion = region
                          model.requestRoadSnapping(near: GeoPoint(lat: region.center.latitude,
                                                                   lon: region.center.longitude))
                      },
                      onUserInteraction: {
                          follow.userMovedMap()
                          if model.preview != nil { previewPaused = true }
                      })
    }

    private var legacyRouteLine: LegacyMapView.RouteLine? {
        if let mode = model.mapAppearance.comparison {
            return LegacyMapView.RouteLine(polyline: MapAppearance.demoPolyline, isPreview: mode == .preview)
        }
        if let p = model.preview {
            guard p.stage == .route, let route = p.route else { return nil }
            return LegacyMapView.RouteLine(polyline: route.polyline, isPreview: true)
        }
        guard let route = model.route else { return nil }
        return LegacyMapView.RouteLine(polyline: route.polyline, isPreview: false)
    }

    /// 目前使用的底圖樣式：設定值，CI 可用 `-mapStyle` 暫時覆寫。
    private var mapStyle: MapBaseStyle { MapBaseStyle.resolved(stored: storedMapStyle) }
    private var isMapDark: Bool { mapStyle.isDark(daylight: model.isDaylight) }

    /// 導航中已經走過的路段（灰色）；預覽路線不畫。
    private var traveledLine: MKPolyline? {
        if let mode = model.mapAppearance.comparison {
            return mode.showsTraveled ? MapAppearance.demoTraveledPolyline : nil
        }
        guard model.preview == nil, model.route != nil else { return nil }
        return model.traveledRoute
    }

    private var legacyPin: LegacyMapView.Pin? {
        if let p = model.preview {
            return LegacyMapView.Pin(title: p.name, latitude: p.coordinate.latitude,
                                     longitude: p.coordinate.longitude, usesFlag: false)
        }
        if let place = model.selectedMapPlace {
            return LegacyMapView.Pin(title: place.name, latitude: place.point.lat,
                                     longitude: place.point.lon, usesFlag: false)
        }
        guard let destination = model.destinationCoordinate else { return nil }
        return LegacyMapView.Pin(title: model.destinationName ?? "目的地", latitude: destination.latitude,
                                 longitude: destination.longitude, usesFlag: true)
    }

    @available(iOS 17, *)
    private func modernMap(topInset: CGFloat) -> some View {
        ModernMapView(model: model, follow: follow, cameras: visibleCameras, selectedCameraID: $selectedCameraID,
                      baseStyle: mapStyle, isDark: isMapDark, traveledLine: traveledLine,
                      topInset: topInset,
                      onRegionChange: { region in
                          visibleRegion = region
                          model.requestRoadSnapping(near: GeoPoint(lat: region.center.latitude, lon: region.center.longitude))
                      },
                      onUserInteraction: {
                          follow.userMovedMap()
                          if model.preview != nil { previewPaused = true }
                      })
    }
}

// MARK: - 地圖標記

struct CameraMarker: View {
    let camera: Camera
    var highlighted = false

    var body: some View {
        ZStack {
            Circle()
                .fill(color)
                .frame(width: highlighted ? 38 : 28, height: highlighted ? 38 : 28)
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .shadow(radius: 2)
            Image(systemName: camera.symbolName)
                .font(.system(size: highlighted ? 18 : 13, weight: .bold))
                .foregroundStyle(Self.symbolColor(for: camera.type))
        }
        .overlay {
            if let heading = camera.heading {
                // 小三角形指出取締方向（以標記中心旋轉）
                Image(systemName: "arrowtriangle.up.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.white)
                    // 淺色地圖上白色三角形要有深色邊才看得到
                    .shadow(color: .black.opacity(0.9), radius: 1)
                    .offset(y: highlighted ? -25 : -20)
                    .rotationEffect(.degrees(heading))
            }
        }
    }

    private var color: Color { Self.color(for: camera.type) }

    static func symbolColor(for type: CameraType) -> Color {
        switch type {
        case .tech, .mobile, .noise: return .black
        default: return .white
        }
    }

    static func color(for type: CameraType) -> Color {
        switch type {
        case .fixed: return .red
        case .redLight: return .orange
        case .redLightSpeed: return .pink
        case .section: return .purple
        case .tech, .mobile, .noise: return .yellow
        }
    }
}

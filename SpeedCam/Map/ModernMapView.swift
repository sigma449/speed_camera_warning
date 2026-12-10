import MapKit
import SpeedCamCore
import SwiftUI

/// MapFeature 與 MapProxy 都留在 iOS 17 以上的型別，舊系統不儲存它們。
@available(iOS 17, *)
struct ModernMapView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var follow: MapFollowController
    let cameras: [Camera]
    @Binding var selectedCameraID: String?
    let baseStyle: MapBaseStyle
    /// 底圖深淺由地圖樣式決定，不跟著整個 App 的深色外觀。
    let isDark: Bool
    /// 導航中已經走過的路段，灰色蓋在藍線上。
    let traveledLine: MKPolyline?
    /// 狀態列高度：地圖畫到螢幕最上緣，指南針要自己避開。
    let topInset: CGFloat
    let onRegionChange: (MKCoordinateRegion) -> Void
    let onUserInteraction: () -> Void
    @State private var selectedFeature: MapFeature?
    @State private var touchLocation: CGPoint?
    /// 鏡頭一直在動，只讓指南針自己更新；這裡故意不觀察它，免得每一格都重畫整張地圖。
    @State private var cameraReading = MapCameraReading()

    var body: some View {
        MapReader { proxy in
            Map(position: $follow.position, selection: $selectedFeature) {
                content
            }
            .mapStyle(mapStyle)
            // 目前位置的圓點跟著 tint，不設定會變成 App 的強調色（黃色），在淺色地圖上看不清楚
            .tint(.blue)
            // 內建指南針會疊到狀態列的電池；MapCompass(scope:) 移到外面後 iOS 26 截圖又看不到，所以自己畫
            .mapControls { MapScaleView() }
            .environment(\.colorScheme, isDark ? .dark : .light)
            .mapFeatureSelectionDisabled { _ in !model.canSelectMapPlace }
            .simultaneousGesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if touchLocation == nil { touchLocation = value.startLocation }
                }
                .onEnded { _ in touchLocation = nil })
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.6, maximumDistance: 12)
                .onEnded { recognized in
                    if recognized, let location = touchLocation { selectPlace(at: location, in: proxy) }
                })
            .onChange(of: selectedFeature) { feature in
                guard let feature else { return }
                selectedFeature = nil
                guard model.canSelectMapPlace else { return }
                model.selectMapPlace(at: feature.coordinate, name: feature.title)
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                cameraReading.update(context.camera)
                onRegionChange(context.region)
            }
            .onMapCameraChange(frequency: .continuous) { context in
                cameraReading.update(context.camera)
                if follow.position.positionedByUser { onUserInteraction() }
            }
            .onChange(of: follow.position.positionedByUser) { byUser in
                if byUser { onUserInteraction() }
            }
            .overlay(alignment: .topTrailing) {
                MapCompassButton(reading: cameraReading) {
                    guard let camera = cameraReading.camera else { return }
                    onUserInteraction()
                    follow.faceNorth(from: camera)
                }
                .padding(.trailing, 12)
                .padding(.top, topInset + 8)
            }
        }
    }

    private var mapStyle: MapStyle {
        let emphasis: MapStyle.StandardEmphasis = model.mapAppearance.emphasis == .muted ? .muted : .automatic
        guard baseStyle.focusesOnRoads else {
            return .standard(emphasis: emphasis, pointsOfInterest: .all, showsTraffic: true)
        }
        // 平面（不畫 3D 建物與地形）、只留少數地標，讓道路本身和導航線最顯眼。
        return .standard(elevation: .flat, emphasis: emphasis,
                         pointsOfInterest: .including(MapBaseStyle.keptPlaceCategories), showsTraffic: true)
    }

    @MapContentBuilder
    private var content: some MapContent {
        UserAnnotation()
        ForEach(cameras) { camera in
            Annotation(camera.type.displayName, coordinate: camera.coordinate, anchor: .center) {
                Button {
                    model.dismissMapPlace()
                    selectedCameraID = camera.id
                } label: {
                    CameraMarker(camera: camera, highlighted: model.cameraTarget?.camera.id == camera.id)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(camera.displayTypeName)，\(camera.shortAddress)")
            }
            .annotationTitles(.hidden)
        }
        ForEach(model.sectionOverlays) { section in
            MapPolyline(coordinates: section.displayPath.map(\.coordinate))
                .stroke(Color.orange.opacity(0.75),
                        style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round, dash: [10, 7]))
        }
        if let mode = model.mapAppearance.comparison {
            routeContent(MapAppearance.demoPolyline, isPreview: mode == .preview)
        } else if let route = model.route {
            routeContent(route.polyline, isPreview: false)
        }
        if let traveledLine {
            MapPolyline(traveledLine)
                .stroke(Color(RouteLineStyle.traveledColor),
                        style: StrokeStyle(lineWidth: RouteLineStyle.lineWidth(isPreview: false),
                                           lineCap: .round, lineJoin: .round))
        }
        if let preview = model.preview {
            if preview.stage == .route, let route = preview.route {
                routeContent(route.polyline, isPreview: true)
            }
            Marker(preview.name, coordinate: preview.coordinate).tint(.red)
        } else if let place = model.selectedMapPlace {
            Marker(place.name, coordinate: place.point.coordinate).tint(.red)
        } else if let destination = model.destinationCoordinate {
            Marker(model.destinationName ?? "目的地", systemImage: "flag.checkered", coordinate: destination).tint(.red)
        }
        if model.demoMode, let fix = model.lastFix {
            Annotation("目前位置", coordinate: fix.point.coordinate, anchor: .center) {
                Image(systemName: "location.north.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.white, .blue)
            }
            .annotationTitles(.hidden)
        }
    }

    @MapContentBuilder
    private func routeContent(_ polyline: MKPolyline, isPreview: Bool) -> some MapContent {
        let width = RouteLineStyle.lineWidth(isPreview: isPreview)
        if let color = model.mapAppearance.routeLineStyle.casingColor {
            MapPolyline(polyline)
                .stroke(Color(color), style: StrokeStyle(lineWidth: width + 6, lineCap: .round, lineJoin: .round))
        }
        if isPreview {
            MapPolyline(polyline)
                .stroke(.blue.opacity(0.85), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        } else {
            MapPolyline(polyline).stroke(.blue, lineWidth: width)
        }
    }

    private func selectPlace(at location: CGPoint, in proxy: MapProxy) {
        guard model.canSelectMapPlace else { return }
        for camera in cameras {
            if let point = proxy.convert(camera.coordinate, to: .local),
               abs(point.x - location.x) <= 22, abs(point.y - location.y) <= 22 {
                model.dismissMapPlace()
                selectedCameraID = camera.id
                return
            }
        }
        if let coordinate = proxy.convert(location, from: .local) {
            model.selectMapPlace(at: coordinate)
        }
    }
}

/// 目前鏡頭的方向。只有整數度數變了才通知，避免鏡頭移動時一直重畫。
@available(iOS 17, *)
final class MapCameraReading: ObservableObject {
    /// 畫面正上方的方位，0（北）到 359。
    @Published private(set) var heading = 0
    private(set) var camera: MapCamera?

    func update(_ camera: MapCamera) {
        guard camera.heading.isFinite else { return }
        self.camera = camera
        let degrees = (Int(camera.heading.rounded()) % 360 + 360) % 360
        if degrees != heading { heading = degrees }
    }
}

/// 指南針：地圖不是北方朝上時才出現，按一下轉回北方朝上。
@available(iOS 17, *)
private struct MapCompassButton: View {
    @ObservedObject var reading: MapCameraReading
    let action: () -> Void

    var body: some View {
        if reading.heading != 0 {
            Button(action: action) {
                VStack(spacing: 1) {
                    Image(systemName: "arrowtriangle.up.fill").font(.system(size: 10))
                    Text("北").font(.system(size: 15, weight: .bold))
                }
                .foregroundColor(.white)
                .rotationEffect(.degrees(-Double(reading.heading)))
                .frame(width: 44, height: 44)
                .background(Color.black.opacity(0.8), in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("地圖轉回北方朝上")
        }
    }
}

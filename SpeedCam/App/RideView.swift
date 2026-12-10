import MapKit
import SpeedCamCore
import SwiftUI

/// 主畫面左下的「記錄」按鈕。記錄中顯示經過時間，按了先確認才結束。
/// 底色固定黑色：紅底留給超速。
struct RideRecordButton: View {
    let start: Date?
    let onStart: () -> Void
    let onFinish: () -> Void
    let onDiscard: () -> Void
    @State private var confirmEnd = false

    var body: some View {
        Button {
            if start == nil { onStart() } else { confirmEnd = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: start == nil ? "record.circle" : "stop.fill")
                    .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.38))
                if let start {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        Text(RideLog.clock(context.date.timeIntervalSince(start))).monospacedDigit()
                    }
                } else {
                    Text("記錄")
                }
            }
            .font(.system(size: 18, weight: .bold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(Color.black.opacity(0.8), in: Capsule())
            .foregroundStyle(.white)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(start == nil ? "開始記錄路線" : "結束記錄路線")
        .confirmationDialog("結束這次記錄？", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("結束並儲存", action: onFinish)
            Button("刪除這次記錄", role: .destructive, action: onDiscard)
            Button("繼續記錄", role: .cancel) {}
        }
    }
}

/// 一趟的地圖和數字。
struct RideDetailView: View {
    let summary: RideSummary
    /// nil 表示還在讀取。
    let path: [CLLocationCoordinate2D]?
    let isMapDark: Bool
    @Environment(\.sizeCategory) private var textSize

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let path {
                    RideMap(path: path, isDark: isMapDark)
                } else {
                    ProgressView("讀取路線").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 260)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(Self.dates.string(from: summary.start, to: summary.end))
                        .font(.subheadline)
                    topSpeed
                    grid(columns: 2) {
                        cell("總時間", RideLog.clock(summary.duration))
                        cell("行進時間", RideLog.clock(summary.movingSeconds))
                        cell("距離", Self.distance(summary.distanceMeters))
                        cell("行進中平均", summary.averageMovingSpeedKmh.map { "\(Int($0.rounded())) km/h" } ?? "－")
                    }
                    Text("G 值（估計）").font(.headline).padding(.top, 4)
                    grid(columns: 3) {
                        cell("加速最大", Self.force(summary.maxAccelerationG))
                        cell("煞車最大", Self.force(summary.maxBrakingG))
                        cell("過彎最大", Self.force(summary.maxCorneringG))
                    }
                    Text("G 值由 GPS 的車速和方向變化推算，是約 3 秒的平均，瞬間急煞會偏低，僅供參考。")
                        .font(.footnote)
                        .foregroundStyle(BannerStyle.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var topSpeed: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("最高車速").font(.subheadline).foregroundStyle(BannerStyle.secondaryText)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(Int(summary.maxSpeedKmh.rounded()))")
                    .font(.system(size: 56, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                Text("km/h").font(.title3.weight(.semibold))
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// 放大字時一格一列，數字才不會被截斷。
    private func grid<Content: View>(columns: Int, @ViewBuilder content: () -> Content) -> some View {
        let count = textSize.isAccessibilityCategory ? 1 : columns
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: count), spacing: 8,
                         content: content)
    }

    private func cell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote).foregroundStyle(BannerStyle.secondaryText)
            Text(value).font(.title3.weight(.bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(UIColor.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    static func distance(_ meters: Double) -> String {
        meters < 1_000 ? "\(Int(meters.rounded())) 公尺" : String(format: "%.1f 公里", meters / 1_000)
    }

    private static func force(_ value: Double?) -> String {
        value.map { String(format: "%.1f G", $0) } ?? "－"
    }

    private static let dates: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.locale = Locale(identifier: "zh_Hant_TW")
        formatter.dateTemplate = "yyyyMdEHmm"
        return formatter
    }()
}

/// 讀檔後顯示一趟；主畫面剛結束的記錄和設定的清單共用。
struct RideDetailScreen: View {
    let entry: RideEntry
    let recorder: RideRecorder
    let isDaylight: Bool
    @AppStorage(AppPreferences.mapBaseStyleKey) private var mapStyle = MapBaseStyle.defaultStyle
    @State private var path: [CLLocationCoordinate2D]?
    @State private var errorMessage: String?

    var body: some View {
        RideDetailView(summary: entry.summary, path: path,
                       isMapDark: MapBaseStyle.resolved(stored: mapStyle).isDark(daylight: isDaylight))
            .navigationTitle("路線記錄")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                do {
                    path = try await recorder.points(of: entry).map(\.point.coordinate)
                } catch {
                    path = []
                    errorMessage = error.localizedDescription
                }
            }
            .alert("讀不到這趟的路線", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
    }
}

/// 設定 →「路線記錄」。
struct RideListView: View {
    let recorder: RideRecorder
    let isDaylight: Bool
    @State private var entries: [RideEntry]?
    @State private var unreadable = 0
    @State private var revision = 0
    @State private var errorMessage: String?

    var body: some View {
        RideList(entries: entries, unreadable: unreadable, onDelete: { entry in
            Task {
                do { try await recorder.delete(entry) }
                catch { errorMessage = error.localizedDescription }
            }
        }, destination: { RideDetailScreen(entry: $0, recorder: recorder, isDaylight: isDaylight) })
        .onReceive(recorder.changes) { _ in revision += 1 }
        .task(id: revision) {
            do {
                let result = try await recorder.list()
                guard !Task.isCancelled else { return }
                entries = result.entries
                unreadable = result.unreadable
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
        .alert("路線記錄操作失敗", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }
}

private struct RideList<Destination: View>: View {
    let entries: [RideEntry]?
    let unreadable: Int
    let onDelete: (RideEntry) -> Void
    @ViewBuilder let destination: (RideEntry) -> Destination

    private static var date: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }

    var body: some View {
        Form {
            Section {
                if let entries {
                    if entries.isEmpty {
                        Text("還沒有記錄。在主畫面按「記錄」就會開始。")
                    }
                    ForEach(entries) { entry in
                        NavigationLink { destination(entry) } label: { row(entry.summary) }
                            .swipeActions(allowsFullSwipe: false) {
                                Button("刪除", role: .destructive) { onDelete(entry) }
                            }
                    }
                } else {
                    ProgressView("讀取路線記錄")
                }
                if unreadable > 0 {
                    Text("有 \(unreadable) 趟暫時讀不到，檔案仍保留在手機裡。")
                }
            } footer: {
                Text("路線只存在這支手機，不會上傳。往左滑可以刪除，刪除後無法復原。")
            }
        }
        .navigationTitle("路線記錄")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ summary: RideSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.date.string(from: summary.start)).font(.headline)
            Text("\(RideDetailView.distance(summary.distanceMeters))・\(RideLog.clock(summary.duration))・最高 \(Int(summary.maxSpeedKmh.rounded())) km/h")
                .font(.subheadline)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 44)
    }
}

/// 整條路線放進畫面，起點綠、終點紅。iOS 15 起共用 MKMapView。
private struct RideMap: UIViewRepresentable {
    let path: [CLLocationCoordinate2D]
    let isDark: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Container {
        let container = Container()
        let map = container.map
        map.delegate = context.coordinator
        map.pointOfInterestFilter = MKPointOfInterestFilter(including: MapBaseStyle.keptPlaceCategories)
        if let first = path.first, let last = path.last {
            let line = MKPolyline(coordinates: path, count: path.count)
            map.addOverlay(line)
            map.addAnnotations([End(title: "起點", coordinate: first), End(title: "終點", coordinate: last)])
            container.route = line.boundingMapRect
        }
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        container.map.overrideUserInterfaceStyle = isDark ? .dark : .light
    }

    /// 等有實際大小才縮放，否則會用 0×0 算出錯的範圍。
    final class Container: UIView {
        let map = MKMapView()
        var route: MKMapRect? { didSet { fitted = false; setNeedsLayout() } }
        private var fitted = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(map)
        }

        required init?(coder: NSCoder) { fatalError("只由程式建立") }

        override func layoutSubviews() {
            super.layoutSubviews()
            map.frame = bounds
            guard !fitted, let route, bounds.width > 0, bounds.height > 0 else { return }
            fitted = true
            // 很短的路線也至少顯示約 300 公尺寬
            let minimum = 300 * MKMapPointsPerMeterAtLatitude(MKMapPoint(x: route.midX, y: route.midY).coordinate.latitude)
            let rect = route.insetBy(dx: -max(0, minimum - route.width) / 2, dy: -max(0, minimum - route.height) / 2)
            map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 48, left: 32, bottom: 24, right: 32), animated: false)
        }
    }

    private final class End: NSObject, MKAnnotation {
        let title: String?
        let coordinate: CLLocationCoordinate2D

        init(title: String, coordinate: CLLocationCoordinate2D) {
            self.title = title
            self.coordinate = coordinate
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = .systemBlue
            renderer.lineWidth = 5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let end = annotation as? End else { return nil }
            let view = MKMarkerAnnotationView(annotation: end, reuseIdentifier: nil)
            let isStart = end.title == "起點"
            view.markerTintColor = isStart ? .systemGreen : .systemRed
            view.glyphText = isStart ? "起" : "終"
            view.titleVisibility = .hidden
            view.displayPriority = .required
            return view
        }
    }
}

/// CI 截圖：純記憶體示例，不讀寫 `Rides`，不開始巡航。
struct RideGalleryView: View {
    private static let scenario: String = {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.firstIndex(of: "-galleryRide").flatMap { arguments.dropFirst($0 + 1).first } ?? ""
    }()

    private static let samples: [RideEntry] = {
        let start = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .current,
                                   year: 2026, month: 12, day: 6, hour: 7, minute: 40).date!
        return [
            RideEntry(url: URL(fileURLWithPath: "/sample-a.csv"), summary: RideSummary(
                start: start, end: start.addingTimeInterval(5_530), distanceMeters: 77_240, movingSeconds: 4_310,
                maxSpeedKmh: 92.4, maxAccelerationG: 0.43, maxBrakingG: 0.36, maxCorneringG: 0.71)),
            RideEntry(url: URL(fileURLWithPath: "/sample-b.csv"), summary: RideSummary(
                start: start.addingTimeInterval(-86_400), end: start.addingTimeInterval(-86_400 + 154),
                distanceMeters: 640, movingSeconds: 96, maxSpeedKmh: 38)),
        ]
    }()

    var body: some View {
        AdaptiveNavigationStack {
            switch Self.scenario {
            case "button", "recording": mainScreen
            case "summary":
                RideDetailView(summary: Self.samples[0].summary, path: MapItems.coordinates(of: MapAppearance.demoPolyline)
                    .map(\.coordinate), isMapDark: false)
                    .navigationTitle("路線記錄")
                    .navigationBarTitleDisplayMode(.inline)
            case "list", "empty":
                RideList(entries: Self.scenario == "list" ? Self.samples : [], unreadable: 0, onDelete: { _ in },
                         destination: { RideDetailView(summary: $0.summary, path: [], isMapDark: false) })
            default: Text("無效的路線記錄 gallery 情境：\(Self.scenario)")
            }
        }
        .frame(maxWidth: 375)
        .frame(maxWidth: .infinity)
    }

    /// 底部操作區在淺色地圖上的樣子：左邊記錄、右邊既有按鈕和切換提示。
    private var mainScreen: some View {
        VStack(spacing: 8) {
            Spacer()
            RideControlsRow(rideStart: Self.scenario == "recording" ? Date().addingTimeInterval(-3_723) : nil,
                            toast: "行進方向朝上", onStart: {}, onFinish: {}, onDiscard: {}) {
                QuickCameraButton(isEnabled: true) {}
                Image(systemName: "location.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 48, height: 48)
                    .background(.regularMaterial, in: Circle())
                    .foregroundStyle(.blue)
            }
            BottomBar(showSearch: .constant(false), showSettings: .constant(false))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .background { Color(white: 0.9).ignoresSafeArea() }
        .navigationBarHidden(true)
    }
}

/// 地圖下方的一列：左邊「記錄」，右邊直排按鈕，中間短暫提示。
struct RideControlsRow<Trailing: View>: View {
    let rideStart: Date?
    let toast: String?
    let onStart: () -> Void
    let onFinish: () -> Void
    let onDiscard: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            RideRecordButton(start: rideStart, onStart: onStart, onFinish: onFinish, onDiscard: onDiscard)
            Spacer(minLength: 0)
            if let toast {
                Text(toast)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .transition(.opacity)
            }
            VStack(spacing: 8) { trailing() }
        }
    }
}

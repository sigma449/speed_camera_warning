import SpeedCamCore
import SwiftUI

struct SpeedPageGalleryView: View {
    let scenario: String
    @State private var motionStyle = SpeedMotionStyle.resolved(stored: .defaultStyle)

    var body: some View {
        if scenario == "motion-settings" {
            AdaptiveNavigationStack {
                Form { SpeedMotionSettings(selection: $motionStyle) }
                    .navigationTitle("設定")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .frame(maxWidth: 375)
            .frame(maxWidth: .infinity)
        } else if let sample = Self.sample(for: scenario) {
            SpeedPageView(content: sample.content, currentSpeedKmh: sample.speed, motionStyle: motionStyle,
                          vehicleModeName: VehicleMode.car.displayName,
                          symbol: sample.symbol, rideStart: nil, statusMessage: nil,
                          onMap: {}, onStartCruise: {}, onRideStart: {}, onRideFinish: {}, onRideDiscard: {}, onCloseMessage: {})
                .frame(maxWidth: 375)
                .frame(maxWidth: .infinity)
                .background {
                    (sample.content.isOverspeed ? BannerStyle.overspeed : BannerStyle.dark).ignoresSafeArea()
                }
        } else {
            Text("無效的測速頁示例：\(scenario)")
        }
    }

    private struct Sample {
        let speed: Int
        let content: SpeedPageContent
        let symbol: String?

        init(speed: Int, cruising: Bool = true, target: CameraTarget? = nil,
             section: SectionStatus? = nil, approach: SectionApproach? = nil) {
            self.speed = speed
            content = SpeedPageContent(isCruising: cruising, section: section, cameraTarget: target, approach: approach,
                                       currentSpeedKmh: speed, settings: AlertSettings())
            symbol = target?.camera.symbolName
        }
    }

    private static func sample(for scenario: String) -> Sample? {
        let camera = Camera(id: "fixed", type: .fixed, lat: 25.012, lon: 121.536, speedLimit: 50,
                            address: "羅斯福路四段（往公館）", level: .surface)
        switch scenario {
        case "stopped":
            return Sample(speed: 0, cruising: false)
        case "cruise":
            return Sample(speed: 62)
        case "parked":
            return Sample(speed: 0)
        case "ahead":
            return Sample(speed: 48, target: CameraTarget(camera: camera, distance: 430, phase: .approaching, isOverspeed: false))
        case "camera":
            return Sample(speed: 48, target: CameraTarget(camera: camera, distance: 280, phase: .pre, isOverspeed: false))
        case "overspeed":
            return Sample(speed: 62, target: CameraTarget(camera: camera, distance: 90, phase: .near, isOverspeed: true))
        case "tech":
            let tech = Camera(id: "tech", type: .tech, lat: 25.03, lon: 121.53,
                              enforcementItems: "闖紅燈、未停讓行人、占用機車停等區、違規轉彎、未依車道行駛、違規停車")
            return Sample(speed: 48, target: CameraTarget(camera: tech, distance: 270, phase: .pre, isOverspeed: false))
        case "section", "section-fast", "zero", "approach":
            let fast = scenario == "section-fast"
            let section = SpeedSection(id: "section", name: "台64線八里新店快速道路五股交流道至三重交流道區間測速起點",
                                       start: GeoPoint(lat: 25.073, lon: 121.44), end: GeoPoint(lat: 25.06, lon: 121.47),
                                       lengthMeters: 3_800, speedLimit: 60, lengthEstimated: fast)
            if scenario == "approach" {
                return Sample(speed: 62, approach: SectionApproach(section: section, distance: 280))
            }
            let remaining: Double = scenario == "zero" ? 0 : 53
            let start = Date(timeIntervalSince1970: 0)
            let status = SectionStatus(section: section, startTime: start, elapsed: 200 - remaining,
                                       minimumSeconds: 200, remainingSeconds: remaining, earliestExit: start.addingTimeInterval(200),
                                       traveledMeters: 2_700, remainingMeters: 1_100, averageKmh: 60,
                                       suggestedMaxKmh: 70, effectiveLimitKmh: 70, isOverspeed: fast)
            return Sample(speed: fast ? 105 : 62, section: status)
        default:
            return nil
        }
    }
}

struct BottomControlsGalleryView: View {
    let scenario: String

    private enum Sample: String, Identifiable {
        case cruise, recording, navigating, stopped, more, vehicles

        var id: String { rawValue }
        var title: String {
            switch self {
            case .cruise: return "平常"
            case .recording: return "記錄中"
            case .navigating: return "導航中超速"
            case .stopped: return "沒在巡航"
            case .more: return "更多"
            case .vehicles: return "選車種"
            }
        }

        var menu: BottomMenuPage? {
            switch self {
            case .more: return .actions
            case .vehicles: return .vehicles
            default: return nil
            }
        }
    }

    var body: some View {
        GeometryReader { viewport in
            if scenario == "idle" || scenario == "more" {
                gallery(width: min(375, viewport.size.width), height: viewport.size.height)
            } else {
                Text("無效的下排按鈕示例：\(scenario)").foregroundStyle(.black)
            }
        }
        .background { Color(white: 0.9).ignoresSafeArea() }
    }

    private func gallery(width: CGFloat, height: CGFloat) -> some View {
        let samples: [Sample] = scenario == "idle" ? [.cruise, .recording, .navigating, .stopped] : [.more, .vehicles]
        let sampleHeight: CGFloat = scenario == "idle" ? 210 : 252
        let spacing: CGFloat = 6
        let scale = min(1, max(0, (height - spacing * CGFloat(samples.count + 1)) / (sampleHeight * CGFloat(samples.count))))
        return VStack(spacing: spacing) {
            ForEach(samples) { sample in
                example(sample)
                    .frame(width: width, height: sampleHeight)
                    .background(Color(white: 0.83), in: RoundedRectangle(cornerRadius: 12))
                    .scaleEffect(scale)
                    .frame(height: sampleHeight * scale)
            }
        }
        .padding(.vertical, spacing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func example(_ sample: Sample) -> some View {
        let menu = sample.menu
        return ZStack(alignment: .bottomTrailing) {
            Text(sample.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            VStack(spacing: 8) {
                RideControlsRow(rideStart: sample == .recording ? Date(timeIntervalSince1970: 0) : nil,
                                toast: sample == .recording ? "行進方向朝上" : nil,
                                hideTrailing: menu != nil, displayTime: Date(timeIntervalSince1970: 3_723),
                                onFinish: {}, onDiscard: {}) {
                    QuickCameraButton(isEnabled: true) {}
                    Image(systemName: "location.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 48, height: 48)
                        .background(.regularMaterial, in: Circle())
                        .foregroundStyle(.blue)
                        .accessibilityLabel("回到目前位置")
                }
                BottomBar(isCruising: sample != .stopped, currentSpeedKmh: sample == .navigating ? 105 : 48,
                          speedLimit: sample == .navigating ? 100 : 50, isOverspeed: sample == .navigating,
                          isNavigating: sample == .navigating, isMoreOpen: menu != nil,
                          onSpeedPage: {}, onStartCruise: {}, onSearch: {}, onEndNavigation: {}, onToggleMore: {})
            }

            if let menu {
                VStack(alignment: .trailing, spacing: 8) {
                    BottomMoreMenu(page: menu, vehicleMode: menu == .vehicles ? .motorcycleRedYellow : .car,
                                   canStartRide: true, onRideStart: {}, onVehicleMenu: {}, onSelectVehicle: { _ in },
                                   onSettings: {})
                    BottomMoreButton(isOpen: true) {}
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

import SpeedCamCore
import SwiftUI

struct BottomBar: View {
    let isCruising: Bool
    let currentSpeedKmh: Int
    let speedLimit: Int?
    let isOverspeed: Bool
    var isPreviewing = false
    var isNavigating = false
    var isMoreOpen = false
    let onSpeedPage: () -> Void
    let onStartCruise: () -> Void
    let onSearch: () -> Void
    let onEndNavigation: () -> Void
    let onToggleMore: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            leadingControl
                .layoutPriority(1)
            Spacer(minLength: 0)
            if isNavigating {
                BottomCircleButton(symbol: "xmark", title: "結束導航", tint: .red.opacity(0.9), action: onEndNavigation)
            } else {
                BottomCircleButton(symbol: "magnifyingglass", title: "搜尋目的地", tint: .blue.opacity(0.9), action: onSearch)
            }
            BottomMoreButton(isOpen: false, action: onToggleMore)
                .opacity(isMoreOpen ? 0 : 1)
                .allowsHitTesting(!isMoreOpen)
                .accessibilityHidden(isMoreOpen)
        }
    }

    @ViewBuilder
    private var leadingControl: some View {
        if !isCruising {
            BottomPillButton(title: "開始巡航", symbol: "play.fill", tint: BannerStyle.good, action: onStartCruise)
        } else if isPreviewing {
            speedChip
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(speedLabel)
        } else {
            Button(action: onSpeedPage) { speedChip }
                .buttonStyle(.plain)
                .accessibilityLabel("\(speedLabel)，打開測速頁")
        }
    }

    private var speedLabel: String {
        "目前時速 \(currentSpeedKmh) 公里" + (speedLimit.map { "，速限 \($0)" } ?? "")
    }

    private var speedChip: some View {
        HStack(spacing: 8) {
            VStack(spacing: -2) {
                Text("\(currentSpeedKmh)")
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                Text("km/h").font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            if let speedLimit {
                SpeedLimitSign(limit: speedLimit, size: 40)
            }
            if !isPreviewing {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 16, weight: .semibold))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isOverspeed ? BannerStyle.overspeed : Color.black.opacity(0.8), in: Capsule())
        .foregroundStyle(.white)
        .contentShape(Capsule())
    }
}

enum BottomMenuPage: Equatable {
    case actions, vehicles
}

struct BottomMoreMenu: View {
    let page: BottomMenuPage
    let vehicleMode: VehicleMode
    let canStartRide: Bool
    let onRideStart: () -> Void
    let onVehicleMenu: () -> Void
    let onSelectVehicle: (VehicleMode) -> Void
    let onSettings: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            switch page {
            case .actions:
                if canStartRide {
                    BottomPillButton(title: "記錄路線", symbol: "record.circle", tint: .black,
                                     iconTint: Color(red: 1, green: 0.42, blue: 0.38), action: onRideStart)
                }
                BottomPillButton(title: "車種：\(vehicleMode.displayName)", symbol: vehicleSymbol(vehicleMode),
                                 tint: .black, action: onVehicleMenu)
                BottomPillButton(title: "設定", symbol: "gearshape.fill", tint: .black, action: onSettings)
            case .vehicles:
                ForEach(VehicleMode.allCases, id: \.self) { mode in
                    // 只放車種名稱：加上「只走平面道路」會長到蓋住左下的車速，規則在設定頁說明。
                    BottomPillButton(title: mode.displayName, symbol: vehicleSymbol(mode), tint: .black,
                                     isSelected: mode == vehicleMode) { onSelectVehicle(mode) }
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func vehicleSymbol(_ mode: VehicleMode) -> String {
        mode.isMotorcycle ? Symbols.motorcycle : "car.fill"
    }
}

struct BottomPillButton: View {
    let title: String
    let symbol: String
    let tint: Color
    var iconTint = Color.white
    var isSelected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(iconTint)
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if isSelected {
                    Image(systemName: "checkmark")
                }
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(tint, in: Capsule())
            .foregroundStyle(.white)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct BottomMoreButton: View {
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        BottomCircleButton(symbol: isOpen ? "xmark" : "ellipsis", title: isOpen ? "收起" : "更多",
                           tint: Color(white: 0.27), action: action)
    }
}

private struct BottomCircleButton: View {
    let symbol: String
    let title: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .bold))
                .frame(width: 48, height: 48)
                .background(tint, in: Circle())
                .foregroundStyle(.white)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct RideControlsRow<Trailing: View>: View {
    let rideStart: Date?
    let toast: String?
    var hideTrailing = false
    var displayTime: Date?
    let onFinish: () -> Void
    let onDiscard: () -> Void
    @ViewBuilder let trailing: () -> Trailing
    @State private var inlineSpace: CGFloat = 0
    @State private var toastWidth: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            HStack(alignment: .bottom, spacing: 8) {
                if let rideStart {
                    RideRecordButton(start: rideStart, onStart: {}, onFinish: onFinish, onDiscard: onDiscard,
                                     displayTime: displayTime)
                }
                Spacer(minLength: 0)
                    .frame(height: 1)
                    .background { readWidth($inlineSpace) }
                VStack(spacing: 8) { trailing() }
                    .opacity(hideTrailing ? 0 : 1)
                    .allowsHitTesting(!hideTrailing)
                    .accessibilityHidden(hideTrailing)
            }
            if let toast {
                Text(toast)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .fixedSize()
                    .background { readWidth($toastWidth) }
                    .padding(.trailing, 56)
                    // 不夠寬就另起一排，不壓縮計時或提示。
                    .padding(.bottom, toastWidth == 0 || toastWidth > inlineSpace ? 56 : 0)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }

    private func readWidth(_ width: Binding<CGFloat>) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: RideControlsWidth.self, value: geometry.size.width)
        }
        .onPreferenceChange(RideControlsWidth.self) { width.wrappedValue = $0 }
    }
}

private struct RideControlsWidth: PreferenceKey {
    static var defaultValue: CGFloat { 0 }

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

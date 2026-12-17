import SpeedCamCore
import SwiftUI

struct SpeedPageView: View {
    let content: SpeedPageContent
    let currentSpeedKmh: Int
    let motionStyle: SpeedMotionStyle
    let vehicleModeName: String
    let symbol: String?
    let rideStart: Date?
    let statusMessage: String?
    let onMap: () -> Void
    let onStartCruise: () -> Void
    let onRideStart: () -> Void
    let onRideFinish: () -> Void
    let onRideDiscard: () -> Void
    let onCloseMessage: () -> Void

    private var controlTint: Color {
        content.isOverspeed ? Color(red: 0.48, green: 0.06, blue: 0.06) : Color(white: 0.17)
    }

    var body: some View {
        GeometryReader { viewport in
            let layout = SpeedPageLayout(viewport)
            ZStack {
                SpeedPageHeader(content: content, vehicleModeName: vehicleModeName, symbol: symbol,
                                iconBackground: controlTint, height: layout.headerHeight)
                    .dynamicTypeSize(...layout.headerMaximumTextSize)
                    .frame(maxHeight: .infinity, alignment: .top)
                SpeedPageReadout(currentSpeedKmh: currentSpeedKmh, speedLimit: content.speedLimit,
                                 isOverspeed: content.isOverspeed, layout: layout)
                footer
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
            .background {
                ZStack {
                    content.isOverspeed ? BannerStyle.overspeed : BannerStyle.dark
                    SpeedMotionView(style: motionStyle, speedKmh: currentSpeedKmh,
                                    isAllowed: SpeedPageMotion.isAllowed(content: content, currentSpeedKmh: currentSpeedKmh))
                }
                .ignoresSafeArea()
            }
        }
        .foregroundStyle(.white)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if let statusMessage {
                MessageBanner(text: statusMessage, onClose: onCloseMessage)
            }
            HStack(spacing: 6) {
                RideRecordButton(start: rideStart, onStart: onRideStart, onFinish: onRideFinish,
                                 onDiscard: onRideDiscard, tint: controlTint)
                Spacer(minLength: 0)
                if content.kind == .stopped {
                    BottomPillButton(title: "開始巡航", symbol: "play.fill", tint: BannerStyle.good, action: onStartCruise)
                    Spacer(minLength: 0)
                }
                BottomPillButton(title: "地圖", symbol: "map.fill", tint: controlTint, action: onMap)
            }
            // 「記錄」是固定字級；再放大，三顆並排時「開始巡航」會被截斷。
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

private struct SpeedPageLayout {
    static let speedHeight: CGFloat = 116
    static let overspeedHeight: CGFloat = 42
    static let unitHeight: CGFloat = 34
    static let signLabelHeight: CGFloat = 30

    let width: CGFloat
    let centerY: CGFloat
    let headerHeight: CGFloat
    let signSize: CGFloat

    init(_ viewport: GeometryProxy) {
        width = viewport.size.width
        let insets = viewport.safeAreaInsets
        // GeometryReader 從安全區起算；補上不對稱的上下邊界，才是整個螢幕的中點。
        centerY = (viewport.size.height - insets.top + insets.bottom) / 2
        headerHeight = max(0, centerY - Self.speedHeight / 2 - Self.overspeedHeight - 4)
        let unitBottom = centerY + Self.speedHeight / 2 + Self.unitHeight
        let spaceForSign = viewport.size.height - unitBottom - 56 - 8 - 4 - Self.signLabelHeight
        signSize = min(72, max(0, spaceForSign))
    }

    /// iPhone 7 這類矮螢幕放不下放大字；先限制字級，才不用整塊縮小而縮排、對不齊左邊。
    var headerMaximumTextSize: DynamicTypeSize { headerHeight < 240 ? .large : .accessibility1 }
    var overspeedY: CGFloat { centerY - (Self.speedHeight + Self.overspeedHeight) / 2 }
    var unitY: CGFloat { centerY + (Self.speedHeight + Self.unitHeight) / 2 }
    var signY: CGFloat { unitY + Self.unitHeight / 2 + 8 + (signSize + 4 + Self.signLabelHeight) / 2 }
}

private struct SpeedPageReadout: View {
    let currentSpeedKmh: Int
    let speedLimit: Int?
    let isOverspeed: Bool
    let layout: SpeedPageLayout
    @ScaledMetric(relativeTo: .title2) private var overspeedFontSize: CGFloat = 28
    @ScaledMetric(relativeTo: .title3) private var unitFontSize: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var limitFontSize: CGFloat = 17

    var body: some View {
        ZStack {
            if isOverspeed {
                Text("超速！")
                    .font(.system(size: min(34, overspeedFontSize), weight: .heavy))
                    .lineLimit(1)
                    .frame(height: SpeedPageLayout.overspeedHeight)
                    .accessibilityHidden(true)
                    .position(x: layout.width / 2, y: layout.overspeedY)
            }
            Text("\(currentSpeedKmh)")
                .font(.system(size: 96, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(width: max(0, layout.width - 32), height: SpeedPageLayout.speedHeight)
                .accessibilityLabel("目前時速 \(currentSpeedKmh) 公里\(isOverspeed ? "，超速" : "")")
                .position(x: layout.width / 2, y: layout.centerY)
            Text("km/h")
                .font(.system(size: min(26, unitFontSize), weight: .semibold))
                .frame(height: SpeedPageLayout.unitHeight)
                .accessibilityHidden(true)
                .position(x: layout.width / 2, y: layout.unitY)
            if let speedLimit, layout.signSize > 0 {
                VStack(spacing: 4) {
                    SpeedLimitSign(limit: speedLimit, size: layout.signSize)
                    Text("速限")
                        .font(.system(size: min(22, limitFontSize), weight: .semibold))
                        .frame(height: SpeedPageLayout.signLabelHeight)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("速限 \(speedLimit)")
                .position(x: layout.width / 2, y: layout.signY)
            }
        }
    }
}

private struct SpeedPageHeader: View {
    let content: SpeedPageContent
    let vehicleModeName: String
    let symbol: String?
    let iconBackground: Color
    let height: CGFloat
    @ScaledMetric(relativeTo: .body) private var detailSize: CGFloat = 17
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 20
    @ScaledMetric(relativeTo: .title2) private var statusSize: CGFloat = 28
    @ScaledMetric(relativeTo: .largeTitle) private var measureSize: CGFloat = 44
    @State private var naturalHeight: CGFloat = 0

    var body: some View {
        let scale = naturalHeight > height ? height / naturalHeight : 1
        VStack(alignment: .leading, spacing: 10) {
            Text(vehicleModeName)
                .font(.system(size: detailSize))
                .frame(maxWidth: .infinity, alignment: .trailing)
            information
            Rectangle().fill(Color.white.opacity(0.25)).frame(height: 1)
            if let text = content.measureText {
                measure(text)
            }
            if let progress = content.progress {
                progressBar(progress)
            }
            if let advice = content.advice {
                adviceLine(advice)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: SpeedPageHeaderHeight.self, value: geometry.size.height)
            }
        }
        .scaleEffect(scale, anchor: .topLeading)
        .frame(height: height, alignment: .top)
        .clipped()
        .onPreferenceChange(SpeedPageHeaderHeight.self) { [measuredHeight = $naturalHeight] in
            measuredHeight.wrappedValue = $0
        }
    }

    private var information: some View {
        HStack(spacing: 10) {
            Image(systemName: informationSymbol)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(informationColor)
                .frame(width: 44, height: 44)
                .background(iconBackground, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(content.title)
                    .font(.system(size: titleSize, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if let subtitle = content.subtitle {
                    Text(subtitle)
                        .font(.system(size: detailSize))
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var informationSymbol: String {
        switch content.kind {
        case .stopped: return "pause.fill"
        case .clear, .sectionDone: return "checkmark"
        case .ahead, .camera: return symbol ?? CameraType.fixed.symbolName
        case .sectionApproach, .section: return CameraType.section.symbolName
        }
    }

    private var informationColor: Color {
        !content.isOverspeed && (content.kind == .clear || content.kind == .sectionDone) ? .green : .white
    }

    private func measure(_ text: String) -> some View {
        let done = content.kind == .sectionDone
        let color: Color = done ? .green : (content.kind == .section ? .orange : .yellow)
        return VStack(alignment: .leading, spacing: 2) {
            if let label = content.measureLabel {
                Text(label).font(.system(size: detailSize))
            }
            Text(text)
                .font(.system(size: done ? statusSize : measureSize, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .foregroundStyle(content.isOverspeed ? .white : color)
        }
    }

    private func progressBar(_ progress: Double) -> some View {
        GeometryReader { track in
            ZStack(alignment: .leading) {
                Capsule().fill(content.isOverspeed ? iconBackground : Color.yellow.opacity(0.24))
                Capsule()
                    .fill(content.isOverspeed ? Color.white : Color.yellow)
                    .frame(width: track.size.width * CGFloat(progress))
            }
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }

    private func adviceLine(_ advice: SpeedPageContent.Advice) -> some View {
        Label(advice.text, systemImage: advice.isTooFast ? "tortoise.fill" : "checkmark.circle.fill")
            .font(.system(size: titleSize, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .foregroundStyle(content.isOverspeed ? Color.white : (advice.isTooFast ? .orange : .green))
    }
}

private struct SpeedPageHeaderHeight: PreferenceKey {
    static var defaultValue: CGFloat { 0 }

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

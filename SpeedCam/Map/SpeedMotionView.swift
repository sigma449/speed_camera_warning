import Combine
import os
import SpeedCamCore
import SwiftUI

/// 測速頁的背景動畫。使用者在設定「測速頁動畫」選；`-speedMotion road|sides|stars|off` 只暫時覆寫（CI 比對用，不儲存）。
/// 2026-12-16 使用者看比較圖後三種都要、預設路面標線、流動速度跟著時速。
enum SpeedMotionStyle: String, CaseIterable, Identifiable {
    case road, sides, stars, off

    static let defaultStyle: SpeedMotionStyle = .road

    var id: String { rawValue }

    var title: String {
        switch self {
        case .road: return "路面標線"
        case .sides: return "兩側白點"
        case .stars: return "星空"
        case .off: return "關閉"
        }
    }

    var detail: String {
        switch self {
        case .road: return "車道線在下半部往後退"
        case .sides: return "小白點在左右兩側往後流"
        case .stars: return "小白點從中間往四周散開"
        case .off: return "只顯示文字，最省電"
        }
    }

    static var launchOverride: SpeedMotionStyle? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-speedMotion") else { return nil }
        guard i + 1 < arguments.count, let style = SpeedMotionStyle(rawValue: arguments[i + 1]) else {
            Logger(subsystem: "tw.speedcammap.app", category: "launch").error("無效的測速頁動畫啟動參數：-speedMotion")
            return nil
        }
        return style
    }

    static func resolved(stored: SpeedMotionStyle) -> SpeedMotionStyle { launchOverride ?? stored }
}

/// 鋪滿整個螢幕（含安全區），正中央就是目前車速。放在文字後面，不接受觸控。
struct SpeedMotionView: View {
    let style: SpeedMotionStyle
    let speedKmh: Int
    /// 畫面上沒有提醒要看。
    let isShown: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = SpeedMotionClock()
    @State private var isDrawing = false
    @State private var isPaused = false
    @State private var isPowerLimited = SpeedMotionView.powerLimited

    private enum Phase { case hidden, resting, moving }

    private var phase: Phase {
        guard isShown, style != .off, !reduceMotion, !isPowerLimited else { return .hidden }
        return Double(speedKmh) < SpeedPageMotion.minimumSpeedKmh ? .resting : .moving
    }

    var body: some View {
        ZStack {
            Color.clear
            if isDrawing {
                TimelineView(.animation(minimumInterval: Self.frameInterval, paused: isPaused)) { timeline in
                    let motion = clock.advance(to: timeline.date, speedKmh: speedKmh, isShown: phase != .hidden)
                    Canvas { context, size in
                        Self.draw(motion, style: style, in: context, size: size)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: phase) {
            isPaused = false
            switch phase {
            case .moving:
                isDrawing = true
            case .resting:
                // 停車：畫面留著，完全停住後就不再重畫。
                isDrawing = true
                guard await Self.wait(SpeedPageMotion.settleSeconds) else { return }
                isPaused = true
            case .hidden:
                guard await Self.wait(SpeedPageMotion.fadeSeconds + 0.2) else { return }
                isDrawing = false
                clock.reset()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: DispatchQueue.main)) { _ in isPowerLimited = Self.powerLimited }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in isPowerLimited = Self.powerLimited }
    }

    /// 等完回 true；中途換了狀態回 false。
    private static func wait(_ seconds: Double) async -> Bool {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        return !Task.isCancelled
    }

    /// 低耗電模式或手機過熱時不播。
    private static var powerLimited: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }

    /// 停在 iOS 15／16 的都是舊手機，只畫 30 格。
    private static var frameInterval: Double {
        if #available(iOS 17, *) { return 1.0 / 60 }
        return 1.0 / 30
    }

    nonisolated private static func draw(_ motion: SpeedPageMotion, style: SpeedMotionStyle,
                                         in canvas: GraphicsContext, size: CGSize) {
        guard size.width > 0, motion.opacity > 0.01 else { return }
        let scale = Double(size.width) / SpeedPageMotion.baseWidth
        var context = canvas
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.scaleBy(x: scale, y: scale)
        context.opacity = motion.opacity
        switch style {
        case .road:
            for dash in motion.roadDashes() {
                for side in [-1.0, 1.0] {
                    var path = Path()
                    path.addLines([
                        CGPoint(x: side * (dash.nearX - dash.nearWidth / 2), y: dash.nearY),
                        CGPoint(x: side * (dash.nearX + dash.nearWidth / 2), y: dash.nearY),
                        CGPoint(x: side * (dash.farX + dash.farWidth / 2), y: dash.farY),
                        CGPoint(x: side * (dash.farX - dash.farWidth / 2), y: dash.farY),
                    ])
                    path.closeSubpath()
                    context.fill(path, with: .color(.white.opacity(dash.opacity)))
                }
            }
        case .sides:
            for dot in motion.sideDots(halfHeight: Double(size.height) / 2 / scale) {
                let rect = CGRect(x: dot.x - dot.diameter / 2, y: dot.y - dot.diameter / 2,
                                  width: dot.diameter, height: dot.diameter)
                context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(dot.opacity)))
            }
        case .stars:
            for dot in motion.starDots() {
                var path = Path()
                path.move(to: CGPoint(x: dot.tailX, y: dot.tailY))
                path.addLine(to: CGPoint(x: dot.x, y: dot.y))
                context.stroke(path, with: .color(.white.opacity(dot.opacity)),
                               style: StrokeStyle(lineWidth: dot.diameter, lineCap: .round))
            }
        case .off:
            break
        }
    }
}

/// 記住上一格的時間；不發布變更，避免每一格都重算整頁。
private final class SpeedMotionClock {
    private var motion = SpeedPageMotion()
    private var last: Date?

    func advance(to date: Date, speedKmh: Int, isShown: Bool) -> SpeedPageMotion {
        if let last {
            motion.advance(seconds: date.timeIntervalSince(last), targetSpeedKmh: Double(speedKmh), isShown: isShown)
        }
        last = date
        return motion
    }

    func reset() {
        motion = SpeedPageMotion()
        last = nil
    }
}

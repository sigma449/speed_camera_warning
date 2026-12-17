import Foundation

/// 測速頁背景動畫的速度、淡入淡出與圖形位置；App 只負責畫。
///
/// 座標以螢幕正中央（目前車速）為原點、y 向下，單位是「畫面寬度 = 375」的基準點。
/// 所有位置都由 `travel` 直接算出，不逐格累積，所以掉格或暫停後不會亂跳。
public struct SpeedPageMotion: Equatable, Sendable {
    /// 路面標線：一段由近到遠的梯形，左右各畫一次（x 取正負）。
    public struct Dash: Equatable, Sendable {
        public var nearX: Double
        public var nearWidth: Double
        public var nearY: Double
        public var farX: Double
        public var farWidth: Double
        public var farY: Double
        public var opacity: Double
    }

    public struct Dot: Equatable, Sendable {
        public var x: Double
        public var y: Double
        /// 白點拖尾的起點；沒有拖尾時和 x、y 相同。
        public var tailX: Double
        public var tailY: Double
        public var diameter: Double
        public var opacity: Double
    }

    public static let baseWidth = 375.0
    /// 低於這個車速不播；到 `fullSpeedKmh` 才完全顯示，停停走走時不會一閃一閃。
    public static let minimumSpeedKmh = 4.0
    static let fullSpeedKmh = 12.0
    static let maximumSpeedKmh = 140.0
    public static let fadeSeconds = 0.6

    /// 平滑後的車速。定位每秒才更新一次，直接套用會一頓一頓。
    public private(set) var speedKmh = 0.0
    /// 已經流過的距離：100 km/h 時每秒加 1。
    public private(set) var travel = 0.0
    private var fade = 0.0

    public init() {}

    /// 只在沒有提醒要看的時候播：預告、區間、超速和沒巡航都不播。
    public static func isAllowed(content: SpeedPageContent, currentSpeedKmh: Int) -> Bool {
        (content.kind == .clear || content.kind == .ahead) && !content.isOverspeed
            && Double(currentSpeedKmh) >= minimumSpeedKmh
    }

    public mutating func advance(seconds: Double, targetSpeedKmh: Double, isPlaying: Bool) {
        // 回前景或掉格時只補一小段，不一次衝很遠。
        guard seconds.isFinite, seconds > 0 else { return }
        let step = min(0.1, seconds)
        let target = targetSpeedKmh.isFinite ? min(Self.maximumSpeedKmh, max(0, targetSpeedKmh)) : 0
        speedKmh += (target - speedKmh) * (1 - exp(-1.5 * step))
        travel += speedKmh / 100 * step
        let change = step / Self.fadeSeconds
        fade = isPlaying ? min(1, fade + change) : max(0, fade - change)
    }

    public var opacity: Double {
        fade * Self.smoothstep(speedKmh, Self.minimumSpeedKmh, Self.fullSpeedKmh)
    }

    // MARK: - 路面標線

    public func roadDashes() -> [Dash] {
        let period = 1.5
        let offset = (travel * 2.6).truncatingRemainder(dividingBy: period)
        return stride(from: 0.4 - offset, to: 6, by: period).compactMap { start in
            let near = max(0.5, start)
            let far = min(5.6, start + 0.7)
            let opacity = 0.62 * (1 - Self.smoothstep(near, 2.6, 5.2))
            guard far > near, opacity > 0.01 else { return nil }
            return Dash(nearX: 235 / near, nearWidth: 10 / near, nearY: 65 + 305 / near,
                        farX: 235 / far, farWidth: 10 / far, farY: 65 + 305 / far, opacity: opacity)
        }
    }

    // MARK: - 兩側白點

    public func sideDots(halfHeight: Double) -> [Dot] {
        let count = 44
        // dp/dtravel = 0.28 + 0.3p 的解：越靠近越快。
        let period = log(1 + 0.3 / 0.28) / 0.3
        return (0..<count).compactMap { index in
            let turns = Double(index / 2) / Double(count / 2) + Self.noise(index, -1) / Double(count / 2) + travel / period
            let cycle = turns.rounded(.down)
            let progress = 0.28 / 0.3 * (exp(0.3 * (turns - cycle) * period) - 1)
            let lane = Self.noise(index, Int(cycle))
            let opacity = 0.8 * Self.smoothstep(progress, 0, 0.18)
            guard opacity > 0.01 else { return nil }
            let x = (index % 2 == 0 ? -1 : 1) * (118 + lane * 34 + (34 + lane * 26) * progress)
            let y = -125 + (halfHeight + 145) * pow(progress, 1.5)
            return Dot(x: x, y: y, tailX: x, tailY: y, diameter: 2.2 + 4.2 * progress, opacity: opacity)
        }
    }

    // MARK: - 星空

    public func starDots() -> [Dot] {
        let count = 150
        let reach = 460.0
        return (0..<count).compactMap { index in
            let spread = (0.5 + 1.1 * Self.noise(index, -2)) * 110
            let nearest = spread / reach
            let turns = Self.noise(index, -1) + travel * 0.5 / (1 - nearest)
            let cycle = turns.rounded(.down)
            let depth = 1 - (turns - cycle) * (1 - nearest)
            let angle = 2 * Double.pi * Self.noise(index, Int(cycle))
            let radius = spread / depth
            let y = sin(angle) * radius
            // 靠近車速的地方留白，上方文字後面調暗，出生時淡入。
            let opacity = 0.75 * Self.smoothstep(radius, 125, 215) * (1 - 0.7 * Self.smoothstep(-y, 95, 155))
                * Self.smoothstep(turns - cycle, 0, 0.12)
            guard opacity > 0.01 else { return nil }
            let tail = spread / (depth + speedKmh / 100 * 0.016)
            return Dot(x: cos(angle) * radius, y: y, tailX: cos(angle) * tail, tailY: sin(angle) * tail,
                       diameter: min(3.4, 1.3 + 0.35 / depth), opacity: opacity)
        }
    }

    private static func smoothstep(_ value: Double, _ low: Double, _ high: Double) -> Double {
        let t = min(1, max(0, (value - low) / (high - low)))
        return t * t * (3 - 2 * t)
    }

    /// 固定的假亂數（0..<1）：同一顆點在同一輪永遠落在同一處。
    private static func noise(_ index: Int, _ cycle: Int) -> Double {
        var x = UInt64(truncatingIfNeeded: (index &* 73_856_093) ^ (cycle &* 19_349_663)) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((x ^ (x >> 31)) >> 11) / Double(UInt64(1) << 53)
    }
}

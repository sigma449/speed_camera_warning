import MapKit
import SpeedCamCore
import SwiftUI

/// 路線和曲線依車速上色：青 → 藍 → 紫 → 桃紅，越快越偏桃紅（2026-12-30 使用者選定）。
/// 不用綠黃紅：App 裡紅色是超速、黃色是接近照相點。
enum RideSpeedColor {
    private static let steps: [(red: Double, green: Double, blue: Double)] = [
        (62, 196, 214), (52, 120, 226), (124, 72, 190), (214, 48, 124),
    ]

    /// 0 最慢、1 是這趟最快。
    static func color(_ fraction: Double) -> UIColor {
        let x = max(0, min(1, fraction)) * Double(steps.count - 1)
        let i = min(steps.count - 2, Int(x)), f = x - Double(i)
        func mix(_ a: Double, _ b: Double) -> CGFloat { CGFloat((a + (b - a) * f) / 255) }
        let (a, b) = (steps[i], steps[i + 1])
        return UIColor(red: mix(a.red, b.red), green: mix(a.green, b.green), blue: mix(a.blue, b.blue), alpha: 1)
    }

    static let gradient = Gradient(colors: (0...12).map { Color(color(Double($0) / 12)) })
}

/// 回放的位置和播放；曲線只算一次。
final class RideReplayModel: NSObject, ObservableObject {
    private static let rates = [10, 30, 60]
    /// 寬螢幕上約兩點一格，再細也看不出來。
    private static let buckets = 170

    let replay: RideReplay
    let left: LeanAnalysis.Peak?
    let right: LeanAnalysis.Peak?
    let speedCurve: [[RideReplay.CurvePoint]]
    let leanCurve: [[RideReplay.CurvePoint]]
    /// 曲線的最高處。
    let speedTop: Double
    let leanTop: Double
    @Published private(set) var position: Double
    @Published private(set) var isPlaying = false
    @Published private(set) var rate = 30
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval?

    var hasLean: Bool { !leanCurve.isEmpty }

    init(replay: RideReplay, lean: LeanAnalysis?, position: Double = 0) {
        self.replay = replay
        left = lean?.left
        right = lean?.right
        speedCurve = replay.speedCurve(buckets: Self.buckets)
        leanCurve = replay.leanCurve(buckets: Self.buckets)
        speedTop = max(40, speedCurve.joined().map(\.value).max() ?? 0)
        leanTop = max(40, leanCurve.joined().map { abs($0.value) }.max() ?? 0)
        self.position = max(0, min(replay.duration, position))
        super.init()
    }

    func toggle() {
        if isPlaying { return pause() }
        if position >= replay.duration - 0.5 { position = 0 }
        isPlaying = true
        lastTick = nil
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// `CADisplayLink` 會抓住這個物件，離開畫面一定要呼叫。
    func pause() {
        link?.invalidate()
        link = nil
        if isPlaying { isPlaying = false }
    }

    /// 拖曳或跳到某一刻：停下來讓人看。
    func seek(to target: Double) {
        pause()
        position = max(0, min(replay.duration, target))
    }

    /// 往前、往後幾秒，播放中就繼續播。
    func skip(_ seconds: Double) {
        position = max(0, min(replay.duration, position + seconds))
    }

    func nextRate() {
        let index = Self.rates.firstIndex(of: rate) ?? 0
        rate = Self.rates[(index + 1) % Self.rates.count]
    }

    @objc private func tick(_ link: CADisplayLink) {
        defer { lastTick = link.timestamp }
        guard let lastTick else { return }
        // 畫面卡住時不要一次跳太遠
        let next = position + min(0.25, link.timestamp - lastTick) * Double(rate)
        position = min(replay.duration, next)
        if next >= replay.duration { pause() }
    }
}

/// 路線回放：地圖在上，下面是車速、傾角的數字和曲線；在曲線上左右拖就能看任何一刻。
/// 汽車和沒有每秒傾角的舊紀錄只有車速。
struct RideReplayView: View {
    @StateObject private var model: RideReplayModel
    private let isMapDark: Bool
    private let onClose: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    private static let card = Color(red: 0.08, green: 0.09, blue: 0.11)
    private static let button = Color(red: 0.16, green: 0.18, blue: 0.21)
    private static let faint = Color(red: 0.36, green: 0.41, blue: 0.48)
    private static let unplayed = Color(red: 0.14, green: 0.16, blue: 0.19)
    private static let leanColor = Color(red: 0.88, green: 0.90, blue: 0.93)
    /// 曲線左右留的空間，圓點才不會被切掉。
    private static let inset: CGFloat = 7

    init(model: @autoclosure @escaping () -> RideReplayModel, isMapDark: Bool, onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: model())
        self.isMapDark = isMapDark
        self.onClose = onClose
    }

    private var fraction: Double { model.position / model.replay.duration }

    var body: some View {
        let moment = model.replay.moment(at: model.position)
        GeometryReader { viewport in
            // 卡片的圓角疊在地圖上
            VStack(spacing: -24) {
                RideReplayMap(replay: model.replay, point: moment.point, isDark: isMapDark)
                    .overlay(alignment: .top) { mapControls(top: viewport.safeAreaInsets.top) }
                panel(moment)
                    .padding(.bottom, viewport.safeAreaInsets.bottom)
                    .background(Self.card)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    // 只要上面兩個角是圓的：下面多墊一塊補滿
                    .background(alignment: .bottom) { Self.card.frame(height: 40) }
                    .fixedSize(horizontal: false, vertical: true)
            }
            .ignoresSafeArea()
        }
        .foregroundStyle(.white)
        // 大數字和提醒字卡一樣是固定字級；小字最多放大到 xxLarge，再大曲線和地圖就放不下
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .onDisappear { model.pause() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { model.pause() }
        }
    }

    private func mapControls(top: CGFloat) -> some View {
        HStack {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .bold))
                    .frame(width: 44, height: 44)
                    .background(Self.card, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("關閉回放")
            Spacer()
            HStack(spacing: 7) {
                Text("慢")
                Capsule()
                    .fill(LinearGradient(gradient: RideSpeedColor.gradient, startPoint: .leading, endPoint: .trailing))
                    .frame(width: 64, height: 7)
                Text("快")
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Self.card, in: Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("路線顏色：青色最慢，經過藍色、紫色，桃紅色最快")
        }
        .padding(.horizontal, 16)
        .padding(.top, top + 8)
        .background(alignment: .top) {
            // 狀態列是白字，淺色地圖上要墊暗才看得到
            if !isMapDark {
                LinearGradient(colors: [.black.opacity(0.6), .black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: top + 12)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func panel(_ moment: RideReplay.Moment) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                speed(moment)
                Spacer(minLength: 0)
                if model.hasLean { lean(moment) } else { place(moment, alignment: .trailing) }
            }
            .frame(height: 72)
            charts(moment)
            HStack {
                sideButton("−10 秒", label: "倒退 10 秒") { model.skip(-10) }
                Spacer()
                Button { model.toggle() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 27, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 64, height: 64)
                        .background(Color.accentColor, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isPlaying ? "暫停" : "播放")
                Spacer()
                sideButton("\(model.rate)×", label: "播放速度 \(model.rate) 倍") { model.nextRate() }
                    .accessibilityHint("換成下一種速度")
            }
            .padding(.top, 8)
            if model.hasLean { place(moment, alignment: .center).padding(.top, 8) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 14)
    }

    // MARK: 數字

    private func speed(_ moment: RideReplay.Moment) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(moment.speedKmh.map { "\(Int($0.rounded()))" } ?? "－")
                .font(.system(size: 60, weight: .heavy, design: .rounded))
                .monospacedDigit()
            Text("km/h").font(.system(size: 17, weight: .semibold))
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spokenSpeed(moment))
    }

    private func lean(_ moment: RideReplay.Moment) -> some View {
        let text = Self.leanText(moment.lean)
        return HStack(spacing: 8) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(text.title).font(.footnote.weight(.medium)).foregroundStyle(BannerStyle.secondaryText)
                Text(text.value).font(.system(size: 28, weight: .heavy, design: .rounded)).monospacedDigit()
            }
            .lineLimit(1)
            .fixedSize()
            RiderDial(degrees: moment.lean?.degrees)
                .frame(width: 84, height: 62)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spokenLean(moment))
    }

    /// 當時的時間和騎到哪裡。
    private func place(_ moment: RideReplay.Moment, alignment: HorizontalAlignment) -> some View {
        let clock = Self.clock.string(from: moment.time)
        let distance = moment.speedKmh == nil ? "沒有定位"
            : String(format: "%.1f / %.1f 公里", moment.distanceMeters / 1_000, model.replay.totalMeters / 1_000)
        return Group {
            if alignment == .center {
                Text("\(clock)・\(distance)").font(.footnote.weight(.medium))
            } else {
                VStack(alignment: alignment, spacing: 2) {
                    Text(clock).font(.system(size: 18, weight: .semibold))
                    Text(distance).font(.footnote.weight(.medium)).foregroundStyle(BannerStyle.secondaryText)
                }
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    /// 5 度以內看起來就是直的；停著、低速或收不到定位沒有傾角。
    private static func leanText(_ lean: LeanTrack.Value?) -> (title: String, value: String) {
        guard let lean else { return ("傾角", "－") }
        guard abs(lean.degrees) >= 5 else { return ("傾角", "直立") }
        return ((lean.degrees < 0 ? "向左" : "向右") + (lean.isEstimate ? "約" : ""), "\(Int(abs(lean.degrees).rounded()))°")
    }

    private static func spokenSpeed(_ moment: RideReplay.Moment) -> String {
        moment.speedKmh.map { "時速 \(Int($0.rounded())) 公里" } ?? "沒有定位"
    }

    private static func spokenLean(_ moment: RideReplay.Moment) -> String {
        guard let lean = moment.lean else { return "沒有傾角" }
        let text = leanText(lean)
        return abs(lean.degrees) < 5 ? "車身直立" : "\(text.title) \(Int(abs(lean.degrees).rounded())) 度"
    }

    // MARK: 曲線

    private func charts(_ moment: RideReplay.Moment) -> some View {
        VStack(spacing: 0) {
            HStack {
                caption("車速")
                Spacer()
                if let fastest = model.replay.fastest {
                    jump("最快 \(Int(fastest.kmh.rounded()))", label: "跳到最快的地方，時速 \(Int(fastest.kmh.rounded())) 公里") {
                        model.seek(to: fastest.position)
                    }
                }
            }
            scrubbable(speedChart).frame(height: 76)
            if model.hasLean {
                HStack(spacing: 8) {
                    caption("傾角　上左・下右")
                    Spacer()
                    peakButton("左", model.left)
                    peakButton("右", model.right)
                }
                .background { cursorLine }
                scrubbable(leanChart).frame(height: 62)
            }
        }
        .accessibilityElement(children: .contain)
        .overlay(alignment: .top) {
            // 旁白用一個可調整的元素代表兩條曲線
            Color.clear.frame(height: 1)
                .accessibilityElement()
                .accessibilityLabel("回放位置")
                .accessibilityValue("\(Self.clock.string(from: moment.time))，\(Self.spokenSpeed(moment))"
                    + (model.hasLean ? "，\(Self.spokenLean(moment))" : ""))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: model.skip(10)
                    case .decrement: model.skip(-10)
                    @unknown default: break
                    }
                }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.footnote.weight(.medium)).foregroundStyle(BannerStyle.secondaryText)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(height: 44)
    }

    /// 看起來 32 pt 高，可以按的範圍是 44 pt。
    private func jump(_ title: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minWidth: 44)
                .frame(height: 32)
                .background(Self.button, in: Capsule())
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(label)
    }

    @ViewBuilder private func peakButton(_ side: String, _ peak: LeanAnalysis.Peak?) -> some View {
        if let peak {
            let degrees = Int(peak.degrees.rounded()), about = peak.isEstimate ? "約 " : ""
            jump("\(side) \(about)\(degrees)°", label: "跳到向\(side)傾角最大的彎，\(about)\(degrees) 度") {
                model.seek(to: model.replay.position(of: peak))
            }
        }
    }

    private func sideButton(_ title: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 92, height: 44)
                .background(Self.button, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func scrubbable<Chart: View>(_ chart: Chart) -> some View {
        GeometryReader { proxy in
            chart
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let width = max(1, proxy.size.width - 2 * Self.inset)
                    model.seek(to: Double((value.location.x - Self.inset) / width) * model.replay.duration)
                })
        }
        .accessibilityHidden(true)
    }

    private static func x(_ fraction: Double, in width: CGFloat) -> CGFloat {
        inset + CGFloat(fraction) * (width - 2 * inset)
    }

    private var cursorLine: some View {
        GeometryReader { proxy in
            Rectangle().fill(Color.accentColor)
                .frame(width: 2)
                .offset(x: Self.x(fraction, in: proxy.size.width) - 1)
        }
        .accessibilityHidden(true)
    }

    private var speedChart: some View {
        Canvas { context, size in
            let floor = size.height - 1, top: CGFloat = 9
            let y = { (kmh: Double) -> CGFloat in floor - CGFloat(kmh / model.speedTop) * (floor - top) }
            // 每個高度的顏色和地圖上同一個車速的顏色一樣
            let colors = Gradient(colors: (0...12).map { step in
                Color(RideSpeedColor.color(model.replay.speedFraction(model.speedTop * Double(step) / 12)))
            })
            let shading = GraphicsContext.Shading.linearGradient(colors, startPoint: CGPoint(x: 0, y: floor), endPoint: CGPoint(x: 0, y: top))
            draw(model.speedCurve, in: context, size: size, baseline: floor, y: y, line: shading, fill: shading, fillOpacity: 0.3)
            cursor(model.speedCurve, in: context, size: size, y: y, from: nil, radius: 6)
        }
    }

    private var leanChart: some View {
        Canvas { context, size in
            let middle = size.height / 2
            // 往上是左傾
            let y = { (degrees: Double) -> CGFloat in middle + CGFloat(degrees / model.leanTop) * (middle - 7) }
            var axis = Path()
            axis.move(to: CGPoint(x: Self.inset, y: middle))
            axis.addLine(to: CGPoint(x: size.width - Self.inset, y: middle))
            context.stroke(axis, with: .color(Self.faint), lineWidth: 1)
            draw(model.leanCurve, in: context, size: size, baseline: middle, y: y,
                 line: .color(Self.leanColor), fill: .color(Self.leanColor), fillOpacity: 0.25)
            cursor(model.leanCurve, in: context, size: size, y: y, from: 0, radius: 5)
        }
    }

    /// 播過的部分上色，還沒播的是灰色。
    private func draw(_ curve: [[RideReplay.CurvePoint]], in context: GraphicsContext, size: CGSize, baseline: CGFloat,
                      y: (Double) -> CGFloat, line: GraphicsContext.Shading, fill: GraphicsContext.Shading, fillOpacity: Double) {
        var lines = Path(), areas = Path()
        for part in curve {
            guard let first = part.first, let last = part.last else { continue }
            let points = part.map { CGPoint(x: Self.x($0.x, in: size.width), y: y($0.value)) }
            lines.addLines(points)
            areas.move(to: CGPoint(x: Self.x(first.x, in: size.width), y: baseline))
            points.forEach { areas.addLine(to: $0) }
            areas.addLine(to: CGPoint(x: Self.x(last.x, in: size.width), y: baseline))
            areas.closeSubpath()
        }
        let style = StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
        let now = Self.x(fraction, in: size.width)
        var rest = context
        rest.clip(to: Path(CGRect(x: now, y: 0, width: max(0, size.width - now), height: size.height)))
        rest.fill(areas, with: .color(Self.unplayed))
        rest.stroke(lines, with: .color(Self.faint), style: style)
        var played = context
        played.clip(to: Path(CGRect(x: 0, y: 0, width: now, height: size.height)))
        var shade = played
        shade.opacity = fillOpacity
        shade.fill(areas, with: fill)
        played.stroke(lines, with: line, style: style)
    }

    /// 黃線和圓點。`from` 是 nil 就從圓點往下畫，否則整條；曲線斷開的地方只有線。
    private func cursor(_ curve: [[RideReplay.CurvePoint]], in context: GraphicsContext, size: CGSize,
                        y: (Double) -> CGFloat, from: CGFloat?, radius: CGFloat) {
        let x = Self.x(fraction, in: size.width)
        let height = RideReplay.height(of: curve, at: fraction).map(y)
        var line = Path()
        line.move(to: CGPoint(x: x, y: from ?? height ?? 0))
        line.addLine(to: CGPoint(x: x, y: size.height))
        context.stroke(line, with: .color(.accentColor), lineWidth: 2)
        guard let height else { return }
        let dot = Path(ellipseIn: CGRect(x: x - radius, y: height - radius, width: radius * 2, height: radius * 2))
        context.stroke(dot, with: .color(Self.card), lineWidth: 4)
        context.fill(dot, with: .color(.accentColor))
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

/// 從車後面看的騎士（2026-12-30 使用者選的第 5 版）：車身跟著傾角，上半身再往彎內多移一點、內側膝蓋打開。
/// 上面的弧線標出傾了多少。沒有傾角時畫直立、變淡。
struct RiderDial: View {
    /// 右傾為正；nil 是沒有資料。
    let degrees: Double?

    private static let tyre = Color(red: 0.55, green: 0.58, blue: 0.64)
    private static let bike = Color(red: 0.36, green: 0.40, blue: 0.45)
    private static let track = Color(red: 0.24, green: 0.27, blue: 0.32)
    private static let outline = Color(red: 0.08, green: 0.09, blue: 0.11)
    private static let accent = Color.accentColor

    var body: some View {
        // 5 度以內旁邊寫「直立」，圖也畫直的
        let shown = degrees.flatMap { abs($0) >= 5 ? max(-60, min(60, $0)) : nil } ?? 0
        Canvas { context, size in
            // 圖案座標：輪胎著地點是原點，往上是負的，寬 112、高 82
            let scale = min(size.width / 112, size.height / 82)
            var space = context
            space.translateBy(x: size.width / 2, y: size.height - 5 * scale)
            space.scaleBy(x: scale, y: scale)
            Self.drawScale(space, shown)
            space.opacity = degrees == nil ? 0.45 : 1
            space.rotate(by: .degrees(shown))
            Self.drawRider(space, lean: max(-1, min(1, shown / 40)))
        }
        .accessibilityHidden(true)
    }

    private static func line(_ context: GraphicsContext, _ points: [CGPoint], _ color: Color, _ width: CGFloat) {
        var path = Path()
        path.addLines(points)
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private static func drawScale(_ context: GraphicsContext, _ degrees: Double) {
        func arc(_ from: Double, _ to: Double) -> [CGPoint] {
            (0...24).map { step in
                let a = (from + (to - from) * Double(step) / 24) * .pi / 180
                return CGPoint(x: 70 * sin(a), y: -70 * cos(a))
            }
        }
        line(context, arc(-46, 46), track, 5)
        line(context, arc(0, max(-46, min(46, degrees))), .white, 5)
        line(context, [CGPoint(x: -38, y: 1), CGPoint(x: 38, y: 1)], track, 2.6)
    }

    /// `lean`：−1（左傾 40 度以上）～1。
    private static func drawRider(_ context: GraphicsContext, lean: CGFloat) {
        context.fill(Path(roundedRect: CGRect(x: -4.5, y: -17, width: 9, height: 17), cornerRadius: 4), with: .color(tyre))
        var tail = Path()
        tail.move(to: CGPoint(x: -9, y: -27))
        tail.addLine(to: CGPoint(x: 9, y: -27))
        tail.addLine(to: CGPoint(x: 5.5, y: -14.5))
        tail.addQuadCurve(to: CGPoint(x: -5.5, y: -14.5), control: CGPoint(x: 0, y: -12.5))
        tail.closeSubpath()
        context.fill(tail, with: .color(bike))
        line(context, [CGPoint(x: -21, y: -34), CGPoint(x: 21, y: -34)], tyre, 3)
        for side in [CGFloat(-1), 1] {
            // 只有彎內側的膝蓋會打開
            let open = max(0, lean * side)
            line(context, [CGPoint(x: side * 6 + lean * 3.6, y: -25),
                           CGPoint(x: side * (12.5 + 9 * open), y: -20.5 + 2 * open),
                           CGPoint(x: side * (10.5 + 1.5 * open), y: -11.5)], .white, 5)
        }
        var body = context
        body.translateBy(x: lean * 6, y: -25)
        body.rotate(by: .degrees(Double(lean) * 13))
        body.translateBy(x: 0, y: 25)
        body.fill(torso, with: .color(.white))
        line(body, [CGPoint(x: 0, y: -44), CGPoint(x: 0, y: -29)], accent, 3.4)
        body.fill(helmet, with: .color(.white))
        body.stroke(helmet, with: .color(outline), lineWidth: 1.8)
        context.fill(Path(roundedRect: CGRect(x: -4, y: -20.5, width: 8, height: 3.2), cornerRadius: 1.6), with: .color(accent))
    }

    private static let torso: Path = {
        var p = Path()
        p.move(to: CGPoint(x: -8, y: -24))
        p.addCurve(to: CGPoint(x: -10.5, y: -35), control1: CGPoint(x: -9.5, y: -29), control2: CGPoint(x: -10, y: -32))
        p.addLine(to: CGPoint(x: -17.5, y: -31.5))
        p.addCurve(to: CGPoint(x: -7, y: -47.5), control1: CGPoint(x: -20, y: -40), control2: CGPoint(x: -14, y: -47))
        p.addLine(to: CGPoint(x: 7, y: -47.5))
        p.addCurve(to: CGPoint(x: 17.5, y: -31.5), control1: CGPoint(x: 14, y: -47), control2: CGPoint(x: 20, y: -40))
        p.addLine(to: CGPoint(x: 10.5, y: -35))
        p.addCurve(to: CGPoint(x: 8, y: -24), control1: CGPoint(x: 10, y: -32), control2: CGPoint(x: 9.5, y: -29))
        p.addQuadCurve(to: CGPoint(x: -8, y: -24), control: CGPoint(x: 0, y: -22))
        p.closeSubpath()
        return p
    }()

    private static let helmet: Path = {
        var p = Path()
        p.move(to: CGPoint(x: -7.5, y: -50))
        p.addCurve(to: CGPoint(x: 7.5, y: -50), control1: CGPoint(x: -8.5, y: -64), control2: CGPoint(x: 8.5, y: -64))
        p.addQuadCurve(to: CGPoint(x: -7.5, y: -50), control: CGPoint(x: 0, y: -46.5))
        p.closeSubpath()
        return p
    }()
}

/// 整條路線依車速上色，黃點是回放到的位置。收不到定位的地方畫灰色虛線。iOS 15 起共用 MKMapView。
private struct RideReplayMap: UIViewRepresentable {
    let replay: RideReplay
    let point: GeoPoint
    let isDark: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Container {
        let container = Container()
        let map = container.map, coordinator = context.coordinator
        map.delegate = coordinator
        map.pointOfInterestFilter = MKPointOfInterestFilter(including: MapBaseStyle.keptPlaceCategories)
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        draw(on: map, coordinator)
        let whole = replay.points.map(\.point.coordinate)
        container.route = MKPolyline(coordinates: whole, count: whole.count).boundingMapRect
        map.addAnnotations([Mark(.start, whole[0]), Mark(.end, whole[whole.count - 1]), coordinator.dot])
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        container.map.overrideUserInterfaceStyle = isDark ? .dark : .light
        context.coordinator.dot.coordinate = point.coordinate
    }

    static func dismantleUIView(_ container: Container, coordinator: Coordinator) {
        container.map.delegate = nil
    }

    /// 先畫全部白邊，再畫顏色。
    private func draw(on map: MKMapView, _ coordinator: Coordinator) {
        var casings: [MKPolyline] = [], lines: [MKPolyline] = [], lost: [MKPolyline] = []
        let runs = replay.runs
        for (index, run) in runs.enumerated() {
            if index > 0 {
                let ends = [replay.points[run.lowerBound - 1], replay.points[run.lowerBound]].map(\.point.coordinate)
                let line = MKPolyline(coordinates: ends, count: 2)
                coordinator.styles[ObjectIdentifier(line)] = .lost
                lost.append(line)
            }
            guard run.count >= 2 else { continue }
            let coordinates = replay.points[run].map(\.point.coordinate)
            let casing = MKPolyline(coordinates: coordinates, count: coordinates.count)
            let line = MKPolyline(coordinates: coordinates, count: coordinates.count)
            var colors: [UIColor] = [], locations: [CGFloat] = []
            // 停等的點疊在同一個位置，漸層的位置要一直往前
            for stop in replay.speedStops(in: run, limit: 240) {
                let location = line.location(atPointIndex: stop.index - run.lowerBound)
                guard location.isFinite, location > (locations.last ?? -1) + 0.0005 else { continue }
                colors.append(RideSpeedColor.color(replay.speedFraction(stop.kmh)))
                locations.append(location)
            }
            coordinator.styles[ObjectIdentifier(casing)] = .casing
            coordinator.styles[ObjectIdentifier(line)] = .speed(colors, locations)
            casings.append(casing)
            lines.append(line)
        }
        map.addOverlays(lost + casings + lines)
    }

    /// 有實際大小才縮放；大小或安全區域變了重新放一次。
    final class Container: UIView {
        let map = MKMapView()
        var route: MKMapRect = .null
        private var fitted: (size: CGSize, top: CGFloat)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(map)
        }

        required init?(coder: NSCoder) { fatalError("只由程式建立") }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            map.frame = bounds
            // 下面 24 pt 被卡片的圓角蓋住，「地圖／法律資訊」要往上移
            map.layoutMargins = UIEdgeInsets(top: 8, left: 12, bottom: 30, right: 12)
            let top = safeAreaInsets.top
            guard !route.isNull, bounds.width > 0, bounds.height > 0,
                  fitted?.size != bounds.size || fitted?.top != top else { return }
            fitted = (bounds.size, top)
            let minimum = 300 * MKMapPointsPerMeterAtLatitude(MKMapPoint(x: route.midX, y: route.midY).coordinate.latitude)
            let padded = route.insetBy(dx: -max(0, minimum - route.width) / 2, dy: -max(0, minimum - route.height) / 2)
            // 上面留給關閉鍵和顏色說明
            map.setVisibleMapRect(padded, edgePadding: UIEdgeInsets(top: top + 64, left: 28, bottom: 46, right: 28), animated: false)
        }
    }

    enum Style {
        case casing, lost
        case speed([UIColor], [CGFloat])
    }

    final class Mark: NSObject, MKAnnotation {
        enum Kind { case start, end, now }

        let kind: Kind
        @objc dynamic var coordinate: CLLocationCoordinate2D

        init(_ kind: Kind, _ coordinate: CLLocationCoordinate2D) {
            self.kind = kind
            self.coordinate = coordinate
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var styles: [ObjectIdentifier: Style] = [:]
        let dot = Mark(.now, CLLocationCoordinate2D())

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer: MKPolylineRenderer
            switch styles[ObjectIdentifier(line)] {
            case .speed(let colors, let locations)? where colors.count >= 2:
                let gradient = MKGradientPolylineRenderer(polyline: line)
                gradient.setColors(colors, locations: locations)
                gradient.lineWidth = 6
                renderer = gradient
            case .speed(let colors, _)?:
                renderer = MKPolylineRenderer(polyline: line)
                renderer.strokeColor = colors.first ?? RideSpeedColor.color(0)
                renderer.lineWidth = 6
            case .lost?:
                renderer = MKPolylineRenderer(polyline: line)
                renderer.strokeColor = .systemGray
                renderer.lineWidth = 4
                renderer.lineDashPattern = [2, 8]
            case .casing?, nil:
                renderer = MKPolylineRenderer(polyline: line)
                renderer.strokeColor = .white
                renderer.lineWidth = 10
            }
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let mark = annotation as? Mark else { return nil }
            let view = MKAnnotationView(annotation: mark, reuseIdentifier: nil)
            view.image = Self.image(mark.kind)
            view.displayPriority = .required
            view.isAccessibilityElement = true
            switch mark.kind {
            case .start: view.accessibilityLabel = "起點"
            case .end: view.accessibilityLabel = "終點"
            case .now:
                view.accessibilityLabel = "回放到的位置"
                view.zPriority = .max
            }
            return view
        }

        /// 起點白心黑框、終點黑心白框；目前位置是黃點加淡黃光暈。
        private static func image(_ kind: Mark.Kind) -> UIImage {
            let side: CGFloat = kind == .now ? 36 : 18
            let dark = UIColor(white: 0.08, alpha: 1), yellow = UIColor(named: "AccentColor") ?? .systemYellow
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
                func circle(_ radius: CGFloat, _ color: UIColor) {
                    color.setFill()
                    UIBezierPath(ovalIn: CGRect(x: side / 2 - radius, y: side / 2 - radius, width: radius * 2, height: radius * 2)).fill()
                }
                switch kind {
                case .start:
                    circle(9, dark)
                    circle(5.5, .white)
                case .end:
                    circle(9, .white)
                    circle(5.5, dark)
                case .now:
                    circle(18, yellow.withAlphaComponent(0.35))
                    circle(11.5, .white)
                    circle(8.5, yellow)
                }
            }
        }
    }
}

/// CI 截圖用的示意騎乘：沿固定示意線走，車速和傾角是算出來的，不是實際紀錄。
enum RideReplayDemo {
    static let line = MapItems.coordinates(of: MapAppearance.demoPolyline)

    /// 每秒一點；`tunnel` 會拿掉中間一段定位。
    static func points(tunnel: Bool = false) -> [RidePoint] {
        let total = GeoMath.length(of: line)
        let start = Date(timeIntervalSince1970: 1_796_600_000)
        var out: [RidePoint] = []
        var along = 0.0, second = 0
        while along < total, second < 3_600 {
            let progress = along / total
            // 前面市區 40 上下，後段拉到 90；兩次停等
            let city: Double = 40 + 7 * sin(Double(second) / 9)
            let fast: Double = 40 + 52 * sin((progress - 0.55) / 0.45 * Double.pi)
            var slow: Double = min((along + 6) / 60, (total - along + 6) / 60)
            for light in [0.18, 0.42] {
                slow = min(slow, (abs(progress - light) * total + 2) / 50)
            }
            let kmh = max(4, (progress < 0.55 ? city : fast) * min(1, slow).squareRoot())
            let place = position(along)
            out.append(RidePoint(time: start.addingTimeInterval(Double(second)), point: place.point, accuracy: 5,
                                 speedMps: SpeedUnit.mps(fromKmh: kmh), course: place.course))
            along += SpeedUnit.mps(fromKmh: kmh)
            second += 1
        }
        guard tunnel else { return out }
        let middle = out.count * 7 / 10
        return Array(out[..<(middle - 12)] + out[(middle + 12)...])
    }

    static func lean(_ points: [RidePoint], isEstimate: Bool = false) -> LeanAnalysis {
        let values = points.indices.map { i -> LeanTrack.Value? in
            guard points[i].speedMps > SpeedUnit.mps(fromKmh: 20) else { return nil }
            // 前後 5 秒轉了多少，換成看起來合理的傾角
            let near = max(0, i - 2)...min(points.count - 1, i + 2)
            let turns = near.map { j -> Double in
                let a = points[max(0, j - 2)].course ?? 0, b = points[min(points.count - 1, j + 2)].course ?? 0
                return GeoMath.normalize(b - a + 180) - 180
            }
            let turn = turns.reduce(0, +) / Double(turns.count)
            return LeanTrack.Value(degrees: max(-43, min(43, turn * 0.6)), isEstimate: isEstimate)
        }
        func peak(_ side: Double) -> LeanAnalysis.Peak? {
            guard let i = values.indices.max(by: { side * (values[$0]?.degrees ?? 0) < side * (values[$1]?.degrees ?? 0) }),
                  let value = values[i] else { return nil }
            return LeanAnalysis.Peak(degrees: abs(value.degrees), time: points[i].time, speedKmh: SpeedUnit.kmh(fromMps: points[i].speedMps),
                                     point: points[i].point, course: points[i].course, isEstimate: isEstimate)
        }
        return LeanAnalysis(method: isEstimate ? .pocket : .gyroscope, left: peak(-1), right: peak(1),
                            track: LeanTrack(start: points[0].time, values: values))
    }

    private static func position(_ along: Double) -> (point: GeoPoint, course: Double) {
        var left = along
        for i in 1..<line.count {
            let length = GeoMath.distance(line[i - 1], line[i])
            let course = GeoMath.bearing(from: line[i - 1], to: line[i])
            if left <= length || i == line.count - 1 {
                return (GeoMath.destination(from: line[i - 1], bearing: course, distance: min(left, length)), course)
            }
            left -= length
        }
        return (line[0], 0)
    }
}

/// CI 截圖：播到一半／最快／右彎最大／口袋估計／汽車／收不到定位／深色地圖。
struct RideReplayGallery: View {
    let scenario: String

    var body: some View {
        let isTunnel = scenario == "replay-tunnel", isCar = scenario == "replay-car"
        let points = RideReplayDemo.points(tunnel: isTunnel)
        let lean = isCar ? nil : RideReplayDemo.lean(points, isEstimate: scenario == "replay-pocket")
        if let replay = RideReplay(points: points, lean: lean?.track) {
            RideReplayView(model: RideReplayModel(replay: replay, lean: lean, position: position(replay, lean)),
                           isMapDark: scenario == "replay-dark") {}
        } else {
            Text("示意路線無法回放")
        }
    }

    private func position(_ replay: RideReplay, _ lean: LeanAnalysis?) -> Double {
        switch scenario {
        case "replay-fast", "replay-car": return replay.fastest?.position ?? 0
        case "replay-right", "replay-dark": return lean?.right.map { replay.position(of: $0) } ?? 0
        case "replay-pocket": return lean?.left.map { replay.position(of: $0) } ?? 0
        case "replay-tunnel": return replay.runs.dropFirst().first.map { run in
            (replay.position(of: replay.points[run.lowerBound - 1].time) + replay.position(of: replay.points[run.lowerBound].time)) / 2
        } ?? 0
        default: return replay.duration * 0.45
        }
    }
}

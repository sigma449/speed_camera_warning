import MapKit
import SpeedCamCore
import SwiftUI

/// 「記錄」按鈕。記錄中顯示經過時間，按了先確認才結束。
/// 地圖上維持黑底；測速頁可指定配合整頁的底色。
struct RideRecordButton: View {
    let start: Date?
    let onStart: () -> Void
    let onFinish: () -> Void
    let onDiscard: () -> Void
    var tint = Color.black.opacity(0.8)
    var displayTime: Date?
    @State private var confirmEnd = false

    var body: some View {
        Button {
            if start == nil { onStart() } else { confirmEnd = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: start == nil ? "record.circle" : "stop.fill")
                    .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.38))
                if let start {
                    if let displayTime {
                        elapsedText(since: start, at: displayTime)
                    } else {
                        TimelineView(.periodic(from: start, by: 1)) { context in
                            elapsedText(since: start, at: context.date)
                        }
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
            .background(tint, in: Capsule())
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

    private func elapsedText(since start: Date, at date: Date) -> some View {
        Text(RideLog.clock(date.timeIntervalSince(start))).monospacedDigit()
    }
}

/// 快速道路・高架的判斷進度；判斷在背景做，第一次打開舊紀錄要等一下。
enum RideExpressways {
    case computing
    case done(ExpresswayAnalysis)
    case failed(String)
}

/// 最大傾角的計算進度；騎完第一次打開才算，算完存進摘要。
enum RideLean {
    /// 汽車，或 2026-12-28 之前沒有存車種的紀錄：不顯示這一塊。
    case hidden
    case computing
    case done(LeanAnalysis)
    case failed(String)
}

/// 摘要裡的「回放這趟」。
enum RideReplayButtonState {
    /// 沒有可以回放的路線（定位點太少、整趟沒有移動）。
    case hidden
    /// 還在讀路線、算傾角。
    case preparing
    case ready(() -> Void)
}

enum LeanSide: Hashable {
    case left, right

    var title: String { self == .left ? "向左" : "向右" }

    func peak(in analysis: LeanAnalysis) -> LeanAnalysis.Peak? { self == .left ? analysis.left : analysis.right }
}

/// 點了清單的哪一項，地圖就放大到那裡。
enum RideFocus: Hashable {
    case segment(Int)
    case lean(LeanSide)
}

/// 路線記錄地圖的道路顏色（2026-12-22 設計圖方案 D）。避開提醒用的紅、黃、橘、綠，國道和快速道路・高架明暗差大，色弱也分得出來。
enum RideRouteStyle {
    static let freeway = UIColor(red: 0x2F / 255, green: 0x3B / 255, blue: 0x52 / 255, alpha: 1)
    static let expressway = UIColor(red: 0x3F / 255, green: 0xB5 / 255, blue: 0xA3 / 255, alpha: 1)
    static let surface = UIColor.systemBlue
    /// 編號圓牌：深色底白字，淺色、深色地圖都看得到。
    static let badge = UIColor(white: 0.12, alpha: 1)

    static func color(freeway: Bool) -> UIColor { freeway ? Self.freeway : expressway }
}

/// 一趟的地圖和數字。
struct RideDetailView: View {
    let summary: RideSummary
    /// nil 表示還在讀取。
    let points: [RidePoint]?
    let isMapDark: Bool
    var expressways: RideExpressways = .computing
    var lean: RideLean = .hidden
    var colors: RideRouteColors = .defaultValue
    var replay: RideReplayButtonState = .hidden
    /// 只給 CI 截圖：一打開就捲到這一塊。
    var initialBlock: Block?
    /// 只給 CI 截圖：一打開就像點了清單的這一項。
    var initialFocus: RideFocus?
    @State private var focus: RideFocus?
    @Environment(\.sizeCategory) private var textSize
    /// 傾角小圖跟著字級放大。
    @ScaledMetric(relativeTo: .title) private var leanDrawingHeight: CGFloat = 32

    enum Block: Hashable {
        case lean, expressways
    }

    private var segments: [ExpresswaySegment] {
        if case .done(let analysis) = expressways { return analysis.segments }
        return []
    }

    private var leanAnalysis: LeanAnalysis? {
        if case .done(let analysis) = lean { return analysis }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let points {
                    RideMap(points: points, segments: segments, lean: leanAnalysis, colors: colors, focus: focus, isDark: isMapDark)
                        .overlay(alignment: .topTrailing) {
                            if focus != nil {
                                Button { focus = nil } label: {
                                    Text("看全程")
                                        .font(.system(size: 17, weight: .semibold))
                                        .padding(.horizontal, 16)
                                        .frame(minHeight: 44)
                                        .background(Color.black.opacity(0.8), in: Capsule())
                                        .foregroundStyle(.white)
                                }
                                .buttonStyle(.plain)
                                .padding(12)
                            }
                        }
                } else {
                    ProgressView("讀取路線").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 260)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(Self.dates.string(from: summary.start, to: summary.end))
                            .font(.subheadline)
                        replayButton
                        topSpeed
                        grid(columns: 2) {
                            cell("總時間", RideLog.clock(summary.duration))
                            cell("行進時間", RideLog.clock(summary.movingSeconds))
                            cell("距離", Self.distance(summary.distanceMeters))
                            cell("行進中平均", summary.averageMovingSpeedKmh.map { "\(Int($0.rounded())) km/h" } ?? "－")
                        }
                        leanSection
                        expresswaySection
                        Text("G 值（估計）").font(.headline).padding(.top, 4)
                        grid(columns: 3) {
                            cell("加速最大", Self.force(summary.maxAccelerationG))
                            cell("煞車最大", Self.force(summary.maxBrakingG))
                            cell("過彎最大", Self.force(summary.maxCorneringG))
                        }
                        footnote("G 值由 GPS 的車速和方向變化推算，是約 3 秒的平均，瞬間急煞會偏低，僅供參考。")
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear {
                    if let initialFocus { focus = initialFocus }
                    guard let initialBlock else { return }
                    DispatchQueue.main.async { proxy.scrollTo(initialBlock, anchor: .top) }
                }
            }
        }
    }

    @ViewBuilder private var replayButton: some View {
        switch replay {
        case .hidden:
            EmptyView()
        case .preparing:
            HStack(spacing: 8) {
                ProgressView()
                Text("正在準備回放")
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, minHeight: 48)
        case .ready(let action):
            Button(action: action) {
                Label("回放這趟", systemImage: "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
            .accessibilityHint("看每一刻的車速和傾角")
        }
    }

    // MARK: 最大傾角

    @ViewBuilder private var leanSection: some View {
        switch lean {
        case .hidden:
            EmptyView()
        case .computing:
            leanTitle
            HStack(spacing: 8) {
                ProgressView()
                Text("正在計算這趟的傾角")
            }
            .font(.subheadline)
        case .failed(let message):
            leanTitle
            Text("算不出來：\(message)").font(.subheadline)
        case .done(let analysis):
            leanTitle
            if analysis.left == nil && analysis.right == nil {
                Text("這趟沒有明顯的彎，算不出傾角。").font(.subheadline)
            } else {
                grid(columns: 2) {
                    leanCell(.left, analysis.left)
                    leanCell(.right, analysis.right)
                }
                Text(Self.leanMethod(analysis.method))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                footnote(Self.leanNote(analysis))
            }
        }
    }

    private var leanTitle: some View {
        Text("最大傾角").font(.headline).padding(.top, 4).id(Block.lean)
    }

    /// 數字怎麼來的。只有真的偵測到才寫「口袋」。
    private static func leanMethod(_ method: LeanAnalysis.Method) -> String {
        switch method {
        case .gyroscope: return "手機固定在車上，用陀螺儀計算。"
        case .pocket: return "手機可能放在口袋，改用 GPS 估計。"
        case .mixed: return "部分路段手機可能在口袋，那幾段用 GPS 估計。"
        case .partial: return "部分路段的陀螺儀資料不夠，那幾段用 GPS 估計。"
        case .tooShort: return "騎太短，來不及校正，用 GPS 估計。"
        case .noSensor: return "沒有陀螺儀資料，用 GPS 估計。"
        }
    }

    private static func leanNote(_ analysis: LeanAnalysis) -> String {
        let shown = [analysis.left, analysis.right].compactMap { $0 }
        guard shown.contains(where: \.isEstimate) else { return "騎直線時會自動校正，僅供參考。" }
        return shown.allSatisfy(\.isEstimate) ? "GPS 每秒只有一筆，急彎會偏低，僅供參考。"
            : "寫「約」的是 GPS 估計：每秒只有一筆，急彎會偏低，僅供參考。"
    }

    /// 沒有明顯彎的那一側寫「－」，不能點。
    @ViewBuilder private func leanCell(_ side: LeanSide, _ peak: LeanAnalysis.Peak?) -> some View {
        if let peak {
            let isSelected = focus == .lean(side)
            Button { focus = isSelected ? nil : .lean(side) } label: {
                leanContent(side, peak)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(isSelected ? Color.white : .clear, lineWidth: 2))
                    .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(side.title)最大傾角\(peak.isEstimate ? "約" : "") \(Int(peak.degrees.rounded())) 度，時速 \(Int(peak.speedKmh.rounded())) 公里")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityHint(isSelected ? "再點一下看全程" : "在地圖上放大這個彎")
        } else {
            leanContent(side, nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(side.title)沒有明顯的彎")
        }
    }

    private func leanContent(_ side: LeanSide, _ peak: LeanAnalysis.Peak?) -> some View {
        HStack(alignment: .bottom, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(side.title).font(.footnote).foregroundStyle(BannerStyle.secondaryText)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if peak?.isEstimate == true {
                        Text("約").font(.subheadline.weight(.bold))
                    }
                    Text(peak.map { "\(Int($0.degrees.rounded()))°" } ?? "－")
                        .font(.title.weight(.heavy)).monospacedDigit()
                }
                .lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
            if let peak {
                LeanDrawing(degrees: side == .left ? -peak.degrees : peak.degrees)
                    .frame(width: leanDrawingHeight * 1.5, height: leanDrawingHeight)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(UIColor.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: 快速道路・高架

    @ViewBuilder private var expresswaySection: some View {
        Text("快速道路・高架").font(.headline).padding(.top, 4).id(Block.expressways)
        switch expressways {
        case .computing:
            HStack(spacing: 8) {
                ProgressView()
                Text("正在判斷這趟走過的快速道路和高架")
            }
            .font(.subheadline)
        case .failed(let message):
            Text("判斷不了：\(message)").font(.subheadline)
        case .done(let analysis):
            if analysis.segments.isEmpty {
                Text("這趟沒有走國道、快速道路或高架。").font(.subheadline)
            } else {
                Text("共 \(analysis.segments.count) 段・\(Self.distance(analysis.totalDistanceMeters))")
                    .font(.subheadline.weight(.semibold))
                if colors == .byRoadType { legend }
                ForEach(Array(analysis.segments.enumerated()), id: \.offset) { index, segment in
                    segmentRow(index, segment)
                }
            }
            footnote((analysis.usedBarometer ? "" : "這趟沒有氣壓資料，只用 GPS 判斷。")
                + "依 GPS 位置、行進方向（有氣壓資料時加上高度變化）和 OpenStreetMap 路網推算；旁邊有平行的平面道路時可能判斷錯，僅供參考。")
        }
    }

    /// 放大字時一列一個，才不會擠在一起。
    @ViewBuilder private var legend: some View {
        Group {
            if textSize.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 4) { legendItems }
            } else {
                HStack(spacing: 14) { legendItems }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("地圖顏色：國道深灰藍、快速道路和高架淺青綠、一般道路藍色")
    }

    @ViewBuilder private var legendItems: some View {
        legendItem("國道", RideRouteStyle.freeway)
        legendItem("快速道路・高架", RideRouteStyle.expressway)
        legendItem("一般道路", RideRouteStyle.surface)
    }

    private func legendItem(_ title: String, _ color: UIColor) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(Color(color)).frame(width: 22, height: 6)
                .overlay(Capsule().stroke(Color.white.opacity(0.9), lineWidth: 1))
            Text(title).font(.footnote)
        }
    }

    private func segmentRow(_ index: Int, _ segment: ExpresswaySegment) -> some View {
        let isSelected = focus == .segment(index)
        return Button { focus = isSelected ? nil : .segment(index) } label: {
            HStack(alignment: .top, spacing: 12) {
                RideSegmentBadge(number: index + 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(segment.name).font(.body.weight(.semibold))
                    Text("\(Self.clock.string(from: segment.start))–\(Self.clock.string(from: segment.end))・\(Self.distance(segment.distanceMeters))")
                        .font(.subheadline).monospacedDigit()
                    if let ends = Self.ends(segment) {
                        Text(ends).font(.subheadline)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .padding(.leading, colors == .byRoadType ? 14 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(UIColor.secondarySystemBackground))
            .overlay(alignment: .leading) {
                if colors == .byRoadType {
                    stripe(segment)
                        .frame(width: 8)
                        .clipShape(Capsule())
                        // 和圖例一樣加白框：深灰藍在深色卡片上才看得出來
                        .overlay(Capsule().stroke(Color.white.opacity(0.9), lineWidth: 1))
                        .padding(.vertical, 12)
                        .padding(.leading, 10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(isSelected ? Color.white : .clear, lineWidth: 2))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isSelected ? "再點一下看全程" : "在地圖上放大這一段")
    }

    /// 左邊色條：依時間比例畫出國道和快速道路・高架各占多少。
    private func stripe(_ segment: ExpresswaySegment) -> some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                ForEach(Array(segment.parts.enumerated()), id: \.offset) { _, part in
                    Rectangle().fill(Color(RideRouteStyle.color(freeway: part.isFreeway)))
                        .frame(height: proxy.size.height * part.end.timeIntervalSince(part.start)
                            / max(1, segment.duration))
                }
            }
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(BannerStyle.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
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

    /// 「汀州路上 → 信義路下」；OSM 沒有路名的那一頭就不寫。
    static func ends(_ segment: ExpresswaySegment) -> String? {
        switch (segment.from, segment.to) {
        case let (from?, to?): return "\(from)上 → \(to)下"
        case let (from?, nil): return "\(from)上"
        case let (nil, to?): return "\(to)下"
        default: return nil
        }
    }

    private static func force(_ value: Double?) -> String {
        value.map { String(format: "%.1f G", $0) } ?? "－"
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dates: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.locale = Locale(identifier: "zh_Hant_TW")
        formatter.dateTemplate = "yyyyMdEHmm"
        return formatter
    }()
}

/// 地面、垂直虛線和傾著的車：從車後面看，左右和騎的人一樣。
private struct LeanDrawing: View {
    /// 右傾為正。
    let degrees: Double

    var body: some View {
        Canvas { context, size in
            let foot = CGPoint(x: size.width / 2, y: size.height - 3)
            let faint = GraphicsContext.Shading.color(.white.opacity(0.55))
            var ground = Path()
            ground.move(to: CGPoint(x: 1, y: foot.y))
            ground.addLine(to: CGPoint(x: size.width - 1, y: foot.y))
            context.stroke(ground, with: faint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            var upright = Path()
            upright.move(to: foot)
            upright.addLine(to: CGPoint(x: foot.x, y: 1))
            context.stroke(upright, with: faint, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            let angle = CGFloat(degrees * .pi / 180), length = size.height * 0.75
            var bike = Path()
            bike.move(to: foot)
            bike.addLine(to: CGPoint(x: foot.x + length * sin(angle), y: foot.y - length * cos(angle)))
            context.stroke(bike, with: .color(.white), style: StrokeStyle(lineWidth: size.height * 0.16, lineCap: .round))
        }
        .accessibilityHidden(true)
    }
}

/// 清單和地圖共用的段落編號圓牌。
struct RideSegmentBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.system(size: 15, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Circle().fill(Color(RideRouteStyle.badge)))
            .overlay(Circle().stroke(Color.white, lineWidth: 2))
            .accessibilityLabel("第 \(number) 段")
    }
}

/// 讀檔後顯示一趟；主畫面剛結束的記錄和設定的清單共用。
struct RideDetailScreen: View {
    let entry: RideEntry
    let recorder: RideRecorder
    let isDaylight: Bool
    @AppStorage(AppPreferences.mapBaseStyleKey) private var mapStyle = MapBaseStyle.defaultStyle
    @AppStorage(AppPreferences.rideRouteColorsKey) private var colors = RideRouteColors.defaultValue
    @State private var points: [RidePoint]?
    @State private var expressways = RideExpressways.computing
    @State private var lean = RideLean.computing
    @State private var errorMessage: String?
    @State private var replay: RideReplay?
    @State private var isPreparing = true
    @State private var isReplaying = false

    private var isMotorcycle: Bool { entry.summary.vehicle?.isMotorcycle == true }
    private var isMapDark: Bool { MapBaseStyle.resolved(stored: mapStyle).isDark(daylight: isDaylight) }
    private var leanAnalysis: LeanAnalysis? {
        if case .done(let analysis) = lean { return analysis }
        return nil
    }

    var body: some View {
        RideDetailView(summary: entry.summary, points: points, isMapDark: isMapDark,
                       expressways: expressways, lean: isMotorcycle ? lean : .hidden, colors: colors,
                       replay: isPreparing ? .preparing : replay == nil ? .hidden : .ready { isReplaying = true })
            .fullScreenCover(isPresented: $isReplaying) {
                if let replay {
                    RideReplayView(model: RideReplayModel(replay: replay, lean: leanAnalysis), isMapDark: isMapDark) {
                        isReplaying = false
                    }
                }
            }
            .navigationTitle("路線記錄")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                do {
                    points = try await recorder.points(of: entry)
                } catch {
                    points = []
                    errorMessage = error.localizedDescription
                }
                // 傾角比較快，先算
                if isMotorcycle {
                    do {
                        let analysis = try await recorder.lean(for: entry)
                        lean = analysis.map(RideLean.done) ?? .hidden
                    } catch {
                        lean = .failed(error.localizedDescription)
                    }
                }
                if let points { replay = RideReplay(points: points, lean: leanAnalysis?.track) }
                isPreparing = false
                // 舊紀錄或判斷方法更新後第一次打開才算，算完存進摘要，下次直接顯示
                do {
                    let analysis = try await recorder.expressways(for: entry)
                    expressways = .done(analysis)
                } catch {
                    expressways = .failed(error.localizedDescription)
                }
            }
            .alert("讀不到這趟的路線", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
    }
}

/// 設定 →「路線記錄」區塊；截圖用記憶體 Binding，不讀寫偏好。
struct RideSettingsSection<Destination: View>: View {
    var selection: Binding<RideRouteColors>? = nil
    let destination: () -> Destination

    var body: some View {
        if let selection {
            Self.section(selection, destination)
        } else {
            StoredSelection(destination: destination)
        }
    }

    // 僅正式畫面建立 AppStorage；截圖使用記憶體 Binding。
    private struct StoredSelection: View {
        let destination: () -> Destination
        @AppStorage(AppPreferences.rideRouteColorsKey) private var colors = RideRouteColors.defaultValue
        var body: some View { RideSettingsSection<Destination>.section($colors, destination) }
    }

    private static func section(_ selection: Binding<RideRouteColors>, _ destination: @escaping () -> Destination) -> some View {
        Section {
            NavigationLink(destination: destination) {
                Text("查看路線、傾角、快速道路・高架、最高車速和 G 值").frame(minHeight: 44)
            }
            Picker("路線顏色", selection: selection) {
                ForEach(RideRouteColors.allCases) { Text($0.title).tag($0) }
            }
            .frame(minHeight: 44)
        } header: {
            Text("路線記錄")
        } footer: {
            Text("依道路種類分色：國道深灰藍、快速道路和高架淺青綠、其他道路藍色。選「整條藍色」時，快速道路・高架只看清單和地圖上的編號。最大傾角只有車種選機車時才會算。")
        }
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

/// 整條路線放進畫面，起點綠、終點紅；快速道路・高架加編號，選「依道路種類分色」時另外上色。
/// 點清單的某一段或某一側的傾角，就放大到那裡。iOS 15 起共用 MKMapView。
private struct RideMap: UIViewRepresentable {
    let points: [RidePoint]
    let segments: [ExpresswaySegment]
    let lean: LeanAnalysis?
    let colors: RideRouteColors
    let focus: RideFocus?
    let isDark: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Container {
        let container = Container()
        let map = container.map
        map.delegate = context.coordinator
        map.pointOfInterestFilter = MKPointOfInterestFilter(including: MapBaseStyle.keptPlaceCategories)
        let path = points.map(\.point.coordinate)
        if let first = path.first, let last = path.last {
            let line = MKPolyline(coordinates: path, count: path.count)
            context.coordinator.styles[ObjectIdentifier(line)] = Style(color: RideRouteStyle.surface, width: 5)
            map.addOverlay(line)
            map.addAnnotations([End(title: "起點", coordinate: first), End(title: "終點", coordinate: last)])
            container.route = line.boundingMapRect
        }
        return container
    }

    func updateUIView(_ container: Container, context: Context) {
        container.map.overrideUserInterfaceStyle = isDark ? .dark : .light
        let coordinator = context.coordinator
        let key = colors.rawValue + segments.map { "|\($0.start.timeIntervalSince1970)-\($0.end.timeIntervalSince1970)" }.joined()
        if key != coordinator.drawn {
            coordinator.drawn = key
            draw(on: container.map, coordinator)
        }
        if focus != coordinator.focused {
            coordinator.focused = focus
            if let corner = coordinator.corner { container.map.removeAnnotation(corner) }
            coordinator.corner = nil
            // 上方多留空間，段落編號和傾角才不會被右上角的「看全程」蓋住（按鈕下緣 56 pt＋圓牌半徑 14 pt）
            if case .segment(let index)? = focus, segments.indices.contains(index), let part = path(of: segments[index]) {
                container.show(part, animated: true, top: 76)
            } else if case .lean(let side)? = focus, let analysis = lean, let peak = side.peak(in: analysis) {
                let corner = Corner(side: side, peak: peak)
                coordinator.corner = corner
                container.map.addAnnotation(corner)
                container.show(Self.surroundings(of: corner.coordinate), animated: true, top: 76, minimumMeters: 0)
            } else if let route = container.route {
                container.show(route, animated: true)
            }
        }
    }

    private func path(of segment: ExpresswaySegment) -> MKMapRect? {
        let part = RideLog.slice(points, from: segment.start, to: segment.end).map(\.coordinate)
        return part.isEmpty ? nil : MKPolyline(coordinates: part, count: part.count).boundingMapRect
    }

    /// 那個彎的前後左右：畫面寬約 360 公尺，看得出是哪個彎。
    private static func surroundings(of center: CLLocationCoordinate2D) -> MKMapRect {
        let point = MKMapPoint(center), meter = MKMapPointsPerMeterAtLatitude(center.latitude)
        return MKMapRect(x: point.x - 150 * meter, y: point.y - 75 * meter, width: 300 * meter, height: 150 * meter)
    }

    /// 先畫所有白邊再畫顏色，相鄰兩段的白邊才不會蓋到彼此的顏色。
    private func draw(on map: MKMapView, _ coordinator: Coordinator) {
        map.removeOverlays(coordinator.segmentOverlays)
        map.removeAnnotations(coordinator.badges)
        coordinator.segmentOverlays = []
        coordinator.badges = []
        var casings: [MKPolyline] = []
        var lines: [MKPolyline] = []
        for (index, segment) in segments.enumerated() {
            if let start = RideLog.slice(points, from: segment.start, to: segment.start).first {
                coordinator.badges.append(Badge(number: index + 1, coordinate: start.coordinate))
            }
            guard colors == .byRoadType else { continue }
            for part in segment.parts {
                let coordinates = RideLog.slice(points, from: part.start, to: part.end).map(\.coordinate)
                guard coordinates.count >= 2 else { continue }
                let casing = MKPolyline(coordinates: coordinates, count: coordinates.count)
                let line = MKPolyline(coordinates: coordinates, count: coordinates.count)
                coordinator.styles[ObjectIdentifier(casing)] = Style(color: .white, width: 10)
                coordinator.styles[ObjectIdentifier(line)] = Style(color: RideRouteStyle.color(freeway: part.isFreeway), width: 6)
                casings.append(casing)
                lines.append(line)
            }
        }
        coordinator.segmentOverlays = casings + lines
        map.addOverlays(coordinator.segmentOverlays)
        map.addAnnotations(coordinator.badges)
    }

    /// 等有實際大小才縮放，否則會用 0×0 算出錯的範圍。
    final class Container: UIView {
        let map = MKMapView()
        var route: MKMapRect? { didSet { if let route { show(route, animated: false) } } }
        private var pending: (rect: MKMapRect, animated: Bool, top: CGFloat, minimumMeters: Double)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(map)
        }

        required init?(coder: NSCoder) { fatalError("只由程式建立") }

        /// 很短的一段也至少顯示約 300 公尺寬。
        func show(_ rect: MKMapRect, animated: Bool, top: CGFloat = 48, minimumMeters: Double = 300) {
            pending = (rect, animated, top, minimumMeters)
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            map.frame = bounds
            guard let pending, bounds.width > 0, bounds.height > 0 else { return }
            self.pending = nil
            let rect = pending.rect
            let minimum = pending.minimumMeters * MKMapPointsPerMeterAtLatitude(MKMapPoint(x: rect.midX, y: rect.midY).coordinate.latitude)
            let padded = rect.insetBy(dx: -max(0, minimum - rect.width) / 2, dy: -max(0, minimum - rect.height) / 2)
            map.setVisibleMapRect(padded, edgePadding: UIEdgeInsets(top: pending.top, left: 32, bottom: 24, right: 32),
                                  animated: pending.animated)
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

    struct Style {
        let color: UIColor
        let width: CGFloat
    }

    final class Badge: NSObject, MKAnnotation {
        let number: Int
        let coordinate: CLLocationCoordinate2D

        init(number: Int, coordinate: CLLocationCoordinate2D) {
            self.number = number
            self.coordinate = coordinate
        }
    }

    /// 傾角最大的那個彎：深色圓點，旁邊寫「右 41°・52 km/h」。
    final class Corner: NSObject, MKAnnotation {
        let coordinate: CLLocationCoordinate2D
        let text: String
        let spoken: String
        /// 彎的外側（正北起算的角度）：字放這邊才不會蓋住彎裡的路線。不知道行向就放上面。
        let outward: Double

        init(side: LeanSide, peak: LeanAnalysis.Peak) {
            coordinate = peak.point.coordinate
            let degrees = Int(peak.degrees.rounded()), speed = Int(peak.speedKmh.rounded()), about = peak.isEstimate ? "約 " : ""
            text = "\(side == .left ? "左" : "右") \(about)\(degrees)°・\(speed) km/h"
            spoken = "\(side.title)傾角最大的彎，\(about)\(degrees) 度，時速 \(speed) 公里"
            outward = peak.course.map { $0 + (side == .left ? 90 : -90) } ?? 0
        }
    }

    final class CornerView: MKAnnotationView {
        init(corner: Corner) {
            super.init(annotation: corner, reuseIdentifier: nil)
            frame = CGRect(x: 0, y: 0, width: 18, height: 18)
            let dot = UIView(frame: bounds)
            Self.style(dot)
            let label = UILabel()
            label.text = corner.text
            label.font = .systemFont(ofSize: 17, weight: .bold)
            label.textColor = .white
            label.sizeToFit()
            let pill = UIView(frame: label.bounds.insetBy(dx: -14, dy: -7))
            Self.style(pill)
            label.center = CGPoint(x: pill.bounds.midX, y: pill.bounds.midY)
            pill.addSubview(label)
            // 往外側推到剛好離開圓點
            let angle = CGFloat(corner.outward * .pi / 180), across = sin(angle), up = cos(angle)
            let sideways = (pill.bounds.width / 2 + 15) / max(abs(across), 0.001)
            let vertical = (pill.bounds.height / 2 + 15) / max(abs(up), 0.001)
            let reach = min(sideways, vertical)
            pill.center = CGPoint(x: bounds.midX + across * reach, y: bounds.midY - up * reach)
            addSubview(pill)
            addSubview(dot)
            displayPriority = .required
            zPriority = .max
            isAccessibilityElement = true
            accessibilityLabel = corner.spoken
        }

        required init?(coder: NSCoder) { fatalError("只由程式建立") }

        /// 和編號圓牌同樣外觀：深色底、白框。
        private static func style(_ view: UIView) {
            view.backgroundColor = RideRouteStyle.badge
            view.layer.cornerRadius = view.bounds.height / 2
            view.layer.borderColor = UIColor.white.cgColor
            view.layer.borderWidth = 2
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var styles: [ObjectIdentifier: Style] = [:]
        var segmentOverlays: [MKPolyline] = []
        var badges: [Badge] = []
        var corner: Corner?
        var drawn: String?
        var focused: RideFocus?

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            let style = styles[ObjectIdentifier(line)] ?? Style(color: RideRouteStyle.surface, width: 5)
            renderer.strokeColor = style.color
            renderer.lineWidth = style.width
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let badge = annotation as? Badge {
                let view = MKAnnotationView(annotation: badge, reuseIdentifier: nil)
                view.image = Self.badgeImage(badge.number)
                view.displayPriority = .required
                view.isAccessibilityElement = true
                view.accessibilityLabel = "第 \(badge.number) 段"
                return view
            }
            if let corner = annotation as? Corner { return CornerView(corner: corner) }
            guard let end = annotation as? End else { return nil }
            let view = MKMarkerAnnotationView(annotation: end, reuseIdentifier: nil)
            let isStart = end.title == "起點"
            view.markerTintColor = isStart ? .systemGreen : .systemRed
            view.glyphText = isStart ? "起" : "終"
            view.titleVisibility = .hidden
            view.displayPriority = .required
            return view
        }

        /// 和清單的 `RideSegmentBadge` 同樣外觀：深色圓、白框、白字。
        private static func badgeImage(_ number: Int) -> UIImage {
            let size = CGSize(width: 28, height: 28)
            return UIGraphicsImageRenderer(size: size).image { _ in
                let circle = UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
                RideRouteStyle.badge.setFill()
                circle.fill()
                UIColor.white.setStroke()
                circle.lineWidth = 2
                circle.stroke()
                let text = "\(number)" as NSString
                let font = UIFont.systemFont(ofSize: 15, weight: .bold)
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
                let textSize = text.size(withAttributes: attributes)
                text.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2),
                          withAttributes: attributes)
            }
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

    /// 示意線每個轉折點相隔 30 秒；兩段快速道路・高架，第一段前半國道、後半快速道路，名稱取最長的情況。
    private static let demoPoints: [RidePoint] = {
        let start = samples[0].summary.start.addingTimeInterval(600)
        return MapItems.coordinates(of: MapAppearance.demoPolyline).enumerated().map { index, point in
            RidePoint(time: start.addingTimeInterval(Double(index) * 30), point: point, accuracy: 5, speedMps: 15,
                      course: nil)
        }
    }()

    private static func demoAnalysis(usedBarometer: Bool) -> ExpresswayAnalysis {
        let t = { (index: Double) in demoPoints[0].time.addingTimeInterval(index * 30) }
        let point = { (index: Int) in demoPoints[index].point }
        return ExpresswayAnalysis(usedBarometer: usedBarometer, segments: [
            ExpresswaySegment(start: t(1.5), end: t(6), name: "國道3號、東西向快速公路 快官霧峰線", from: "環中路八段",
                              to: "彰化東外環道", distanceMeters: 6_144, elevatedFraction: 0.87, startPoint: point(1),
                              endPoint: point(6), parts: [ExpresswayPart(start: t(1.5), end: t(4), isFreeway: true),
                                                          ExpresswayPart(start: t(4), end: t(6), isFreeway: false)]),
            ExpresswaySegment(start: t(9), end: t(13), name: "建國高架道路", from: "汀州路三段", to: nil,
                              distanceMeters: 3_820, elevatedFraction: 0.95, startPoint: point(9), endPoint: point(13),
                              parts: [ExpresswayPart(start: t(9), end: t(13), isFreeway: false)]),
        ])
    }

    /// 示意線的第幾個轉折點；行向取前後兩點的方位。
    private static func demoPeak(_ index: Int, _ degrees: Double, _ kmh: Double, isEstimate: Bool = false) -> LeanAnalysis.Peak {
        let point = demoPoints[index]
        return LeanAnalysis.Peak(degrees: degrees, time: point.time, speedKmh: kmh, point: point.point,
                                 course: GeoMath.bearing(from: demoPoints[index - 1].point, to: demoPoints[index + 1].point),
                                 isEstimate: isEstimate)
    }

    private static let demoLean = LeanAnalysis(method: .gyroscope, left: demoPeak(7, 38, 48), right: demoPeak(6, 41, 52))

    var body: some View {
        Group {
            if Self.scenario.hasPrefix("replay") {
                RideReplayGallery(scenario: Self.scenario)
            } else {
                pages
            }
        }
        .frame(maxWidth: 375)
        .frame(maxWidth: .infinity)
    }

    private var pages: some View {
        AdaptiveNavigationStack {
            switch Self.scenario {
            case "recording": mainScreen
            case "summary": detail(.done(Self.demoAnalysis(usedBarometer: true)), lean: .done(Self.demoLean), colors: .byRoadType)
            case let name where name.hasPrefix("lean"): leanDetail(name)
            case "summary-blue": detail(.done(Self.demoAnalysis(usedBarometer: true)), colors: .singleBlue)
            case "summary-gps": detail(.done(Self.demoAnalysis(usedBarometer: false)), colors: .byRoadType)
            case "summary-selected":
                detail(.done(Self.demoAnalysis(usedBarometer: true)), colors: .byRoadType, focus: .segment(0))
            case "summary-dark": detail(.done(Self.demoAnalysis(usedBarometer: true)), colors: .byRoadType, isMapDark: true)
            case "summary-computing": detail(.computing, colors: .byRoadType)
            case "summary-none": detail(.done(ExpresswayAnalysis(usedBarometer: true, segments: [])), colors: .byRoadType)
            case "list", "empty":
                RideList(entries: Self.scenario == "list" ? Self.samples : [], unreadable: 0, onDelete: { _ in },
                         destination: { RideDetailView(summary: $0.summary, points: [], isMapDark: false) })
            case "settings":
                Form {
                    RideSettingsSection(selection: .constant(.byRoadType)) { EmptyView() }
                }
                .navigationTitle("設定")
                .navigationBarTitleDisplayMode(.inline)
            default: Text("無效的路線記錄 gallery 情境：\(Self.scenario)")
            }
        }
    }

    /// 最大傾角：固定、點右彎、口袋（點左彎、深色地圖）、部分在口袋、只有一側、沒有彎、計算中。
    @ViewBuilder private func leanDetail(_ name: String) -> some View {
        let expressways = RideExpressways.done(ExpresswayAnalysis(usedBarometer: true, segments: []))
        switch name {
        case "lean": detail(expressways, lean: .done(Self.demoLean))
        case "lean-selected": detail(expressways, lean: .done(Self.demoLean), focus: .lean(.right))
        case "lean-pocket":
            detail(expressways, lean: .done(LeanAnalysis(method: .pocket, left: Self.demoPeak(7, 34, 48, isEstimate: true),
                                                         right: Self.demoPeak(6, 36, 52, isEstimate: true))),
                   isMapDark: true, focus: .lean(.left))
        case "lean-mixed":
            detail(expressways, lean: .done(LeanAnalysis(method: .mixed, left: Self.demoPeak(7, 33, 48, isEstimate: true),
                                                         right: Self.demoPeak(12, 41, 52))), focus: .lean(.right))
        case "lean-one-side":
            detail(expressways, lean: .done(LeanAnalysis(method: .partial, left: nil, right: Self.demoPeak(6, 24, 31))))
        case "lean-none": detail(expressways, lean: .done(LeanAnalysis(method: .gyroscope, left: nil, right: nil)))
        case "lean-computing": detail(.computing, lean: .computing)
        default: Text("無效的路線記錄 gallery 情境：\(name)")
        }
    }

    /// 「-galleryMiddle」捲到傾角或快速道路・高架那一段（放大字時在第一頁看不到）。
    private func detail(_ expressways: RideExpressways, lean: RideLean = .hidden, colors: RideRouteColors = .byRoadType,
                        isMapDark: Bool = false, focus: RideFocus? = nil) -> some View {
        let block: RideDetailView.Block = Self.scenario.hasPrefix("lean") ? .lean : .expressways
        return RideDetailView(summary: Self.samples[0].summary, points: Self.demoPoints, isMapDark: isMapDark,
                              expressways: expressways, lean: lean, colors: colors, replay: .ready {},
                              initialBlock: Self.scrollToMiddle ? block : nil, initialFocus: focus)
            .navigationTitle("路線記錄")
            .navigationBarTitleDisplayMode(.inline)
    }

    private static let scrollToMiddle = ProcessInfo.processInfo.arguments.contains("-galleryMiddle")

    /// 底部操作區在淺色地圖上的樣子：左邊記錄、右邊既有按鈕和切換提示。
    private var mainScreen: some View {
        VStack(spacing: 8) {
            Spacer()
            RideControlsRow(rideStart: Date(timeIntervalSince1970: 0), toast: "行進方向朝上",
                            displayTime: Date(timeIntervalSince1970: 3_723), onFinish: {}, onDiscard: {}) {
                QuickCameraButton(isEnabled: true) {}
                Image(systemName: "location.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 48, height: 48)
                    .background(.regularMaterial, in: Circle())
                    .foregroundStyle(.blue)
            }
            BottomBar(isCruising: true, currentSpeedKmh: 48, speedLimit: 50, isOverspeed: false,
                      onSpeedPage: {}, onStartCruise: {}, onSearch: {}, onEndNavigation: {}, onToggleMore: {})
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .background { Color(white: 0.9).ignoresSafeArea() }
        .navigationBarHidden(true)
    }
}

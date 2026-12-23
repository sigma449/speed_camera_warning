import Foundation

/// 區間測速事件。
public enum SectionEvent: Equatable, Sendable {
    /// 接近區間起點（每段只提醒一次）。distance 為目前到起點的距離。
    case approaching(section: SpeedSection, distance: Double)
    /// 進入區間。minimumSeconds 為含安全餘裕的最短秒數。
    case entered(section: SpeedSection, minimumSeconds: Int)
    /// 倒數提醒：還有幾秒（每分鐘一次，以及最後 30、10 秒）。
    case remaining(seconds: Int)
    /// 倒數歸零：之後依速限行駛即可。
    case zeroReached
    /// 通過終點。averageKmh 以「區間長度 ÷ 實際花費時間」計算，和執法方式相同。
    case completed(section: SpeedSection, averageKmh: Double, withinLimit: Bool)
    /// 中途離開區間（例如下交流道），停止追蹤。
    case aborted(section: SpeedSection)
    /// 區間超速語音（再次超速仍受語音冷卻限制）；嗶聲由 overspeedBeep 獨立處理。
    case overspeedStarted(threshold: Int)
    /// 持續超速，每隔設定秒數嗶一聲。
    case overspeedBeep
    /// 恢復到門檻以內，或離開區間。
    case overspeedEnded
}

/// 區間測速目前的狀態（畫面與 Live Activity 顯示用）。
public struct SectionStatus: Equatable, Sendable {
    public var section: SpeedSection
    public var startTime: Date
    public var elapsed: TimeInterval
    /// 含安全餘裕的最短秒數。
    public var minimumSeconds: Double
    /// 還要至少幾秒才能到終點（0 表示已可依速限行駛）。
    public var remainingSeconds: Double
    /// 最早可以抵達終點的時間（Live Activity 用它做自動倒數）。
    public var earliestExit: Date
    public var traveledMeters: Double
    public var remainingMeters: Double
    /// 目前的平均時速。
    public var averageKmh: Double
    /// 剩下的路建議不要超過的時速。
    public var suggestedMaxKmh: Double
    /// 計算用的時速（速限＋區間容許值）。
    public var effectiveLimitKmh: Double
    /// 與聲音共用的超速狀態；歸零或定位中斷太久後為 false。
    public var isOverspeed: Bool

    public init(section: SpeedSection, startTime: Date, elapsed: TimeInterval, minimumSeconds: Double,
                remainingSeconds: Double, earliestExit: Date, traveledMeters: Double, remainingMeters: Double,
                averageKmh: Double, suggestedMaxKmh: Double, effectiveLimitKmh: Double,
                isOverspeed: Bool = false) {
        self.section = section
        self.startTime = startTime
        self.elapsed = elapsed
        self.minimumSeconds = minimumSeconds
        self.remainingSeconds = remainingSeconds
        self.earliestExit = earliestExit
        self.traveledMeters = traveledMeters
        self.remainingMeters = remainingMeters
        self.averageKmh = averageKmh
        self.suggestedMaxKmh = suggestedMaxKmh
        self.effectiveLimitKmh = effectiveLimitKmh
        self.isOverspeed = isOverspeed
    }

    /// 倒數秒數（無條件進位成整數，畫面顯示用）。
    public var remainingWholeSeconds: Int { Int(remainingSeconds.rounded(.up)) }

    /// 建議時速（無條件捨去，偏保守）：剩下的路照這個時速以下開，平均就不會超過「速限＋容許值」。
    public var suggestedWholeKmh: Int { Int(suggestedMaxKmh.rounded(.down)) }
}

/// 正在接近的區間（畫面與 Live Activity 顯示用）。
public struct SectionApproach: Equatable, Sendable {
    public var section: SpeedSection
    public var distance: Double

    public init(section: SpeedSection, distance: Double) {
        self.section = section
        self.distance = distance
    }

    /// 橫幅沿用照相點的版面：同一種提醒長得一樣，不用多一種畫面。
    public var asCameraTarget: CameraTarget {
        let camera = Camera(id: "section-approach-\(section.id)", type: .section,
                            lat: section.start.lat, lon: section.start.lon,
                            speedLimit: section.speedLimit, address: section.shortName)
        return CameraTarget(camera: camera, distance: distance, phase: .pre, isOverspeed: false)
    }
}

public struct SectionResult: Equatable, Sendable {
    public var events: [SectionEvent]
    public var status: SectionStatus?
    public var approach: SectionApproach?

    public init(events: [SectionEvent], status: SectionStatus?, approach: SectionApproach? = nil) {
        self.events = events
        self.status = status
        self.approach = approach
    }
}

/// 區間測速追蹤器：
/// - 接近起點時預告一次（距離和一般照相相同：速限 ≥ 80 為 600 m，其他 300 m）
/// - 經過起點時開始計時；沒有定位時（隧道）依最後的車速推算
/// - 倒數 = 區間長度 ÷（速限＋區間容許值）×（1 + 安全餘裕）− 已經過秒數
/// - 區間內車速超過「速限＋區間容許值」時，每隔固定秒數嗶一聲
/// - 倒數每跨過一個整分鐘提醒一次，最後 30、10 秒再各提醒一次，歸零時提醒一次
public final class SectionSpeedTracker {
    public enum LengthUpdateError: LocalizedError, Equatable {
        case invalidLength, unknownSection

        public var errorDescription: String? {
            switch self {
            case .invalidLength: return "區間長度必須是大於零的有限數值"
            case .unknownSection: return "找不到要更新長度的區間"
            }
        }
    }

    public var settings: AlertSettings
    public private(set) var sections: [SpeedSection]
    /// 超過這個秒數沒有新定位，`tick` 才開始依時間推算。
    public var gpsGapSeconds: TimeInterval = 2.5
    /// 沒經過起點的判定範圍、但已經在區間前段時，這個距離內仍算剛進入區間（公尺）。
    public var lateEntryDistance: Double = 300
    /// 判斷「走在區間路線上」的橫向距離（公尺）。
    public var onPathDistance: Double = 50
    /// 段內迴轉後，離區間路線這麼遠才算離開那段路，恢復正常的進入判斷（公尺）。
    public var leftSectionDistance: Double = 200

    private struct Active {
        var section: SpeedSection
        var startTime: Date
        var minimumSeconds: Double
        var traveled: Double
        var lastPoint: GeoPoint
        var lastTime: Date
        var pendingMilestones: [Int]
        var zeroAnnounced: Bool
        var minEndDistance: Double
        var minEndTime: Date?
        var expectedTravelMeters: Double
        var isOverspeed = false
        var lastBeep: Date?
        var lastOverspeedVoice: Date?
        /// 最後一次照距離算出來的建議時速，最後一小段沿用。
        var suggestedKmh: Double?
        var progress: ProgressSample?
        var reverseSince: Date?
        var reverseFrom = 0.0
        var reverseSamples = 0
    }

    private struct ProgressSample {
        var along: Double
        var point: GeoPoint
        var time: Date
    }

    /// 等待順向越過起點；無法內插時保留最接近起點的定位作為備案。
    private struct Arming {
        var section: SpeedSection
        var minDistance: Double
        var minTime: Date
        var minPoint: GeoPoint
    }

    /// 起點前候選；進入提醒距離後才預告及顯示。
    private struct Approaching {
        var section: SpeedSection
        var distance: Double
        var minDistance: Double
        var announced = false
    }

    private var active: Active?
    private var arming: Arming?
    private var approaching: Approaching?
    private var lastCourse: Double?
    private var lastFix: VehicleFix?
    private var recentlyFinished: [String: Date] = [:]
    /// 已經預告過的區間，同一段不重複預告。
    private var announcedApproach: [String: Date] = [:]
    private var requiresGateReentry: Set<String> = []

    public init(sections: [SpeedSection], settings: AlertSettings = AlertSettings()) {
        self.sections = sections
        self.settings = settings
    }

    public func replaceSections(_ sections: [SpeedSection]) {
        self.sections = sections
        reset()
    }

    /// 背景長度修正不重設追蹤；下一次輸出沿用原起始時間重算倒數。
    public func updateLength(_ length: Double, forSectionID id: String) throws {
        guard length.isFinite, length > 0 else { throw LengthUpdateError.invalidLength }
        guard sections.contains(where: { $0.id == id }) else { throw LengthUpdateError.unknownSection }
        for i in sections.indices where sections[i].id == id { sections[i].lengthMeters = length }
        if var a = active, a.section.id == id {
            a.section.lengthMeters = length
            a.expectedTravelMeters = max(length, GeoMath.length(of: a.section.displayPath))
            active = a
        }
        if arming?.section.id == id { arming?.section.lengthMeters = length }
        if approaching?.section.id == id { approaching?.section.lengthMeters = length }
    }

    /// 貼齊後的路形也交給追蹤器，但不重設正在進行的倒數。
    public func updatePath(_ path: [GeoPoint], forSectionID id: String) {
        guard path.count >= 2 else { return }
        for i in sections.indices where sections[i].id == id { sections[i].path = path }
        if var a = active, a.section.id == id {
            a.section.path = path
            a.expectedTravelMeters = max(a.section.lengthMeters, GeoMath.length(of: path))
            a.progress = nil
            a.reverseSince = nil
            a.reverseSamples = 0
            active = a
        }
        if arming?.section.id == id { arming?.section.path = path }
        if approaching?.section.id == id { approaching?.section.path = path }
    }

    public func reset() {
        active = nil
        arming = nil
        approaching = nil
        lastCourse = nil
        lastFix = nil
        recentlyFinished.removeAll()
        announcedApproach.removeAll()
        requiresGateReentry.removeAll()
    }

    public var isActive: Bool { active != nil }

    /// 依最短秒數產生要提醒的時間點（由大到小）。
    public static func milestones(forMinimumSeconds minSec: Double, finalCountdown: Bool) -> [Int] {
        var result: [Int] = []
        var m = Int(minSec.rounded(.down)) / 60 * 60
        if Double(m) >= minSec { m -= 60 }
        while m >= 60 {
            result.append(m)
            m -= 60
        }
        if finalCountdown {
            // 短的區間（辛亥隧道只要 31 秒）進入時的語音還沒念完，不要馬上接「還有 30 秒」
            for extra in [30, 10] where minSec - Double(extra) >= 10 {
                result.append(extra)
            }
        }
        return result.sorted(by: >)
    }

    public func process(_ fix: VehicleFix) -> SectionResult {
        guard fix.isReliable else {
            if let result = tick(now: fix.timestamp) { return result }
            var events: [SectionEvent] = []
            if var a = active, refreshMinimum(&a, now: fix.timestamp) {
                updateCountdown(&a, now: fix.timestamp, events: &events)
                clearInvalidOverspeed(&a, last: lastFix, now: fix.timestamp, events: &events)
                active = a
            }
            return SectionResult(events: events, status: makeStatus(now: fix.timestamp), approach: currentApproach)
        }
        if let course = fix.course, course >= 0, fix.speedKmh >= settings.minimumSpeedForCourse {
            lastCourse = GeoMath.normalize(course)
        }
        recentlyFinished = recentlyFinished.filter { fix.timestamp.timeIntervalSince($0.value) < 300 }
        announcedApproach = announcedApproach.filter { fix.timestamp.timeIntervalSince($0.value) < 300 }
        // 離開那段路就不用再等越過起點；還在路上時，段內再迴轉不能當成剛進入
        requiresGateReentry = requiresGateReentry.filter { id in
            sections.contains {
                $0.id == id && RoadSnapping.distance(from: fix.point, to: $0.displayPath) <= leftSectionDistance
            }
        }
        let previousFix = lastFix
        lastFix = fix

        var events: [SectionEvent] = []

        if active != nil {
            advance(fix: fix, previousFix: previousFix, events: &events)
        } else if let entered = updateArming(fix, previousFix: previousFix) ?? lateEntry(fix) {
            begin(entered, events: &events)
            // 啟動時可能已經過了起點幾秒，立刻檢查倒數提醒。
            advance(fix: fix, previousFix: previousFix, events: &events)
        } else {
            updateApproach(fix, events: &events)
        }

        guard let status = makeStatus(now: fix.timestamp) else {
            return SectionResult(events: events, status: nil, approach: currentApproach)
        }
        return SectionResult(events: events, status: status)
    }

    /// 沒有新定位時（隧道、訊號差）由 App 每秒呼叫，依最後的車速和時間推算。
    /// 定位正常時回傳 nil，表示沒有要更新的內容。
    public func tick(now: Date) -> SectionResult? {
        guard let last = lastFix, now.timeIntervalSince(last.timestamp) >= gpsGapSeconds else { return nil }
        var events: [SectionEvent] = []

        if active == nil, var ap = approaching, let heading = lastCourse,
           last.speedKmh >= settings.minimumSpeedForCourse,
           canEstimateStart(of: ap.section, from: last.point, heading: heading) {
            let moved = max(0, last.speedMps) * now.timeIntervalSince(last.timestamp)
            ap.distance = max(0, GeoMath.distance(last.point, ap.section.start) - moved)
            approaching = ap
            announceApproach(now: now, events: &events)
        }
        if active == nil, let entered = enterWithoutFix(last: last, now: now) {
            begin(entered, events: &events)
        }
        if var a = active {
            updateCountdown(&a, now: now, events: &events)
            clearInvalidOverspeed(&a, last: last, now: now, events: &events)
            a.reverseSince = nil
            a.reverseSamples = 0
            a.progress = nil
            active = a
            return SectionResult(events: events, status: makeStatus(now: now, assumedSpeed: last.speedMps))
        }
        guard approaching != nil else { return nil }
        return SectionResult(events: events, status: nil, approach: currentApproach)
    }

    // MARK: - 內部流程

    private var currentApproach: SectionApproach? {
        guard let ap = approaching, ap.announced else { return nil }
        return SectionApproach(section: ap.section, distance: ap.distance)
    }

    private func begin(_ entered: Active, events: inout [SectionEvent]) {
        requiresGateReentry.remove(entered.section.id)
        active = entered
        arming = nil
        approaching = nil
        events.append(.entered(section: entered.section, minimumSeconds: Int(entered.minimumSeconds.rounded(.up))))
    }

    private func makeActive(_ s: SpeedSection, startTime: Date, point: GeoPoint, lastTime: Date,
                            traveled: Double = 0) -> Active {
        let minSec = s.minimumSeconds(atKmh: settings.sectionEffectiveLimit(s.speedLimit, sectionID: s.groupID))
            * (1 + settings.sectionSafetyMargin)
        return Active(section: s, startTime: startTime, minimumSeconds: minSec,
                      traveled: traveled, lastPoint: point, lastTime: lastTime,
                      pendingMilestones: Self.milestones(forMinimumSeconds: minSec,
                                                         finalCountdown: settings.sectionFinalCountdown),
                      zeroAnnounced: false, minEndDistance: .greatestFiniteMagnitude,
                      minEndTime: nil, expectedTravelMeters: max(s.lengthMeters, GeoMath.length(of: s.displayPath)))
    }

    /// 預告距離：和一般照相點相同的規則。
    private func approachDistance(for s: SpeedSection) -> Double {
        settings.thresholds(speedLimit: s.speedLimit, currentSpeedKmh: 0).pre
    }

    /// 是不是朝著起點、順著區間的方向開過去：
    /// 行進方向和區間進入方向不能相反，起點要在前方，而且要從起點的「後面」接近（不是橫向路過）。
    private func isHeadingToStart(of s: SpeedSection, from point: GeoPoint, heading: Double) -> Bool {
        let toStart = GeoMath.bearing(from: point, to: s.start)
        return GeoMath.angleDifference(heading, s.entryHeading) <= 90
            && GeoMath.angleDifference(toStart, heading) <= 70
            && GeoMath.angleDifference(toStart, s.entryHeading) <= 70
    }

    private func canEstimateStart(of s: SpeedSection, from point: GeoPoint, heading: Double) -> Bool {
        guard isHeadingToStart(of: s, from: point, heading: heading) else { return false }
        let angle = GeoMath.angleDifference(heading, GeoMath.bearing(from: point, to: s.start)) * .pi / 180
        let lateral = GeoMath.distance(point, s.start) * sin(angle)
        // 射線須碰到道路寬容＋門架半徑，不能只把旁邊國道到門架的直線距離減到零。
        return lateral <= onPathDistance + settings.sectionGateRadius
    }

    private func updateApproach(_ fix: VehicleFix, events: inout [SectionEvent]) {
        guard let heading = lastCourse else { return }
        if var ap = approaching {
            let d = GeoMath.distance(fix.point, ap.section.start)
            ap.distance = d
            ap.minDistance = min(ap.minDistance, d)
            let turnedAway = !isHeadingToStart(of: ap.section, from: fix.point, heading: heading)
                && (!ap.announced || d > ap.minDistance + 60)
            if d > approachDistance(for: ap.section) + 200 || turnedAway {
                approaching = nil
            } else {
                approaching = ap
                if fix.speedKmh >= settings.minimumSpeedForCourse,
                   isHeadingToStart(of: ap.section, from: fix.point, heading: heading) {
                    announceApproach(now: fix.timestamp, events: &events)
                }
                return
            }
        }
        guard fix.speedKmh >= settings.minimumSpeedForCourse else { return }
        var best: (section: SpeedSection, distance: Double)?
        for s in sections where recentlyFinished[s.id] == nil && announcedApproach[s.id] == nil {
            let d = GeoMath.distance(fix.point, s.start)
            guard d > 0, d <= approachDistance(for: s) + 200,
                  isHeadingToStart(of: s, from: fix.point, heading: heading),
                  d < (best?.distance ?? .greatestFiniteMagnitude) else { continue }
            best = (s, d)
        }
        guard let best else { return }
        approaching = Approaching(section: best.section, distance: best.distance, minDistance: best.distance)
        announceApproach(now: fix.timestamp, events: &events)
    }

    private func announceApproach(now: Date, events: inout [SectionEvent]) {
        guard var ap = approaching, !ap.announced, ap.distance <= approachDistance(for: ap.section) else { return }
        ap.announced = true
        approaching = ap
        announcedApproach[ap.section.id] = now
        events.append(.approaching(section: ap.section, distance: ap.distance))
    }

    /// 沒有經過起點的判定範圍（隧道口訊號差、GPS 跳點、匝道在起點之後才併入），但已經走在區間前段：
    /// 一樣算進入，開始時間依目前車速往回推，倒數才不會偏長。
    private func lateEntry(_ fix: VehicleFix) -> Active? {
        guard arming == nil, let heading = lastCourse, fix.speedKmh >= settings.minimumSpeedForCourse else { return nil }
        for s in sections where recentlyFinished[s.id] == nil && !requiresGateReentry.contains(s.id) {
            guard let spot = locateNearStart(of: s, point: fix.point),
                  spot.along > 0, spot.lateral <= onPathDistance,
                  GeoMath.angleDifference(heading, spot.bearing) <= 45 else { continue }
            let startTime = fix.timestamp.addingTimeInterval(-spot.along / max(1, fix.speedMps))
            return makeActive(s, startTime: startTime, point: fix.point, lastTime: fix.timestamp, traveled: spot.along)
        }
        return nil
    }

    /// 把點投影到區間前段（起點開始 `lateEntryDistance` 公尺內）。
    private func locateNearStart(of s: SpeedSection, point: GeoPoint) -> (along: Double, lateral: Double, bearing: Double)? {
        // 先用直線距離過濾，大部分區間都不用算
        guard GeoMath.distance(point, s.start) <= lateEntryDistance + onPathDistance else { return nil }
        let path = s.displayPath
        var walked = 0.0
        var best: (along: Double, lateral: Double, bearing: Double)?
        for (a, b) in zip(path, path.dropFirst()) {
            let length = GeoMath.distance(a, b)
            let projection = GeoMath.project(point, ontoSegment: a, b)
            let along = walked + projection.t * length
            if along <= lateEntryDistance, projection.distance < (best?.lateral ?? .greatestFiniteMagnitude) {
                best = (along, projection.distance, GeoMath.bearing(from: a, to: b))
            }
            walked += length
            if walked > lateEntryDistance { break }
        }
        return best
    }

    /// 沒有定位：最後一筆定位在起點前面時，依車速推算什麼時候經過起點。
    private func enterWithoutFix(last: VehicleFix, now: Date) -> Active? {
        let target: SpeedSection?
        if let arm = arming {
            target = arm.section
        } else {
            target = approaching?.section
        }
        guard let s = target, let heading = lastCourse,
              last.speedKmh >= settings.minimumSpeedForCourse,
              canEstimateStart(of: s, from: last.point, heading: heading) else { return nil }
        let eta = GeoMath.distance(last.point, s.start) / max(1, last.speedMps)
        let startTime = last.timestamp.addingTimeInterval(eta)
        guard now >= startTime else { return nil }
        return makeActive(s, startTime: startTime, point: s.start, lastTime: startTime)
    }

    /// 處理「接近起點」階段；確定通過起點時回傳啟動後的狀態。
    private func updateArming(_ fix: VehicleFix, previousFix: VehicleFix?) -> Active? {
        guard let heading = lastCourse, fix.speedKmh >= settings.minimumSpeedForCourse else {
            arming = nil
            return nil
        }
        if var arm = arming {
            let d = GeoMath.distance(fix.point, arm.section.start)
            guard GeoMath.angleDifference(heading, arm.section.entryHeading) < 90 else {
                arming = nil
                return nil
            }
            let progress = gateProgress(at: arm.section.start, heading: arm.section.entryHeading, point: fix.point)
            if d < arm.minDistance {
                arm.minDistance = d
                arm.minTime = fix.timestamp
                arm.minPoint = fix.point
            }
            let passedStart = progress.along >= 0 && progress.lateral <= onPathDistance
            if passedStart {
                arming = nil
                if let previous = previousFix,
                   let crossing = gateCrossing(at: arm.section.start, heading: arm.section.entryHeading,
                                               from: previous, to: fix) {
                    return makeActive(arm.section, startTime: crossing.time, point: crossing.point, lastTime: crossing.time)
                }
                let startTime = d <= 5 ? fix.timestamp : arm.minTime
                let startPoint = d <= 5 ? fix.point : arm.minPoint
                return makeActive(arm.section, startTime: startTime, point: startPoint, lastTime: startTime)
            }
            if d > settings.sectionGateRadius * 2 {
                arming = nil   // 離開起點範圍但沒有真正通過（例如轉彎離開）
            } else {
                arming = arm
            }
            return nil
        }

        for s in sections where recentlyFinished[s.id] == nil {
            let d = GeoMath.distance(fix.point, s.start)
            guard d <= settings.sectionGateRadius,
                  gateProgress(at: s.start, heading: s.entryHeading, point: fix.point).along <= 0 else { continue }
            // 有起點道路方向（里程牌計算）就用它；否則用起終點直線方向。兩者都只要求 90° 以內。
            guard GeoMath.angleDifference(heading, s.entryHeading) <= 90 else { continue }
            arming = Arming(section: s, minDistance: d, minTime: fix.timestamp, minPoint: fix.point)
            return nil
        }
        return nil
    }

    private func gateProgress(at gate: GeoPoint, heading: Double, point: GeoPoint) -> (along: Double, lateral: Double) {
        let distance = GeoMath.distance(gate, point)
        let angle = (GeoMath.bearing(from: gate, to: point) - heading) * .pi / 180
        return (distance * cos(angle), abs(distance * sin(angle)))
    }

    private func gateCrossing(at gate: GeoPoint, heading: Double, from previous: VehicleFix,
                              to fix: VehicleFix) -> (time: Date, point: GeoPoint)? {
        let duration = fix.timestamp.timeIntervalSince(previous.timestamp)
        guard duration > 0, duration < gpsGapSeconds,
              previous.horizontalAccuracy <= 50, fix.horizontalAccuracy <= 50 else { return nil }
        let before = gateProgress(at: gate, heading: heading, point: previous.point).along
        let after = gateProgress(at: gate, heading: heading, point: fix.point).along
        guard before < 0, after >= 0 else { return nil }
        let t = -before / (after - before)
        let point = GeoPoint(lat: previous.point.lat + (fix.point.lat - previous.point.lat) * t,
                             lon: previous.point.lon + (fix.point.lon - previous.point.lon) * t)
        return (previous.timestamp.addingTimeInterval(duration * t), point)
    }

    private func endCrossing(of a: Active, from previous: VehicleFix, to fix: VehicleFix) -> Date? {
        let s = a.section
        guard fix.speedKmh >= settings.minimumSpeedForCourse,
              GeoMath.project(s.end, ontoSegment: previous.point, fix.point).distance <= settings.sectionGateRadius
        else { return nil }
        let heading = s.exitHeading
        guard let crossing = gateCrossing(at: s.end, heading: heading, from: previous, to: fix) else { return nil }
        if let course = fix.course, course >= 0 {
            guard GeoMath.angleDifference(course, heading) <= 60 else { return nil }
        }
        if GeoMath.distance(previous.point, fix.point) >= 3 {
            let movement = GeoMath.bearing(from: previous.point, to: fix.point)
            guard GeoMath.angleDifference(movement, heading) <= 60 else { return nil }
        }
        let pathLength = GeoMath.length(of: s.displayPath)
        let length = pathLength > 0 ? min(s.lengthMeters, pathLength) : s.lengthMeters
        return a.traveled >= 0.6 * length ? crossing.time : nil
    }

    private func advance(fix: VehicleFix, previousFix: VehicleFix?, events: inout [SectionEvent]) {
        guard var a = active else { return }

        if hasReversed(&a, fix: fix) {
            if a.isOverspeed { events.append(.overspeedEnded) }
            events.append(.aborted(section: a.section))
            requiresGateReentry.insert(a.section.id)
            announcedApproach[a.section.id] = nil
            active = nil
            return
        }

        // 累計行駛距離；過濾掉不合理的 GPS 跳點。
        let step = GeoMath.distance(a.lastPoint, fix.point)
        let dt = max(0.1, fix.timestamp.timeIntervalSince(a.lastTime))
        let plausibleMax = max(80, fix.speedMps * dt * 1.8)
        a.traveled += min(step, plausibleMax)
        a.lastPoint = fix.point
        a.lastTime = fix.timestamp

        let elapsed = fix.timestamp.timeIntervalSince(a.startTime)
        updateCountdown(&a, now: fix.timestamp, events: &events)

        // 區間內超速警示（以瞬間車速判斷）
        let threshold = settings.sectionEffectiveLimit(a.section.speedLimit, sectionID: a.section.groupID)
        let over = !a.zeroAnnounced && fix.speedKmh > threshold
        if over && !a.isOverspeed {
            a.isOverspeed = true
            if a.lastOverspeedVoice.map({ fix.timestamp.timeIntervalSince($0) >= settings.sectionOverspeedVoiceInterval }) ?? true {
                a.lastOverspeedVoice = fix.timestamp
                events.append(.overspeedStarted(threshold: Int(threshold.rounded())))
            }
        } else if !over && a.isOverspeed {
            a.isOverspeed = false
            events.append(.overspeedEnded)
        }
        if over, a.lastBeep.map({ fix.timestamp.timeIntervalSince($0) >= settings.sectionOverspeedBeepInterval }) ?? true {
            a.lastBeep = fix.timestamp
            events.append(.overspeedBeep)
        }

        // 正常定位優先用順向越線；被距離累計截短的 GPS 跳點不可拿來內插終點。
        let dEnd = GeoMath.distance(fix.point, a.section.end)
        if dEnd <= settings.sectionGateRadius * 3 && dEnd < a.minEndDistance {
            a.minEndDistance = dEnd
            a.minEndTime = fix.timestamp
        }
        let leftEndGate = a.minEndDistance <= settings.sectionGateRadius && dEnd > a.minEndDistance + 20
        let overshot = a.traveled >= a.section.lengthMeters + 150
            && a.minEndDistance <= settings.sectionGateRadius * 3

        let crossingTime = previousFix.flatMap { previous in
            step <= plausibleMax ? endCrossing(of: a, from: previous, to: fix) : nil
        }
        let recoveredEndTime = previousFix.flatMap { endCrossingDuringGap(of: a.section, from: $0, to: fix) }
        if crossingTime != nil || leftEndGate || overshot || recoveredEndTime != nil {
            let endTime = crossingTime ?? recoveredEndTime ?? a.minEndTime ?? fix.timestamp
            let total = endTime.timeIntervalSince(a.startTime)
            let avgKmh = total > 0 ? SpeedUnit.kmh(fromMps: a.section.lengthMeters / total) : 0
            if a.isOverspeed { events.append(.overspeedEnded) }
            events.append(.completed(section: a.section, averageKmh: avgKmh,
                                     withinLimit: avgKmh <= settings.sectionEffectiveLimit(a.section.speedLimit, sectionID: a.section.groupID)))
            recentlyFinished[a.section.id] = fix.timestamp
            active = nil
            return
        }

        // 中途離開：跑太遠、離終點太遠，或時間太久。
        // 公告偵測長度不一定等於資料路形的長度；仍沿著已知路形前進不能只因里程超額而中止。
        let wentTooFar = a.traveled > a.expectedTravelMeters + 600
        let farFromEnd = dEnd > a.expectedTravelMeters + 1_000
        let timedOut = elapsed > a.minimumSeconds * 4 + 600
        if wentTooFar || farFromEnd || timedOut {
            if a.isOverspeed { events.append(.overspeedEnded) }
            events.append(.aborted(section: a.section))
            recentlyFinished[a.section.id] = fix.timestamp
            active = nil
            return
        }

        active = a
    }

    private func endCrossingDuringGap(of s: SpeedSection, from previous: VehicleFix, to fix: VehicleFix) -> Date? {
        let duration = fix.timestamp.timeIntervalSince(previous.timestamp)
        guard duration >= gpsGapSeconds, previous.horizontalAccuracy <= 30, fix.horizontalAccuracy <= 30,
              previous.speedKmh >= settings.minimumSpeedForCourse,
              fix.speedKmh >= settings.minimumSpeedForCourse, let course = fix.course, course >= 0,
              GeoMath.distance(previous.point, fix.point) <= max(80, max(previous.speedMps, fix.speedMps) * duration * 1.8)
        else { return nil }
        let path = s.displayPath
        let exitHeading = GeoMath.bearing(from: path[path.count - 2], to: path[path.count - 1])
        guard GeoMath.angleDifference(course, exitHeading) <= 45,
              GeoMath.angleDifference(GeoMath.bearing(from: previous.point, to: fix.point), exitHeading) <= 45
        else { return nil }
        let beforeAngle = GeoMath.angleDifference(GeoMath.bearing(from: s.end, to: previous.point), exitHeading)
        let afterAngle = GeoMath.angleDifference(GeoMath.bearing(from: s.end, to: fix.point), exitHeading)
        guard beforeAngle > 90, afterAngle < 90 else { return nil }
        let crossing = GeoMath.project(s.end, ontoSegment: previous.point, fix.point)
        guard crossing.t > 0, crossing.t < 1, crossing.distance <= settings.sectionGateRadius else { return nil }
        // 只在可靠定位恢復、前後定位確實跨過終點時補完成；tick 本身不推算通過。
        return previous.timestamp.addingTimeInterval(duration * crossing.t)
    }

    /// 只接受精確、連續且物理上合理的沿路後退；不能用起點方位判山路髮夾彎。
    private func hasReversed(_ a: inout Active, fix: VehicleFix) -> Bool {
        guard fix.horizontalAccuracy <= 30, let course = fix.course, course >= 0 else {
            a.progress = nil
            a.reverseSince = nil
            a.reverseSamples = 0
            return false
        }
        let previous = a.progress
        let dt = previous.map { fix.timestamp.timeIntervalSince($0.time) } ?? .infinity
        let continuous = dt > 0 && dt < gpsGapSeconds
        let maxStep = max(40, fix.speedMps * max(0, dt) * 1.8) + fix.horizontalAccuracy * 2
        let path = a.section.displayPath
        var best: (along: Double, lateral: Double, bearing: Double)?
        var hasForwardCandidate = false
        var walked = 0.0
        for (start, end) in zip(path, path.dropFirst()) {
            let length = GeoMath.distance(start, end)
            let projection = GeoMath.project(fix.point, ontoSegment: start, end)
            let along = walked + projection.t * length
            walked += length
            guard length > 0, projection.distance <= onPathDistance else { continue }
            let bearing = GeoMath.bearing(from: start, to: end)
            if GeoMath.angleDifference(course, bearing) <= 60 { hasForwardCandidate = true }
            if projection.distance < (best?.lateral ?? .infinity) {
                best = (along, projection.distance, bearing)
            }
        }
        // 折線投影會夾在起點；加一小段起點後方的延伸線，才能辨識退回門架之前。
        let behind = GeoMath.destination(from: a.section.start, bearing: a.section.entryHeading + 180,
                                          distance: 150)
        let beforeStart = GeoMath.project(fix.point, ontoSegment: behind, a.section.start)
        if beforeStart.t < 1, beforeStart.distance <= onPathDistance,
           beforeStart.distance < (best?.lateral ?? .infinity),
           GeoMath.distance(fix.point, a.section.start) <= 150 {
            let along = (beforeStart.t - 1) * 150
            best = (along, beforeStart.distance, a.section.entryHeading)
            if GeoMath.angleDifference(course, a.section.entryHeading) <= 60 { hasForwardCandidate = true }
        }
        guard let spot = best,
              !continuous || previous.map({
                  GeoMath.distance($0.point, fix.point) <= maxStep && abs(spot.along - $0.along) <= maxStep
              }) == true else {
            a.progress = nil
            a.reverseSince = nil
            a.reverseSamples = 0
            return false
        }
        // 稀疏里程牌會把髮夾彎畫成相交的直線。存在正向支線時不能用另一條線的反向投影中止。
        // 不能先按進度排除候選再找最近線段，否則會鎖在錯的支線；段內失配後需重新取得正向證據。
        // 起點後方延伸線不依賴稀疏路形的切線，仍可重新採樣確認退過門架。
        if hasForwardCandidate && GeoMath.angleDifference(course, spot.bearing) > 120
            || !continuous && spot.along >= 0 && GeoMath.angleDifference(course, spot.bearing) > 60 {
            a.progress = nil
            a.reverseSince = nil
            a.reverseSamples = 0
            return false
        }
        a.progress = ProgressSample(along: spot.along, point: fix.point, time: fix.timestamp)
        guard continuous, let previous, spot.along < previous.along - 1.5,
              fix.speedKmh >= settings.minimumSpeedForCourse,
              GeoMath.angleDifference(course, spot.bearing) > 120, !hasForwardCandidate else {
            a.reverseSince = nil
            a.reverseSamples = 0
            return false
        }
        if a.reverseSince == nil {
            a.reverseSince = previous.time
            a.reverseFrom = previous.along
        }
        a.reverseSamples += 1
        let duration = fix.timestamp.timeIntervalSince(a.reverseSince ?? fix.timestamp)
        let retreat = a.reverseFrom - spot.along
        let sustainedRetreat = a.section.path != nil && duration >= 5 && retreat >= 60
        let pastStart = spot.along < -settings.sectionGateRadius && duration >= 3
        return a.reverseSamples >= 3 && (sustainedRetreat || pastStart)
    }

    /// 倒數提醒：跨過多個時間點時（例如 GPS 中斷），只報最新的那一個。
    private func updateCountdown(_ a: inout Active, now: Date, events: inout [SectionEvent]) {
        refreshMinimum(&a, now: now)
        let remaining = max(0, a.minimumSeconds - now.timeIntervalSince(a.startTime))
        let crossed = a.pendingMilestones.filter { Double($0) >= remaining }
        if !crossed.isEmpty {
            a.pendingMilestones.removeAll { Double($0) >= remaining }
            if remaining > 0, let latest = crossed.min() {
                events.append(.remaining(seconds: latest))
            }
        }
        if remaining <= 0 && !a.zeroAnnounced {
            if a.isOverspeed {
                a.isOverspeed = false
                events.append(.overspeedEnded)
            }
            a.zeroAnnounced = true
            events.append(.zeroReached)
        }
    }

    @discardableResult
    private func refreshMinimum(_ a: inout Active, now: Date) -> Bool {
        let limit = settings.sectionEffectiveLimit(a.section.speedLimit, sectionID: a.section.groupID)
        let minimum = a.section.minimumSeconds(atKmh: limit) * (1 + settings.sectionSafetyMargin)
        guard minimum != a.minimumSeconds else { return false }
        a.minimumSeconds = minimum
        a.suggestedKmh = nil
        let remaining = minimum - now.timeIntervalSince(a.startTime)
        a.pendingMilestones = Self.milestones(forMinimumSeconds: minimum,
                                              finalCountdown: settings.sectionFinalCountdown)
            .filter { Double($0) < remaining }
        if remaining > 0 { a.zeroAnnounced = false }
        return true
    }

    private func clearInvalidOverspeed(_ a: inout Active, last: VehicleFix?, now: Date,
                                       events: inout [SectionEvent]) {
        let limit = settings.sectionEffectiveLimit(a.section.speedLimit, sectionID: a.section.groupID)
        if a.isOverspeed, let last, now.timeIntervalSince(last.timestamp) >= 10 || last.speedKmh <= limit {
            a.isOverspeed = false
            events.append(.overspeedEnded)
        }
    }

    /// 剩這麼短就沿用前一個建議時速（公尺）。GPS 累計距離常比公告長度長（2026-12-06 北宜實車多 1～5%），
    /// 還沒到終點就算成沒有路了，照算會一路掉到 0。
    private func suggestionHoldDistance(for section: SpeedSection) -> Double {
        min(500, max(100, section.lengthMeters * 0.05))
    }

    /// assumedSpeed：沒有定位時，用最後的車速推算這段時間走了多遠（不影響累計的 traveled）。
    private func makeStatus(now: Date, assumedSpeed: Double = 0) -> SectionStatus? {
        guard let a = active else { return nil }
        let elapsed = max(0, now.timeIntervalSince(a.startTime))
        let remaining = max(0, a.minimumSeconds - elapsed)
        let traveled = a.traveled + max(0, assumedSpeed) * max(0, now.timeIntervalSince(a.lastTime))
        let remainingMeters = max(0, a.section.lengthMeters - traveled)
        let avg = elapsed > 1 ? SpeedUnit.kmh(fromMps: traveled / elapsed) : 0
        let limit = settings.sectionEffectiveLimit(a.section.speedLimit, sectionID: a.section.groupID)
        var suggested = limit
        if remaining > 0.5 {
            suggested = min(limit, SpeedUnit.kmh(fromMps: remainingMeters / remaining))
            if remainingMeters < suggestionHoldDistance(for: a.section), let last = a.suggestedKmh {
                suggested = max(suggested, last)
            } else {
                active?.suggestedKmh = suggested
            }
        }
        return SectionStatus(section: a.section, startTime: a.startTime, elapsed: elapsed,
                             minimumSeconds: a.minimumSeconds, remainingSeconds: remaining,
                             earliestExit: a.startTime.addingTimeInterval(a.minimumSeconds),
                             traveledMeters: traveled, remainingMeters: remainingMeters,
                             averageKmh: avg, suggestedMaxKmh: suggested,
                             effectiveLimitKmh: limit, isOverspeed: a.isOverspeed)
    }
}

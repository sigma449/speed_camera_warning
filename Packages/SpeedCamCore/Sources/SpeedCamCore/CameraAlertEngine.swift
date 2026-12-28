import Foundation

/// 某個照相點目前已經提醒到哪個階段。
public enum AlertPhase: Int, Comparable, Sendable {
    /// 已經偵測到但還沒進入預告距離
    case approaching = 0
    /// 已播過預告提醒
    case pre = 1
    /// 已播過近距提醒
    case near = 2

    public static func < (lhs: AlertPhase, rhs: AlertPhase) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// 提醒引擎輸出的事件。App 端依事件播放語音、嗶聲，並更新 Live Activity。
public enum CameraAlertEvent: Equatable, Sendable {
    /// 預告（例如 300 m）
    case preAlert(camera: Camera, distance: Double)
    /// 近距（例如 100 m）。afterPre：這支已預告過，語音念距離，超速時再加「超速」。
    case nearAlert(camera: Camera, distance: Double, afterPre: Bool = true)
    /// 通過照相點
    case passed(camera: Camera)
    /// 開始超速（播一次「超速」語音加嗶聲）
    case overspeedStarted(limit: Int, speedKmh: Double)
    /// 持續超速，每隔設定秒數嗶一聲
    case overspeedBeep
    /// 恢復到速限以內，或已通過照相點
    case overspeedEnded
}

/// 目前最需要注意的照相點（畫面與 Live Activity 顯示用）。
public struct CameraTarget: Equatable, Sendable {
    public var camera: Camera
    public var distance: Double
    public var phase: AlertPhase
    public var isOverspeed: Bool

    public init(camera: Camera, distance: Double, phase: AlertPhase, isOverspeed: Bool) {
        self.camera = camera
        self.distance = distance
        self.phase = phase
        self.isOverspeed = isOverspeed
    }
}

public struct CameraAlertResult: Equatable, Sendable {
    public var events: [CameraAlertEvent]
    public var target: CameraTarget?
    /// 這筆定位略過的照相點，每次接近只列一次。App 寫進行車紀錄，方便核對有沒有略過不該略過的。
    public var skipped: [SkippedCamera] = []
}

/// 已經近到會預告，但確定不在目前走的路上，所以沒有提醒的照相點。
public struct SkippedCamera: Equatable, Sendable {
    public enum Reason: String, Sendable {
        /// 離導航路線很遠
        case route
        /// 機車不能上的國道
        case freeway
    }

    public var camera: Camera
    public var distance: Double
    public var reason: Reason
}

/// 測速照相提醒引擎：
/// 1. 找出前方、方向相符的照相點
/// 2. 預告與近距各提醒一次
/// 3. 接近期間若超速，每隔固定秒數嗶一聲
/// 4. 通過後進入冷卻，不會重複提醒
public final class CameraAlertEngine {
    public var settings: AlertSettings
    public private(set) var index: SpatialIndex
    /// 暫時不提醒的照相點（導航走在高架上時，正下方平面路口的非測速照相，見 `GradeSeparatedRoute`）。
    /// 追蹤中的會直接放掉、不記通過冷卻；離開高架後仍在前方就照常提醒。
    public var suppressedCameraIDs: Set<String> = []
    /// 導航路線。只在確定正沿著路線走時設定（`RouteProgress.isFollowing`），其他時候是 nil，所有照相點照常提醒。
    public var route: RouteCameraFilter?
    /// 國道主線。機車而且確定沒有走在國道上，就不提醒國道的照相點；沒有線形資料時照常提醒。
    public var freeways = RoadMatcher(lines: [])
    /// 國道上的照相點（`CameraRoads.freeways`）。
    public var freewayCameraIDs: Set<String> = []
    /// 區間清單：區間測速的照相機會套用附近區間（起點或終點 500 m 內）的個別容許值。
    public var sections: [SpeedSection] = [] {
        didSet { coveredBySection.removeAll() }
    }
    /// 區間照相機離區間路線多近，就算是那一段的一部分（公尺）。
    public var sectionCameraCoverage: Double = 300
    /// 超過這個秒數沒有定位，就依最後的車速推算（和區間倒數相同）。
    public var gpsGapSeconds: TimeInterval = 2.5
    /// 最後的車速低於這個值不推算：多半是停車或開進停車場，不是進隧道。
    public var noFixMinimumSpeedKmh: Double = 20
    /// 沒有定位時，最多推算到多遠的照相點（從最後一筆定位算，公尺）。
    public var noFixRange: Double = 1_500
    /// 地址寫著隧道的照相點可以推算到這麼遠（雪山隧道 13 km）。
    /// 其他照相點不推這麼遠，否則搭捷運進地下之後會一直誤報。
    public var noFixTunnelRange: Double = 15_000
    /// 沒有定位時，一般照相點要幾乎在正前方才算（度）。
    public var noFixAheadTolerance: Double = 30
    /// 隧道裡的照相點，取締方向和「往照相點的方向」最多差幾度。資料的方向只有八方位：
    /// 同方向最多差 77°（萬里隧道），對向管道至少差 128°。
    public var noFixTunnelDirectionTolerance: Double = 100
    /// 推算已經超過照相點這麼遠就不再追蹤，定位回來時才不會一次響好幾聲通過（公尺）。
    public var noFixForgetDistance: Double = 500
    /// 沒有定位時，超速狀態最多留幾秒：車速是舊的，不知道有沒有降速。
    public var noFixOverspeedHold: TimeInterval = 10

    private struct Tracked {
        var camera: Camera
        var phase: AlertPhase
        var minDistance: Double
        var distance: Double
        /// 這段沒有定位時推算過：定位回來時如果已經在後面，就算通過。
        var estimated = false
        /// 確定在別條路上而沒有提醒，已經列過一次。
        var skipped = false
    }

    private struct Cooldown {
        var point: GeoPoint
        var time: Date
        /// 雙向或方向不明的照相點：往回開就提早重新提醒。
        var turnBack: TurnBackDetector?
    }

    private var tracked: [String: Tracked] = [:]
    private var cooldown: [String: Cooldown] = [:]
    private var lastCourse: Double?
    /// 機車，而且確定沒有走在國道上。
    private var isOffFreeway = false
    private var isOverspeed = false
    private var overspeedCameraID: String?
    private var lastBeep: Date?
    /// 區間照相機是否已經算在某一段區間裡（結果留著，不用每秒重算）。
    private var coveredBySection: [String: Bool] = [:]
    /// 最後一筆定位。App 只會把可靠的定位交給引擎。
    public private(set) var lastFix: VehicleFix?
    /// 這段沒有定位已經找過照相點了（記最後一筆定位的時間）。
    private var searchedWithoutFix: Date?

    public init(index: SpatialIndex, settings: AlertSettings = AlertSettings()) {
        self.index = index
        self.settings = settings
    }

    /// 換一份資料庫（例如資料更新後）。
    public func replaceIndex(_ index: SpatialIndex, preservingState: Bool = false) {
        let previous = self.index
        self.index = index
        coveredBySection.removeAll()
        guard preservingState else {
            reset()
            return
        }
        tracked = tracked.filter { index.camera(id: $0.key) == $0.value.camera }
        cooldown = cooldown.filter { index.camera(id: $0.key)?.point == $0.value.point }
        if let id = overspeedCameraID, index.camera(id: id) != previous.camera(id: id) {
            isOverspeed = false
            overspeedCameraID = nil
            lastBeep = nil
        }
        searchedWithoutFix = nil
    }

    /// 在車上直接記下剛通過的點，不發通過音，也不動其他目標的提醒狀態。
    public func markPassed(_ camera: Camera, at time: Date) {
        tracked[camera.id] = nil
        cooldown[camera.id] = Cooldown(point: camera.point, time: time, turnBack: turnBackDetector(for: camera))
        if overspeedCameraID == camera.id {
            isOverspeed = false
            overspeedCameraID = nil
            lastBeep = nil
        }
    }

    public func reset() {
        tracked.removeAll()
        cooldown.removeAll()
        lastCourse = nil
        isOverspeed = false
        overspeedCameraID = nil
        lastBeep = nil
        lastFix = nil
        searchedWithoutFix = nil
        isOffFreeway = false
    }

    /// 目前採用的行進方向（低速時沿用上一次的有效方向）。
    public var currentCourse: Double? { lastCourse }

    public func process(_ fix: VehicleFix) -> CameraAlertResult {
        var events: [CameraAlertEvent] = []
        lastFix = fix
        updateFreewayPresence(fix)

        if let course = fix.course, course >= 0, fix.speedKmh >= settings.minimumSpeedForCourse {
            lastCourse = GeoMath.normalize(course)
        }
        guard let heading = lastCourse else {
            return CameraAlertResult(events: [], target: nil)
        }

        expireCooldowns(at: fix)
        rearmAfterTurningBack(fix: fix, heading: heading)
        updateTracked(fix: fix, heading: heading, events: &events)
        addNewCandidates(fix: fix, heading: heading)

        var skipped: [SkippedCamera] = []
        var candidates: [(key: String, distance: Double)] = []
        for (key, t) in tracked {
            guard isRelevant(t.camera, distance: t.distance, from: fix.point, heading: heading, isTracked: true) else { continue }
            guard let reason = elsewhere(t.camera) else {
                candidates.append((key, t.distance))
                continue
            }
            let pre = settings.thresholds(speedLimit: t.camera.speedLimit, currentSpeedKmh: fix.speedKmh).pre
            if !t.skipped, t.distance <= pre {
                tracked[key]?.skipped = true
                skipped.append(SkippedCamera(camera: t.camera, distance: t.distance, reason: reason))
            }
        }
        // 單次提醒不能擋住已進入預告範圍的兩段提醒目標。
        let targetKey = preferredTarget(candidates, speedKmh: fix.speedKmh)

        var target: CameraTarget?
        if let key = targetKey, var t = tracked[key] {
            advancePhase(&t, speedKmh: fix.speedKmh, events: &events)
            tracked[key] = t
            updateOverspeed(target: t, fix: fix, events: &events)
            target = CameraTarget(camera: t.camera, distance: t.distance, phase: t.phase, isOverspeed: isOverspeed)
        } else if isOverspeed {
            isOverspeed = false
            overspeedCameraID = nil
            events.append(.overspeedEnded)
        }

        return CameraAlertResult(events: events, target: target, skipped: skipped)
    }

    /// 沒有新定位時（隧道、訊號差）由 App 每秒呼叫。定位正常時回傳 nil。
    ///
    /// 依最後的車速和時間推算到照相點還有多遠：最後一筆定位到照相點的直線距離，減掉這段時間走的距離。
    /// 不推算位置：隧道有弧度（觀音隧道 8 km 偏離直線 1 km），照直線走會離照相點越來越遠。
    /// 直線距離比實際路程短，誤差是提早提醒，不會太晚。
    /// 「通過」要等定位回來才判斷，因為車速是舊的，不能確定真的過了。
    public func tick(now: Date) -> CameraAlertResult? {
        guard let last = lastFix, let heading = lastCourse else { return nil }
        let elapsed = now.timeIntervalSince(last.timestamp)
        guard elapsed >= gpsGapSeconds, last.speedKmh >= noFixMinimumSpeedKmh else { return nil }

        if searchedWithoutFix != last.timestamp {
            searchedWithoutFix = last.timestamp
            addCandidatesWithoutFix(last: last, heading: heading)
        }

        let moved = last.speedMps * elapsed
        var candidates: [(key: String, distance: Double)] = []
        for (key, var t) in tracked {
            guard isAlertable(t.camera),
                  !isCoveredBySection(t.camera) else {
                tracked[key] = nil
                continue
            }
            guard elsewhere(t.camera) == nil else { continue }
            let fromLast = GeoMath.distance(last.point, t.camera.point)
            if t.camera.type == .mobile, fromLast < 30,
               !isRelevant(t.camera, distance: fromLast, from: last.point, heading: heading, isTracked: true) {
                continue
            }
            guard fromLast < 30 || isAheadWithoutFix(t.camera, distance: fromLast, from: last.point, heading: heading) else { continue }
            let remaining = fromLast - moved
            if remaining < -noFixForgetDistance {
                tracked[key] = nil
                continue
            }
            t.estimated = true
            t.distance = max(0, remaining)
            tracked[key] = t
            if remaining > 0 {
                candidates.append((key, remaining))
            }
        }

        var events: [CameraAlertEvent] = []
        // 車速是舊的：不嗶，太久沒有定位就當作結束
        if isOverspeed, elapsed >= noFixOverspeedHold {
            isOverspeed = false
            overspeedCameraID = nil
            events.append(.overspeedEnded)
        }

        var target: CameraTarget?
        if let key = preferredTarget(candidates, speedKmh: last.speedKmh), var t = tracked[key] {
            advancePhase(&t, speedKmh: last.speedKmh, events: &events)
            tracked[key] = t
            target = CameraTarget(camera: t.camera, distance: t.distance, phase: t.phase,
                                  isOverspeed: isOverspeed && t.camera.enforcesSpeed)
        }
        return CameraAlertResult(events: events, target: target)
    }

    // MARK: - 內部流程

    /// 到了預告或近距的距離就提醒（每段只提醒一次）。
    private func advancePhase(_ t: inout Tracked, speedKmh: Double, events: inout [CameraAlertEvent]) {
        let th = settings.thresholds(speedLimit: t.camera.speedLimit, currentSpeedKmh: speedKmh)
        if !t.camera.usesTwoStageAlert {
            if t.distance <= th.pre && t.phase < .pre {
                t.phase = .pre
                events.append(.preAlert(camera: t.camera, distance: t.distance))
            }
            return
        }
        if t.distance <= th.near && t.phase < .near {
            let afterPre = t.phase == .pre
            t.phase = .near
            events.append(.nearAlert(camera: t.camera, distance: t.distance, afterPre: afterPre))
        } else if t.distance <= th.pre && t.phase < .pre {
            t.phase = .pre
            events.append(.preAlert(camera: t.camera, distance: t.distance))
        }
    }

    private func preferredTarget(_ candidates: [(key: String, distance: Double)], speedKmh: Double) -> String? {
        guard let nearest = candidates.min(by: {
            if $0.distance == $1.distance,
               let a = tracked[$0.key]?.camera, let b = tracked[$1.key]?.camera,
               a.type == .mobile && b.type == .mobile, (a.heading == nil) != (b.heading == nil) {
                return a.heading != nil
            }
            return $0.distance < $1.distance
        }),
              let camera = tracked[nearest.key]?.camera else { return nil }
        guard !camera.usesTwoStageAlert,
              let twoStageTarget = candidates.filter({ tracked[$0.key]?.camera.usesTwoStageAlert == true })
                .min(by: { $0.distance < $1.distance }),
              let twoStageCamera = tracked[twoStageTarget.key]?.camera,
              twoStageTarget.distance <= settings.thresholds(speedLimit: twoStageCamera.speedLimit, currentSpeedKmh: speedKmh).pre
        else { return nearest.key }
        return twoStageTarget.key
    }

    /// 隧道比搜尋半徑長時，隧道裡的照相點在定位中斷前還沒開始追蹤，這裡一次找出來。
    private func addCandidatesWithoutFix(last: VehicleFix, heading: Double) {
        for (cam, d) in index.cameras(near: last.point, radius: noFixTunnelRange) {
            guard isAlertable(cam),
                  tracked[cam.id] == nil, cooldown[cam.id] == nil,
                  !isCoveredBySection(cam) else { continue }
            guard isAheadWithoutFix(cam, distance: d, from: last.point, heading: heading) else { continue }
            tracked[cam.id] = Tracked(camera: cam, phase: .approaching, minDistance: d, distance: d)
        }
    }

    /// 沒有定位時，這支照相點算不算在前面的路上。有定位時可以看距離有沒有真的變小，推算不行，所以另外判斷：
    /// - 地址寫著隧道：只要不是對向、大致在前方就算。隧道有弧度，進隧道時的方向可能差很多（雪山隧道往北差到 44°）。
    ///   對向用「往照相點的方向」比，不用進隧道時的方向：隧道口常有彎，那個方向不準。
    /// - 其他：範圍內而且幾乎在正前方才算。旁邊平行道路的照相點，推算時會一直靠近
    ///   （雪山隧道往北的入口，宜3線的照相點在右前方約 50°，模擬時誤報）。
    private func isAheadWithoutFix(_ camera: Camera, distance: Double, from point: GeoPoint, heading: Double) -> Bool {
        let toCamera = GeoMath.bearing(from: point, to: camera.point)
        let aheadDiff = GeoMath.angleDifference(toCamera, heading)
        if camera.address.contains("隧道") {
            let sameWay = camera.heading.map { GeoMath.angleDifference(toCamera, $0) <= noFixTunnelDirectionTolerance } ?? true
            return sameWay && aheadDiff < 90
        }
        return distance <= noFixRange && aheadDiff <= noFixAheadTolerance
            && isRelevant(camera, distance: distance, from: point, heading: heading, isTracked: false)
    }

    private func expireCooldowns(at fix: VehicleFix) {
        cooldown = cooldown.filter { _, c in
            GeoMath.distance(c.point, fix.point) <= settings.rearmDistance
                && fix.timestamp.timeIntervalSince(c.time) < settings.rearmInterval
        }
    }

    /// 有取締方向的不用：迴轉後本來就不是被取締的方向，維持 1 公里／10 分鐘的冷卻。
    private func turnBackDetector(for camera: Camera) -> TurnBackDetector? {
        guard camera.heading == nil, let point = lastFix?.point, let course = lastCourse else { return nil }
        return TurnBackDetector(passedAt: point, course: course)
    }

    /// 過了雙向照相點又往回開，那支照相點又在前方了，不等 1 公里或 10 分鐘。
    private func rearmAfterTurningBack(fix: VehicleFix, heading: Double) {
        for id in Array(cooldown.keys) {
            if cooldown[id]?.turnBack?.isReturning(at: fix.point, course: heading) == true {
                cooldown[id] = nil
            }
        }
    }

    private func updateTracked(fix: VehicleFix, heading: Double, events: inout [CameraAlertEvent]) {
        for (key, var t) in tracked {
            guard isAlertable(t.camera),
                  !isCoveredBySection(t.camera) else {
                tracked[key] = nil
                continue
            }
            let d = GeoMath.distance(fix.point, t.camera.point)
            t.distance = d
            t.minDistance = min(t.minDistance, d)

            let aheadDiff = GeoMath.angleDifference(GeoMath.bearing(from: fix.point, to: t.camera.point), heading)
            let behindAndClose = d < 200 && aheadDiff > 100 && t.minDistance < 250
            let movingAwayAfterClose = t.minDistance < 150 && d > t.minDistance + 40
            // 沒有定位的那段已經過了：定位回來時可能離照相點很遠，上面兩個條件都不成立
            let passedWithoutFix = t.estimated && aheadDiff > 100
            t.estimated = false

            if behindAndClose || movingAwayAfterClose || passedWithoutFix {
                tracked[key] = nil
                // 在別條路上的不算通過：之後真的轉過去，還是要提醒。
                guard elsewhere(t.camera) == nil else { continue }
                cooldown[key] = Cooldown(point: t.camera.point, time: fix.timestamp,
                                         turnBack: turnBackDetector(for: t.camera))
                if t.camera.type != .mobile || t.phase >= .pre {
                    events.append(.passed(camera: t.camera))
                }
                continue
            }

            let lostByDistance = d > settings.searchRadius + 200
            let turnedAway = !isRelevant(t.camera, distance: d, from: fix.point, heading: heading, isTracked: true)
                && d > t.minDistance + 100
            if lostByDistance || turnedAway {
                tracked[key] = nil
                continue
            }
            tracked[key] = t
        }
    }

    private func addNewCandidates(fix: VehicleFix, heading: Double) {
        for (cam, d) in index.cameras(near: fix.point, radius: settings.searchRadius) {
            guard tracked[cam.id] == nil, cooldown[cam.id] == nil else { continue }
            guard !isCoveredBySection(cam) else { continue }
            guard isRelevant(cam, distance: d, from: fix.point, heading: heading, isTracked: false) else { continue }
            tracked[cam.id] = Tracked(camera: cam, phase: .approaching, minDistance: d, distance: d)
        }
    }

    /// 機車不能上國道；但也可能開車時忘了切換車種，所以真的貼著國道走就照常提醒。停著時沿用上一次的結果。
    private func updateFreewayPresence(_ fix: VehicleFix) {
        guard settings.vehicleMode.isMotorcycle, fix.horizontalAccuracy <= 40 else {
            isOffFreeway = false
            return
        }
        guard let course = fix.course, course >= 0, fix.speedKmh >= settings.minimumSpeedForCourse else { return }
        isOffFreeway = freeways.isAway(from: fix.point, course: course, distance: 50 + max(0, fix.horizontalAccuracy))
    }

    /// 確定不在目前走的路上的理由；nil 是不能確定，照常提醒。這種照相點照樣追蹤，只是不當成提醒目標，
    /// 所以一不能確定就馬上接著提醒，也不會因為判斷來回變動而重複預告。
    private func elsewhere(_ camera: Camera) -> SkippedCamera.Reason? {
        if isOffFreeway, settings.vehicleMode.isMotorcycle, freewayCameraIDs.contains(camera.id) { return .freeway }
        guard let route, let fix = lastFix else { return nil }
        let near = settings.thresholds(speedLimit: camera.speedLimit, currentSpeedKmh: fix.speedKmh).near
        return route.isElsewhere(camera, from: fix.point, nearDistance: near) ? .route : nil
    }

    /// 類型有開啟、不是純停車科技執法、也沒有被暫時略過。
    private func isAlertable(_ camera: Camera) -> Bool {
        settings.isEnabled(camera) && !camera.isParkingOnlyTechnology && !suppressedCameraIDs.contains(camera.id)
    }

    /// 判斷照相點是否跟目前行進有關：必須在前方，且（有方向資料時）取締方向要相符。
    func isRelevant(_ camera: Camera, distance: Double, from point: GeoPoint,
                    heading: Double, isTracked: Bool) -> Bool {
        guard isAlertable(camera) else { return false }
        // 極近時放寬前方位置，但熱點仍須核對取締方向／道路軸向。
        let closeTracked = isTracked && distance < 30
        if closeTracked && camera.type != .mobile { return true }
        let aheadDiff = GeoMath.angleDifference(GeoMath.bearing(from: point, to: camera.point), heading)
        if let camHeading = camera.heading {
            return GeoMath.angleDifference(heading, camHeading) <= settings.directionTolerance
                && (closeTracked || aheadDiff <= settings.aheadToleranceWithHeading)
        }
        if let axis = camera.axis {
            // 雙向照相但已知道路軸向（南北或東西）：兩個方向都算，橫向道路的車不算。
            let d = GeoMath.angleDifference(heading, axis)
            return min(d, 180 - d) <= settings.directionTolerance
                && (closeTracked || aheadDiff <= settings.aheadToleranceWithHeading)
        }
        return closeTracked || aheadDiff <= settings.aheadToleranceWithoutHeading
    }

    /// 區間照相機落在已知的區間路線上：由 `SectionSpeedTracker` 提醒（預告、倒數），
    /// 這裡不再當成一支固定照相提醒，否則隧道中段的那支會在隧道裡才跳出來，也會和倒數重複。
    /// 資料裡沒有對應區間的區間照相機（無法解析的那些）仍然照一般照相提醒。
    public func isCoveredBySection(_ camera: Camera) -> Bool {
        guard camera.type == .section else { return false }
        if let known = coveredBySection[camera.id] { return known }
        let covered = coveringSection(for: camera) != nil
        coveredBySection[camera.id] = covered
        return covered
    }

    /// 只查位置，供編輯表單提示；是否消音仍由 isCoveredBySection 的類型規則決定。
    public func coveringSection(for camera: Camera) -> SpeedSection? {
        sections.first { section in
            if camera.sectionGroupID == section.groupID { return true }
            let path = section.displayPath
            return zip(path, path.dropFirst()).contains { a, b in
                GeoMath.project(camera.point, ontoSegment: a, b).distance <= sectionCameraCoverage
            }
        }
    }

    /// 找出起點或終點離照相機 500 m 內、最近的區間群組。
    func nearbySectionGroup(for camera: Camera) -> String? {
        var best: (String, Double)?
        for s in sections {
            let d = min(GeoMath.distance(camera.point, s.start), GeoMath.distance(camera.point, s.end))
            if d <= 500 && (best == nil || d < best!.1) {
                best = (s.groupID, d)
            }
        }
        return best?.0
    }

    private func updateOverspeed(target t: Tracked, fix: VehicleFix, events: inout [CameraAlertEvent]) {
        guard t.phase >= .pre, t.camera.enforcesSpeed, let limit = t.camera.speedLimit else {
            if isOverspeed {
                isOverspeed = false
                overspeedCameraID = nil
                events.append(.overspeedEnded)
            }
            return
        }
        // 區間測速的照相機用「區間容許值」，其他照相用一般的超速容許值。
        let threshold = t.camera.type == .section
            ? settings.sectionEffectiveLimit(limit, sectionID: nearbySectionGroup(for: t.camera))
            : Double(limit) + settings.overspeedToleranceKmh
        let over = fix.speedKmh > threshold
        overspeedCameraID = over ? t.camera.id : nil
        if over && !isOverspeed {
            isOverspeed = true
            lastBeep = fix.timestamp
            events.append(.overspeedStarted(limit: limit, speedKmh: fix.speedKmh))
        } else if over && isOverspeed {
            if let last = lastBeep, fix.timestamp.timeIntervalSince(last) >= settings.overspeedBeepInterval {
                lastBeep = fix.timestamp
                events.append(.overspeedBeep)
            }
        } else if !over && isOverspeed {
            isOverspeed = false
            events.append(.overspeedEnded)
        }
    }
}

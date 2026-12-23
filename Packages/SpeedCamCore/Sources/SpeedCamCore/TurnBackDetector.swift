import Foundation

/// 通過雙向照相點之後，判斷車子是不是又往照相點開回來：原地迴轉，或繞一圈從路口轉回同一條路。
///
/// 不能只看車頭相反：山路的彎本來就會轉 180 度，北宜 31.7K、32.2K 只看車頭就會重報。
/// 所以還要沿剛才走過的路往回走一小段；離原路愈遠（分隔島、對向車道）要走愈久才算。
/// 繞路口回來的人沒走過那一段，改看通過當下行向延伸出去的直線。
///
/// 數字用全台雙向照相點的實際路形加定位誤差試算：一路往前開 2,147 趟重報 1 次（只看車頭 16 次），
/// 過了照相點 120 公尺以上才迴轉的約 95% 會重新提醒。
struct TurnBackDetector {
    /// 以通過點為原點的平面座標（公尺）。
    private struct Flat {
        var x: Double
        var y: Double

        func distance(to other: Flat) -> Double { hypot(x - other.x, y - other.y) }

        func bearing(to other: Flat) -> Double {
            GeoMath.normalize(atan2(other.x - x, other.y - y) * 180 / .pi)
        }
    }

    /// 走過的一點，和它離起點走了多遠、從前一點過來的方向。
    private struct Node {
        var point: Flat
        var position: Double
        var bearing: Double
    }

    /// 沿一條參考線連續往回走的紀錄。
    private struct Run {
        /// 離參考線多近才算（公尺）。
        let offset: Double
        /// 連續往回走多遠才確認（公尺）。
        let needed: Double
        private var start = 0.0
        private var lowest = 0.0
        private var startTravel = 0.0
        private var lastTravel: Double?

        init(offset: Double, needed: Double) {
            self.offset = offset
            self.needed = needed
        }

        /// `match` 是離參考線多遠、在參考線上的哪裡；車頭沒有往回就是 nil。
        mutating func advance(_ match: (offset: Double, position: Double)?, travelled: Double) -> Bool {
            guard let match, match.offset <= offset else {
                // 定位偶爾飄開不算中斷
                if let last = lastTravel, travelled - last > 30 { lastTravel = nil }
                return false
            }
            if let last = lastTravel, match.position <= lowest + 15,
               lowest - match.position <= 25 + 2 * (travelled - last) {
                lowest = min(lowest, match.position)
            } else {
                // 剛開始、又往前開，或一下跳太遠（路線自己交叉）：重新算
                start = match.position
                lowest = match.position
                startTravel = travelled
            }
            lastTravel = travelled
            return start - lowest >= needed && travelled - startTravel >= needed
        }
    }

    private static let nodeSpacing = 10.0
    /// 最近這段路還在車子旁邊，不拿來比。
    private static let ignoredTail = 20.0

    private let origin: GeoPoint
    private let course: Double
    private var trail: [Node]
    private var last = Flat(x: 0, y: 0)
    private var travelled = 0.0
    private var alongTrail = Run(offset: 25, needed: 30)
    private var acrossMedian = Run(offset: 60, needed: 120)
    private var alongLine = Run(offset: 40, needed: 60)

    /// 從通過照相點時的位置和行向開始記。
    init(passedAt point: GeoPoint, course: Double) {
        origin = point
        self.course = course
        trail = [Node(point: Flat(x: 0, y: 0), position: 0, bearing: course)]
    }

    /// 每筆可靠定位呼叫一次；確認正在往回開時回傳 true。
    mutating func isReturning(at point: GeoPoint, course heading: Double) -> Bool {
        let here = flat(point)
        travelled += here.distance(to: last)
        last = here

        let end = trail[trail.count - 1]
        let position = end.position + end.point.distance(to: here)
        let onTrail = nearestOppositeTrail(to: here, heading: heading, before: position - Self.ignoredTail)
        let onLine = oppositeOnLine(here, heading: heading)
        if end.point.distance(to: here) >= Self.nodeSpacing {
            trail.append(Node(point: here, position: position, bearing: end.point.bearing(to: here)))
        }

        let near = alongTrail.advance(onTrail, travelled: travelled)
        let far = acrossMedian.advance(onTrail, travelled: travelled)
        let straight = alongLine.advance(onLine, travelled: travelled)
        return near || far || straight
    }

    private func flat(_ point: GeoPoint) -> Flat {
        let metersPerDegree = 111_195.0
        return Flat(x: (point.lon - origin.lon) * metersPerDegree * cos(origin.lat * .pi / 180),
                    y: (point.lat - origin.lat) * metersPerDegree)
    }

    /// 走過的路裡，行向和現在車頭相反、離車子最近的一段。
    private func nearestOppositeTrail(to here: Flat, heading: Double,
                                      before limit: Double) -> (offset: Double, position: Double)? {
        var best: (offset: Double, position: Double)?
        for (a, b) in zip(trail, trail.dropFirst()) {
            if b.position > limit { break }
            guard GeoMath.angleDifference(heading, b.bearing) >= 135 else { continue }
            let dx = b.point.x - a.point.x, dy = b.point.y - a.point.y
            let along = ((here.x - a.point.x) * dx + (here.y - a.point.y) * dy) / (dx * dx + dy * dy)
            let t = max(0, min(1, along))
            let offset = here.distance(to: Flat(x: a.point.x + t * dx, y: a.point.y + t * dy))
            if best == nil || offset < best!.offset {
                best = (offset, a.position + t * (b.position - a.position))
            }
        }
        return best
    }

    /// 通過當下行向延伸出去的直線：離直線多遠、在通過點前方多遠。
    private func oppositeOnLine(_ here: Flat, heading: Double) -> (offset: Double, position: Double)? {
        guard GeoMath.angleDifference(heading, course) >= 150 else { return nil }
        let radians = course * .pi / 180
        let front = here.x * sin(radians) + here.y * cos(radians)
        guard front > 0 else { return nil }
        return (abs(here.x * cos(radians) - here.y * sin(radians)), front)
    }
}

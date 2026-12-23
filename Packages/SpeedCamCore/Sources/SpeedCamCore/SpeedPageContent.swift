public struct SpeedPageContent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case stopped, clear, ahead, camera, sectionApproach, section, sectionDone
    }

    public struct Advice: Equatable, Sendable {
        public var text: String
        public var isTooFast: Bool
    }

    public var kind: Kind
    public var title: String
    public var subtitle: String?
    public var measureLabel: String?
    public var measureText: String?
    public var progress: Double?
    public var advice: Advice?
    public var speedLimit: Int?
    public var isOverspeed = false

    public init(isCruising: Bool, section: SectionStatus?, cameraTarget: CameraTarget?, approach: SectionApproach?,
                currentSpeedKmh: Int, settings: AlertSettings) {
        if !isCruising {
            kind = .stopped
            title = "沒有在巡航"
            subtitle = "按「開始巡航」才會提醒"
        } else if let section {
            // 不知道倒數時只省略秒數，不能當成已歸零。
            let done = section.remainingSeconds.isFinite && section.remainingSeconds <= 0
            kind = done ? .sectionDone : .section
            title = "區間測速"
            subtitle = Self.sectionDetail(section)
            speedLimit = section.section.speedLimit
            isOverspeed = section.isOverspeed || cameraTarget?.isOverspeed == true
            if done {
                measureText = "可依速限行駛"
            } else {
                if let seconds = Int(exactly: section.remainingSeconds.rounded(.up)) {
                    measureLabel = "區間倒數"
                    measureText = "\(seconds) 秒"
                }
                if let kmh = Int(exactly: section.suggestedMaxKmh.rounded(.down)) {
                    let tooFast = currentSpeedKmh > kmh
                    advice = Advice(text: tooFast ? "請放慢：建議 \(kmh) 以下" : "建議時速 \(kmh) 以下",
                                    isTooFast: tooFast)
                }
            }
        } else if let target = cameraTarget, target.phase >= .pre || approach == nil {
            let camera = target.camera
            let name = camera.type.displayName + (camera.levelName.map { "・\($0)" } ?? "")
            speedLimit = camera.enforcesSpeed ? camera.speedLimit : nil
            isOverspeed = target.isOverspeed
            if target.phase >= .pre {
                kind = .camera
                title = name
                subtitle = camera.reminderDetail ?? camera.shortAddress
                measureLabel = "距離照相點"
                measureText = Self.distanceText(target.distance)
                let pre = settings.thresholds(speedLimit: camera.speedLimit, currentSpeedKmh: Double(currentSpeedKmh)).pre
                progress = Self.remainingFraction(distance: target.distance, previewDistance: pre)
            } else {
                kind = .ahead
                title = "前方有照相點"
                subtitle = name
            }
        } else if let approach {
            kind = .sectionApproach
            title = "區間測速"
            subtitle = approach.section.shortName
            measureLabel = "距離區間起點"
            measureText = Self.distanceText(approach.distance)
            speedLimit = approach.section.speedLimit
            let pre = settings.thresholds(speedLimit: approach.section.speedLimit, currentSpeedKmh: Double(currentSpeedKmh)).pre
            progress = Self.remainingFraction(distance: approach.distance, previewDistance: pre)
        } else {
            kind = .clear
            title = "前方沒有照相點"
        }
    }

    private static func sectionDetail(_ status: SectionStatus) -> String? {
        var parts: [String] = []
        if let speed = Int(exactly: status.averageKmh.rounded()) {
            parts.append("均速 \(speed)")
        }
        if let distance = distanceText(status.remainingMeters) {
            parts.append("剩 \(distance)")
        }
        if status.section.lengthEstimated { parts.append("長度為估算") }
        return parts.isEmpty ? nil : parts.joined(separator: "・")
    }

    private static func distanceText(_ meters: Double) -> String? {
        guard meters.isFinite, meters >= 0 else { return nil }
        return AnnouncementFormatter.displayDistance(meters)
    }

    private static func remainingFraction(distance: Double, previewDistance: Double) -> Double? {
        guard previewDistance.isFinite, previewDistance > 0 else { return nil }
        let fraction = distance / previewDistance
        return fraction.isFinite ? min(1, max(0, fraction)) : nil
    }
}

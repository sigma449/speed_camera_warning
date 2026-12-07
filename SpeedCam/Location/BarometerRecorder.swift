import CoreMotion
import Foundation

/// 行車紀錄開啟時才讀氣壓計，把高度變化寫進同一份 CSV，供之後分析上下高架。
/// 只記錄，不影響任何提醒；手機沒有氣壓計或使用者不允許「動作與健身」時只留一列 note。
final class BarometerRecorder {
    private let altimeter = CMAltimeter()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "tw.speedcammap.barometer"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    /// 只為了在設定頁先跳出權限詢問；拿到第一個回應就停。
    private var probe: CMAltimeter?
    private(set) var isRunning = false
    // 只在 queue 上讀寫：同一種錯誤只記一次，避免灌爆紀錄。
    private var relativeFailed = false
    private var absoluteFailed = false

    /// 在使用者打開行車紀錄開關時呼叫，讓「動作與健身」的詢問出現在設定頁，而不是開車途中。
    func requestPermissionIfNeeded() {
        guard probe == nil, !isRunning, CMAltimeter.isRelativeAltitudeAvailable(),
              CMAltimeter.authorizationStatus() == .notDetermined else { return }
        let altimeter = CMAltimeter()
        probe = altimeter
        altimeter.startRelativeAltitudeUpdates(to: queue) { [weak self] _, _ in
            altimeter.stopRelativeAltitudeUpdates()
            DispatchQueue.main.async { self?.probe = nil }
        }
    }

    func start(recorder: TripRecorder) {
        guard !isRunning else { return }
        guard CMAltimeter.isRelativeAltitudeAvailable() else {
            recorder.record(note: "baro unavailable")
            return
        }
        switch CMAltimeter.authorizationStatus() {
        case .denied, .restricted:
            recorder.record(note: "baro denied")
            return
        default:
            break
        }
        isRunning = true
        let absolute = CMAltimeter.isAbsoluteAltitudeAvailable()
        recorder.record(note: "baro start absolute=\(absolute ? 1 : 0)")
        queue.addOperation { self.relativeFailed = false; self.absoluteFailed = false }
        altimeter.startRelativeAltitudeUpdates(to: queue) { [self] data, error in
            if let data {
                recorder.record(time: Self.date(of: data.timestamp), relativeAltitude: data.relativeAltitude.doubleValue,
                                pressureKPa: data.pressure.doubleValue)
            } else if let error, !relativeFailed {
                relativeFailed = true
                recorder.record(note: "baro error \((error as NSError).code)")
            }
        }
        guard absolute else { return }
        altimeter.startAbsoluteAltitudeUpdates(to: queue) { [self] data, error in
            if let data {
                recorder.record(time: Self.date(of: data.timestamp), absoluteAltitude: data.altitude,
                                accuracy: data.accuracy, precision: data.precision)
            } else if let error, !absoluteFailed {
                absoluteFailed = true
                recorder.record(note: "alt error \((error as NSError).code)")
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        altimeter.stopRelativeAltitudeUpdates()
        altimeter.stopAbsoluteAltitudeUpdates()
        isRunning = false
    }

    /// CoreMotion 的 timestamp 照文件是開機後秒數，轉成和定位同一個時間軸。
    /// 2026-12-05／06 實測 iOS 27 的絕對高度（CMAbsoluteAltitudeData）卻是 2001 年起算的秒數，
    /// 照開機秒數換算會寫成 2052 年；比開機時間大一天以上就當作 2001 年起算。
    static func date(of timestamp: TimeInterval, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
                     now: Date = Date()) -> Date {
        if timestamp > uptime + 86_400 { return Date(timeIntervalSinceReferenceDate: timestamp) }
        return now.addingTimeInterval(timestamp - uptime)
    }
}

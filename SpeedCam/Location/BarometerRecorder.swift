import CoreMotion
import Foundation

/// 讀氣壓計的相對高度，給兩個地方用（只記錄，不影響任何提醒）：
/// - 行車紀錄開啟時，把高度變化寫進同一份 CSV，供分析上下高架；手機沒有氣壓計或使用者不允許「動作與健身」時只留一列 note。
/// - 路線記錄中，每個定位點附上當下的相對高度（2026-12-22），騎完判斷上下快速道路・高架用。
/// 兩邊共用同一個氣壓計串流：一邊開著時另一邊再開始不會重新歸零，同一趟的高度才接得起來。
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
    /// 以下只在主執行緒改：哪些地方在用。
    private var tripRecorder: TripRecorder?
    private var rideActive = false
    private var relativeRunning = false
    private var absoluteRunning = false
    // 只在 queue 上讀寫：同一種錯誤只記一次，避免灌爆紀錄。
    private var relativeFailed = false
    private var absoluteFailed = false
    /// 最新一筆相對高度；氣壓計的佇列寫、主執行緒讀。
    private let lock = NSLock()
    private var latest: (time: Date, meters: Double)?
    /// 給 queue 上的回呼讀，主執行緒改；用 lock 保護。
    private var sink: TripRecorder?

    /// 在使用者打開行車紀錄開關時呼叫，讓「動作與健身」的詢問出現在設定頁，而不是開車途中。
    func requestPermissionIfNeeded() {
        guard probe == nil, !relativeRunning, CMAltimeter.isRelativeAltitudeAvailable(),
              CMAltimeter.authorizationStatus() == .notDetermined else { return }
        let altimeter = CMAltimeter()
        probe = altimeter
        altimeter.startRelativeAltitudeUpdates(to: queue) { [weak self] _, _ in
            altimeter.stopRelativeAltitudeUpdates()
            DispatchQueue.main.async { self?.probe = nil }
        }
    }

    // MARK: 行車紀錄

    func start(recorder: TripRecorder) {
        guard tripRecorder == nil else { return }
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
        tripRecorder = recorder
        setSink(recorder)
        let absolute = CMAltimeter.isAbsoluteAltitudeAvailable()
        recorder.record(note: "baro start absolute=\(absolute ? 1 : 0)")
        startRelativeIfNeeded()
        guard absolute, !absoluteRunning else { return }
        absoluteRunning = true
        queue.addOperation { self.absoluteFailed = false }
        altimeter.startAbsoluteAltitudeUpdates(to: queue) { [self] data, error in
            guard let recorder = currentSink() else { return }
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
        guard tripRecorder != nil else { return }
        tripRecorder = nil
        setSink(nil)
        if absoluteRunning {
            altimeter.stopAbsoluteAltitudeUpdates()
            absoluteRunning = false
        }
        stopRelativeIfUnused()
    }

    // MARK: 路線記錄

    /// 第一次開始時 iOS 會問「動作與健身」；拒絕或沒有氣壓計就不記高度，路線照常記錄。
    func startRide() {
        guard !rideActive, CMAltimeter.isRelativeAltitudeAvailable() else { return }
        switch CMAltimeter.authorizationStatus() {
        case .denied, .restricted: return
        default: break
        }
        rideActive = true
        startRelativeIfNeeded()
    }

    func stopRide() {
        guard rideActive else { return }
        rideActive = false
        stopRelativeIfUnused()
    }

    /// 定位當下的相對高度（公尺）；超過 3 秒沒有新讀數就當作沒有。
    func rideAltitude(at time: Date) -> Double? {
        guard rideActive else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let latest, abs(latest.time.timeIntervalSince(time)) <= 3 else { return nil }
        return latest.meters
    }

    // MARK: 共用串流

    private func startRelativeIfNeeded() {
        guard !relativeRunning else { return }
        relativeRunning = true
        queue.addOperation { self.relativeFailed = false }
        altimeter.startRelativeAltitudeUpdates(to: queue) { [self] data, error in
            if let data {
                let time = Self.date(of: data.timestamp)
                lock.lock()
                latest = (time, data.relativeAltitude.doubleValue)
                lock.unlock()
                currentSink()?.record(time: time, relativeAltitude: data.relativeAltitude.doubleValue,
                                      pressureKPa: data.pressure.doubleValue)
            } else if let error, !relativeFailed {
                relativeFailed = true
                currentSink()?.record(note: "baro error \((error as NSError).code)")
            }
        }
    }

    private func stopRelativeIfUnused() {
        guard relativeRunning, tripRecorder == nil, !rideActive else { return }
        altimeter.stopRelativeAltitudeUpdates()
        relativeRunning = false
        lock.lock()
        latest = nil
        lock.unlock()
    }

    private func setSink(_ recorder: TripRecorder?) {
        lock.lock()
        sink = recorder
        lock.unlock()
    }

    private func currentSink() -> TripRecorder? {
        lock.lock()
        defer { lock.unlock() }
        return sink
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

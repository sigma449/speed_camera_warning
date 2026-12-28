import CoreMotion
import Foundation
import SpeedCamCore

/// 機車模式讀手機的陀螺儀和加速度計，給兩個地方用（只記錄，不影響任何提醒）：
/// - 路線記錄：存在 `ride-*.motion`，騎完算最大傾角（2026-12-28）。
/// - 行車紀錄：同一份資料寫進 CSV，之後核對傾角和「固定／口袋」的判斷用。
/// 每秒讀約 100 次，每 0.1 秒平均成一筆；這種感測器不需要使用者允許。
final class MotionRecorder {
    /// Apple 建議整個 App 只用一個。
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "tw.speedcammap.motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    /// 以下只在主執行緒改。
    private var isRunning = false
    // 只在 queue 上讀寫。
    private var averager = MotionAverager()
    private var pending: [MotionSample] = []
    private var ride: RideRecorder?
    private var trip: TripRecorder?
    private var failed = false

    /// 哪些地方要用；兩個都沒有就停止讀取。汽車模式一律傳 nil。
    func update(ride: RideRecorder?, trip: TripRecorder?) {
        let isNeeded = ride != nil || trip != nil
        guard isNeeded || isRunning else { return }
        guard manager.isDeviceMotionAvailable else {
            // 沒有陀螺儀的裝置（例如模擬器）：傾角改用 GPS 估計
            if trip != nil, !isRunning { trip?.record(note: "motion unavailable") }
            return
        }
        queue.addOperation { [self] in
            if self.ride !== ride || self.trip !== trip { send() }
            self.ride = ride
            self.trip = trip
        }
        guard isNeeded != isRunning else { return }
        isRunning = isNeeded
        guard isNeeded else {
            manager.stopDeviceMotionUpdates()
            return
        }
        queue.addOperation { [self] in
            averager = MotionAverager()
            pending.removeAll()
            failed = false
        }
        manager.deviceMotionUpdateInterval = 0.01
        manager.startDeviceMotionUpdates(to: queue) { [self] motion, error in
            if let motion {
                add(motion)
            } else if let error, !failed {
                failed = true
                self.trip?.record(note: "motion error \((error as NSError).code)")
            }
        }
    }

    private func add(_ motion: CMDeviceMotion) {
        let w = motion.rotationRate, g = motion.gravity, a = motion.userAcceleration
        let sample = averager.add(time: BarometerRecorder.date(of: motion.timestamp),
                                  rotation: SIMD3(w.x, w.y, w.z),
                                  acceleration: SIMD3(g.x + a.x, g.y + a.y, g.z + a.z))
        guard let sample else { return }
        pending.append(sample)
        if pending.count >= 10 { send() }
    }

    /// 約每秒交出一次，不讓寫檔太零碎；結束那一刻可能少最後不到 1 秒。
    private func send() {
        guard !pending.isEmpty else { return }
        ride?.add(motion: pending)
        trip?.record(motion: pending)
        pending.removeAll(keepingCapacity: true)
    }
}

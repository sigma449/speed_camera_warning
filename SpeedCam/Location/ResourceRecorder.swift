import Darwin
import Foundation
import os
import SpeedCamCore
import UIKit

/// 行車紀錄開著時，每 10 秒在同一份 CSV 記一列 App 自己的 CPU、記憶體與當下狀態（`perf`）。
/// 模擬器量的地圖成本不準（畫圖要多繞一層），實機紀錄才看得出耗電與發熱；只記錄，不影響任何提醒。
@MainActor
final class ResourceRecorder {
    struct Context {
        let speedPageVisible: Bool
        let navigating: Bool
    }

    static let interval: TimeInterval = 10
    private var meter = CPUUsageMeter()
    private var lastSample: TimeInterval?
    private var turnedOnBatteryMonitoring = false

    /// 本趟紀錄開始：重設 CPU 基準，並打開電量讀取（只有這裡打開的才在結束時關掉）。
    func start() {
        meter = CPUUsageMeter()
        lastSample = nil
        let device = UIDevice.current
        if !device.isBatteryMonitoringEnabled {
            device.isBatteryMonitoringEnabled = true
            turnedOnBatteryMonitoring = true
        }
        if let cpu = Self.cpuSeconds() { _ = meter.percent(cpuSeconds: cpu, uptime: Self.uptime) }
    }

    func stop() {
        lastSample = nil
        if turnedOnBatteryMonitoring {
            UIDevice.current.isBatteryMonitoringEnabled = false
            turnedOnBatteryMonitoring = false
        }
    }

    /// 每次寫定位列時呼叫；距上一列滿 10 秒才寫，所以跟著巡航的每秒工作走，不另開計時器。
    func recordIfDue(to recorder: TripRecorder, time: Date, context: Context) {
        let now = Self.uptime
        if let lastSample, now - lastSample < Self.interval { return }
        lastSample = now
        recorder.record(resources: sample(uptime: now, context: context), time: time)
    }

    private func sample(uptime: TimeInterval, context: Context) -> ResourceSample {
        let device = UIDevice.current
        let foreground = UIApplication.shared.applicationState != .background
        let charging: Bool?
        switch device.batteryState {
        case .charging, .full: charging = true
        case .unplugged: charging = false
        default: charging = nil
        }
        let screen = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first?.screen
        let info = ProcessInfo.processInfo
        return ResourceSample(
            cpuPercent: Self.cpuSeconds().flatMap { meter.percent(cpuSeconds: $0, uptime: uptime) },
            footprintMB: Self.footprintMB(), availableMB: Self.availableMB(),
            thermal: Self.name(of: info.thermalState), lowPower: info.isLowPowerModeEnabled,
            batteryLevel: device.batteryLevel >= 0 ? Double(device.batteryLevel) : nil, charging: charging,
            brightness: foreground ? screen.map { Double($0.brightness) } : nil,
            screen: foreground ? (context.speedPageVisible ? "speed" : "map") : "background",
            navigating: context.navigating,
            followMode: MapFollowController.savedMode.rawValue)
    }

    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// 程序累計的 user＋system CPU 秒數（含已結束的執行緒）。
    private static func cpuSeconds() -> Double? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// 系統算給 App 的記憶體（phys_footprint），和 Xcode 記憶體儀表、被系統結束的依據相同。
    private static func footprintMB() -> Double? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Double(info.phys_footprint) / 1_048_576
    }

    /// 還能用多少記憶體才會被系統結束；模擬器等不適用時是 0，當作讀不到。
    private static func availableMB() -> Double? {
        let bytes = os_proc_available_memory()
        return bytes > 0 ? Double(bytes) / 1_048_576 : nil
    }

    private static func name(of state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

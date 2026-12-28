import Combine
import Darwin
import Foundation
import os
import SpeedCamCore
import UIKit

final class TripRecorder {
    struct Entry: Identifiable {
        var id: URL { url }
        let url: URL
        let start: Date
        let duration: TimeInterval
        let bytes: Int
        let isRecording: Bool
    }

    let changes = PassthroughSubject<Void, Never>()
    private let queue = DispatchQueue(label: "tw.speedcammap.trip-log", qos: .utility)
    private let fm = FileManager.default
    private let log = Logger(subsystem: "tw.speedcammap.app", category: "tripLog")
    private let byteLimit = 100_000_000
    private let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    // 以下寫入狀態只在 queue 存取；停寫後不會因下一筆定位而重新開檔。
    private var activeURL: URL?
    private var handle: FileHandle?
    private var buffer: [String] = []
    private var timer: DispatchSourceTimer?
    private var availableBytes = 0

    @MainActor
    func start(dataGeneratedAt: String, vehicle: VehicleMode) {
        let now = Date()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        var system = utsname()
        let device = uname(&system) == 0 ? withUnsafeBytes(of: &system.machine) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        } : "unknown"
        let note = "start app=\(version)(\(build)) data=\(dataGeneratedAt) ios=\(UIDevice.current.systemVersion) device=\(device) vehicle=\(vehicle.rawValue)"
        queue.async {
            guard self.handle == nil else { return }
            self.writing {
                let directory = try self.directory(create: true)
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = .current
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                let base = "trip-" + formatter.string(from: now)
                var url = directory.appendingPathComponent(base + ".csv")
                // 同一秒關閉再打開不能覆寫前一趟。
                var serial = 1
                while self.fm.fileExists(atPath: url.path) {
                    serial += 1
                    url = directory.appendingPathComponent("\(base)-\(serial).csv")
                }
                guard self.fm.createFile(atPath: url.path, contents: nil, attributes: self.protection) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                do {
                    try self.excludeFromBackup(url)
                    self.handle = try FileHandle(forWritingTo: url)
                } catch {
                    try self.fm.removeItem(at: url)
                    throw error
                }
                self.activeURL = url
                self.buffer = [TripLog.header, TripLog.row(time: now, note: note)]
                self.availableBytes = 0 // 第一次 flush 一併核對總容量及趟數。
                try self.writeBuffer()
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now() + 5, repeating: 5)
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    self.writing { try self.writeBuffer() }
                }
                self.timer = timer
                timer.resume()
            }
        }
    }

    func record(fix: VehicleFix?, time: Date, sections: [SectionEvent], cameras: [CameraAlertEvent],
                skipped: [SkippedCamera]) {
        queue.async {
            guard self.handle != nil else { return }
            let first = fix.map { TripLog.row(fix: $0) } ?? TripLog.row(time: time, note: "tick")
            self.writing {
                for row in [first] + sections.map({ TripLog.row(time: time, section: $0) })
                    + cameras.map({ TripLog.row(time: time, camera: $0) })
                    + skipped.map({ TripLog.row(time: time, skipped: $0) }) {
                    self.buffer.append(row)
                    if self.buffer.count >= 20 { try self.writeBuffer() }
                }
            }
        }
    }

    /// 氣壓計相對高度（`BarometerRecorder` 從自己的佇列呼叫）。
    func record(time: Date, relativeAltitude: Double, pressureKPa: Double) {
        append(TripLog.row(time: time, relativeAltitude: relativeAltitude, pressureKPa: pressureKPa))
    }

    /// iOS 15 起的系統絕對高度。
    func record(time: Date, absoluteAltitude: Double, accuracy: Double, precision: Double) {
        append(TripLog.row(time: time, absoluteAltitude: absoluteAltitude, accuracy: accuracy, precision: precision))
    }

    /// App 自己的 CPU／記憶體（`ResourceRecorder` 每 10 秒一列）。
    func record(resources: ResourceSample, time: Date) {
        append(TripLog.row(time: time, resources: resources))
    }

    /// 機車模式的陀螺儀與加速度計（`MotionRecorder` 約每秒一次）。
    func record(motion: [MotionSample]) {
        if let row = TripLog.row(motion: motion) { append(row) }
    }

    func record(note: String, time: Date = Date()) {
        append(TripLog.row(time: time, note: note))
    }

    /// 本趟未開始或已停止時直接丟棄，和定位列相同。
    private func append(_ row: String) {
        queue.async {
            guard self.handle != nil else { return }
            self.writing {
                self.buffer.append(row)
                if self.buffer.count >= 20 { try self.writeBuffer() }
            }
        }
    }

    func flush() {
        queue.sync { writing { try writeBuffer() } }
    }

    func stop() {
        let now = Date()
        queue.sync {
            guard handle != nil else { return }
            writing {
                buffer.append(TripLog.row(time: now, note: "stop"))
                try writeBuffer()
            }
            close()
        }
    }

    private func directory(create: Bool) throws -> URL {
        let url = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                             appropriateFor: nil, create: create).appendingPathComponent("TripLogs", isDirectory: true)
        if create {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: protection)
            try excludeFromBackup(url)
        }
        return url
    }

    private func excludeFromBackup(_ location: URL) throws {
        var url = location
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private func entries() throws -> [Entry] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .creationDateKey, .contentModificationDateKey, .fileSizeKey]
        let urls: [URL]
        do {
            urls = try fm.contentsOfDirectory(at: directory(create: false), includingPropertiesForKeys: Array(keys))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        return try urls.compactMap { url -> Entry? in
            guard url.pathExtension == "csv", url.lastPathComponent.hasPrefix("trip-") else { return nil }
            let v = try url.resourceValues(forKeys: keys)
            guard v.isRegularFile == true else { return nil }
            guard let start = v.creationDate, let end = v.contentModificationDate, let bytes = v.fileSize else {
                throw CocoaError(.fileReadUnknown)
            }
            let active = url.lastPathComponent == activeURL?.lastPathComponent
            return Entry(url: url, start: start, duration: max(0, (active ? Date() : end).timeIntervalSince(start)),
                         bytes: bytes, isRecording: active)
        }.sorted { $0.start > $1.start }
    }

    private func writeBuffer() throws {
        guard let handle, !buffer.isEmpty else { return }
        let data = Data((buffer.joined(separator: "\r\n") + "\r\n").utf8)
        if data.count > availableBytes {
            let files = try entries()
            availableBytes = byteLimit - files.reduce(0) { $0 + $1.bytes }
            var count = files.count
            for file in files.reversed() where !file.isRecording {
                if count <= 10 && availableBytes >= data.count { break }
                try fm.removeItem(at: file.url)
                availableBytes += file.bytes
                count -= 1
            }
            guard availableBytes >= data.count else { throw CocoaError(.fileWriteOutOfSpace) }
        }
        try handle.write(contentsOf: data)
        availableBytes -= data.count
        buffer.removeAll(keepingCapacity: true)
        changed()
    }

    private func writing(_ operation: () throws -> Void) {
        do { try operation() }
        catch { writeFailed(error) }
    }

    private func writeFailed(_ error: Error) {
        log.error("行車紀錄停寫：\(error.localizedDescription, privacy: .private)")
        close()
    }

    private func close() {
        timer?.cancel()
        timer = nil
        do { try handle?.close() }
        catch { log.error("行車紀錄關檔失敗：\(error.localizedDescription, privacy: .private)") }
        handle = nil
        activeURL = nil
        buffer.removeAll()
        changed()
    }

    private func changed() {
        DispatchQueue.main.async { self.changes.send() }
    }

    private func onQueue<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try operation() }) }
        }
    }

    func list() async throws -> [Entry] {
        try await onQueue { try self.entries() }
    }

    /// 不傳 url 即刪除全部已結束的行程。重新列舉，避免清單過期誤刪記錄中的檔案。
    func delete(_ url: URL? = nil) async throws {
        try await onQueue {
            defer { self.changed() }
            let files = try self.entries()
            if let url {
                guard let entry = files.first(where: { $0.url == url }) else { throw CocoaError(.fileNoSuchFile) }
                guard !entry.isRecording else { throw CocoaError(.fileWriteNoPermission) }
                try self.fm.removeItem(at: url)
            } else {
                for entry in files where !entry.isRecording { try self.fm.removeItem(at: entry.url) }
            }
        }
    }

    private var shareDirectory: URL { fm.temporaryDirectory.appendingPathComponent("TripLogShare", isDirectory: true) }

    func discardShare() {
        queue.async {
            do { try self.fm.removeItem(at: self.shareDirectory) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return }
            catch { self.log.error("清除行車紀錄分享副本失敗：\(error.localizedDescription, privacy: .private)") }
        }
    }

    func share(_ url: URL) async throws -> URL {
        try await onQueue {
            guard let entry = try self.entries().first(where: { $0.url == url }) else { throw CocoaError(.fileNoSuchFile) }
            if entry.isRecording {
                do { try self.writeBuffer() }
                catch {
                    self.writeFailed(error)
                    throw error
                }
            }
            try self.fm.createDirectory(at: self.shareDirectory, withIntermediateDirectories: true, attributes: self.protection)
            let copy = self.shareDirectory.appendingPathComponent(url.lastPathComponent)
            try self.fm.copyItem(at: url, to: copy)
            return copy
        }
    }
}

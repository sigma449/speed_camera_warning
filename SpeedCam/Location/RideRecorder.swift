import Combine
import Foundation
import os
import SpeedCamCore

/// 一趟已存檔的路線記錄。
struct RideEntry: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    let summary: RideSummary
}

/// 使用者按「記錄」存下的路線（2026-12-10）。和回報問題用的 `TripRecorder` 是兩回事，檔案各自獨立。
/// 每趟一個 CSV 邊走邊附加，結束時另存同名 JSON 摘要；App 中途被結束只剩 CSV 時，看清單會補算摘要。
final class RideRecorder {
    enum Outcome {
        case saved(RideEntry)
        /// 整趟沒有可用的定位，檔案已刪除。
        case empty
    }

    let changes = PassthroughSubject<Void, Never>()
    private let queue = DispatchQueue(label: "tw.speedcammap.rides", qos: .utility)
    private let fm = FileManager.default
    private let log = Logger(subsystem: "tw.speedcammap.app", category: "rides")
    private let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]

    private struct Active {
        let url: URL
        let handle: FileHandle
        let start: Date
        var statistics: RideStatistics
        var buffer: [String]
        var count = 0
    }
    /// 只在 queue 存取。
    private var active: Active?

    func start(at start: Date) throws {
        try queue.sync {
            guard active == nil else { return }
            let directory = try self.directory()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let base = "ride-" + formatter.string(from: start)
            var url = directory.appendingPathComponent(base + ".csv")
            // 同一秒結束又開始不能覆寫前一趟。
            var serial = 1
            while fm.fileExists(atPath: url.path) {
                serial += 1
                url = directory.appendingPathComponent("\(base)-\(serial).csv")
            }
            guard fm.createFile(atPath: url.path, contents: nil, attributes: protection) else {
                throw CocoaError(.fileWriteUnknown)
            }
            active = Active(url: url, handle: try FileHandle(forWritingTo: url), start: start,
                            statistics: RideStatistics(start: start), buffer: [RideLog.header])
        }
    }

    /// 寫檔失敗就停止這趟，已寫入的部分保留；`onFailure` 在主執行緒呼叫。
    func add(_ point: RidePoint, onFailure: @escaping @MainActor (Error) -> Void) {
        queue.async {
            guard self.active != nil else { return }
            self.active?.statistics.add(point)
            self.active?.buffer.append(RideLog.row(point))
            self.active?.count += 1
            // 約 5 秒寫一次，App 被系統結束最多少幾秒。
            guard let active = self.active, active.buffer.count >= 5 else { return }
            do {
                try self.writeBuffer()
            } catch {
                self.log.error("路線記錄停寫：\(error.localizedDescription, privacy: .private)")
                try? active.handle.close()
                self.active = nil
                self.changed()
                Task { @MainActor in onFailure(error) }
            }
        }
    }

    /// 寫完並存檔。App 即將結束時也會呼叫，所以是同步的。沒有在記錄時回 nil。
    func finish(at end: Date) throws -> Outcome? {
        try queue.sync { () throws -> Outcome? in
            guard let current = active else { return nil }
            defer { changed() }
            guard current.count > 0 else {
                active = nil
                try? current.handle.close()
                try fm.removeItem(at: current.url)
                return .empty
            }
            defer {
                active = nil
                try? current.handle.close()
            }
            try writeBuffer()
            let summary = current.statistics.summary(end: end)
            saveSummary(summary, for: current.url)
            return .saved(RideEntry(url: current.url, summary: summary))
        }
    }

    func discard() throws {
        try queue.sync {
            guard let current = active else { return }
            active = nil
            defer { changed() }
            try? current.handle.close()
            try fm.removeItem(at: current.url)
        }
    }

    /// 新的在前。`unreadable` 是讀不到的趟數，檔案保留不動。
    func list() async throws -> (entries: [RideEntry], unreadable: Int) {
        try await onQueue {
            let files = try self.fm.contentsOfDirectory(at: self.directory(), includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "csv" && $0.lastPathComponent.hasPrefix("ride-")
                    && $0.lastPathComponent != self.active?.url.lastPathComponent }
            var entries: [RideEntry] = []
            var unreadable = 0
            for url in files {
                do {
                    if let summary = try self.summary(for: url) { entries.append(RideEntry(url: url, summary: summary)) }
                } catch {
                    unreadable += 1
                    self.log.error("讀取路線記錄失敗：\(error.localizedDescription, privacy: .private)")
                }
            }
            return (entries.sorted { $0.summary.start > $1.summary.start }, unreadable)
        }
    }

    func points(of entry: RideEntry) async throws -> [RidePoint] {
        try await onQueue { RideLog.points(from: try String(contentsOf: entry.url, encoding: .utf8)) }
    }

    func delete(_ entry: RideEntry) async throws {
        try await onQueue {
            defer { self.changed() }
            try self.fm.removeItem(at: entry.url)
            let summary = self.summaryURL(entry.url)
            if self.fm.fileExists(atPath: summary.path) { try self.fm.removeItem(at: summary) }
        }
    }

    // MARK: 以下只在 queue 執行

    private func directory() throws -> URL {
        let url = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Rides", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: protection)
        return url
    }

    private func summaryURL(_ csv: URL) -> URL {
        csv.deletingPathExtension().appendingPathExtension("json")
    }

    private func writeBuffer() throws {
        guard let current = active, !current.buffer.isEmpty else { return }
        try current.handle.write(contentsOf: Data((current.buffer.joined(separator: "\n") + "\n").utf8))
        active?.buffer.removeAll(keepingCapacity: true)
    }

    /// 摘要存不進去不影響路線本身，下次看清單會再補算。
    private func saveSummary(_ summary: RideSummary, for csv: URL) {
        do {
            try JSONEncoder().encode(summary)
                .write(to: summaryURL(csv), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            log.error("路線記錄摘要存檔失敗：\(error.localizedDescription, privacy: .private)")
        }
    }

    private func summary(for csv: URL) throws -> RideSummary? {
        let stored = summaryURL(csv)
        if fm.fileExists(atPath: stored.path) {
            do {
                return try JSONDecoder().decode(RideSummary.self, from: Data(contentsOf: stored))
            } catch is DecodingError {
                log.error("路線記錄摘要格式不符，改由路線重算")
            }
        }
        // 上次沒有正常結束（例如 App 被系統結束）：用已寫入的點補算。
        let points = RideLog.points(from: try String(contentsOf: csv, encoding: .utf8))
        guard let first = points.first, let last = points.last else {
            try fm.removeItem(at: csv)
            return nil
        }
        var statistics = RideStatistics(start: first.time)
        for point in points { statistics.add(point) }
        let summary = statistics.summary(end: last.time)
        saveSummary(summary, for: csv)
        return summary
    }

    private func changed() {
        DispatchQueue.main.async { self.changes.send() }
    }

    private func onQueue<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try operation() }) }
        }
    }
}

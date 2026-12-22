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
    /// 只做寫入：開始／結束會在主執行緒等它，不能和讀清單共用，否則會卡住測速提醒。
    private let queue = DispatchQueue(label: "tw.speedcammap.rides", qos: .userInitiated)
    private let reader = DispatchQueue(label: "tw.speedcammap.rides.reader", qos: .utility)
    private let fm = FileManager.default
    private let log = Logger(subsystem: "tw.speedcammap.app", category: "rides")
    private let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]

    private struct Active {
        let url: URL
        let handle: FileHandle
        var statistics: RideStatistics
        var count = 0
        /// 寫檔失敗後不再寫入，等結束或刪除時處理。
        var failure: Error?
    }
    /// 只在 queue 存取。
    private var active: Active?

    func start(at start: Date) throws {
        try queue.sync {
            if let current = active {
                guard current.failure != nil else { return }
                try? current.handle.close()
                active = nil
            }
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
            let handle = try FileHandle(forWritingTo: url)
            try handle.write(contentsOf: Data((RideLog.header + "\n").utf8))
            active = Active(url: url, handle: handle, statistics: RideStatistics(start: start))
        }
    }

    /// 寫檔失敗就停止這趟，已寫入的部分保留；`onFailure` 在主執行緒呼叫。
    func add(_ point: RidePoint, onFailure: @escaping @MainActor (Error) -> Void) {
        queue.async {
            guard var current = self.active, current.failure == nil else { return }
            do {
                // 每點直接寫（約每秒 50 位元組），App 被系統結束也不會少掉前面的路線。
                try current.handle.write(contentsOf: Data((RideLog.row(point) + "\n").utf8))
                current.statistics.add(point)
                current.count += 1
            } catch {
                self.log.error("路線記錄停寫：\(error.localizedDescription, privacy: .private)")
                current.failure = error
                Task { @MainActor in onFailure(error) }
            }
            self.active = current
            if current.failure != nil { self.changed() }
        }
    }

    /// 寫完並存檔。App 即將結束時也會呼叫，所以是同步的。沒有在記錄時回 nil。
    func finish(at end: Date) throws -> Outcome? {
        try queue.sync { () throws -> Outcome? in
            guard let current = active else { return nil }
            // 先存好摘要再清掉 active，讀清單時才不會把剛結束的這趟當成沒有摘要。
            defer {
                active = nil
                changed()
            }
            try? current.handle.close()
            if let failure = current.failure { throw failure }
            guard current.count > 0 else {
                try fm.removeItem(at: current.url)
                return .empty
            }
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
        try await reading {
            let all = try self.fm.contentsOfDirectory(at: self.directory(), includingPropertiesForKeys: nil)
            let recording = self.queue.sync { self.active.flatMap { $0.failure == nil ? $0.url.lastPathComponent : nil } }
            let files = all.filter { $0.pathExtension == "csv" && $0.lastPathComponent.hasPrefix("ride-")
                && $0.lastPathComponent != recording }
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

    /// 這趟走了哪幾段國道／快速道路／高架。已經算過（同一版判斷方法）就直接回傳，否則現在算並存進摘要 JSON。
    /// 要讀整份全台路網，所以在讀取用的背景佇列做，不擋住畫面（CI Linux 讀路網加算三條路線共約 0.8 秒，手機未量）。
    func expressways(for entry: RideEntry) async throws -> ExpresswayAnalysis {
        try await reading {
            var summary = (try? self.storedSummary(for: entry.url)) ?? entry.summary
            if let done = summary.expressways, done.isCurrent { return done }
            let network = try ExpresswayNetworkStore.load()
            let points = RideLog.points(from: try String(contentsOf: entry.url, encoding: .utf8))
            let analysis = ExpresswayDetector.analyse(points: points, network: network)
            summary.expressways = analysis
            self.saveSummary(summary, for: entry.url)
            return analysis
        }
    }

    func points(of entry: RideEntry) async throws -> [RidePoint] {
        try await reading { RideLog.points(from: try String(contentsOf: entry.url, encoding: .utf8)) }
    }

    func delete(_ entry: RideEntry) async throws {
        try await reading {
            defer { self.changed() }
            try self.fm.removeItem(at: entry.url)
            let summary = self.summaryURL(entry.url)
            if self.fm.fileExists(atPath: summary.path) { try self.fm.removeItem(at: summary) }
        }
    }

    // MARK: 檔案

    /// 排除在 iCloud／電腦備份之外：畫面上寫明路線只存在這支手機。
    private func directory() throws -> URL {
        var url = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Rides", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: protection)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return url
    }

    private func summaryURL(_ csv: URL) -> URL {
        csv.deletingPathExtension().appendingPathExtension("json")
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

    private func storedSummary(for csv: URL) throws -> RideSummary {
        try JSONDecoder().decode(RideSummary.self, from: Data(contentsOf: summaryURL(csv)))
    }

    private func summary(for csv: URL) throws -> RideSummary? {
        if fm.fileExists(atPath: summaryURL(csv).path) {
            do {
                return try storedSummary(for: csv)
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

    private func reading<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            reader.async { continuation.resume(with: Result { try operation() }) }
        }
    }
}

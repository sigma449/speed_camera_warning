import Foundation

/// 手機動作感測器每 0.1 秒的平均。三個軸是手機自己的方向，所以手機怎麼裝都可以。
public struct MotionSample: Equatable, Sendable {
    public var time: Date
    /// 角速度（rad/s，右手定則，同 iOS 的 rotationRate）。
    public var rotation: SIMD3<Double>
    /// iOS 的 gravity＋userAcceleration（G）：靜止時指向地面，往前加速時偏向後方。
    public var acceleration: SIMD3<Double>
    /// 這 0.1 秒內加速度的起伏（G），看震動大小用。
    public var shake: Double

    public init(time: Date, rotation: SIMD3<Double>, acceleration: SIMD3<Double>, shake: Double = 0) {
        self.time = time
        self.rotation = rotation
        self.acceleration = acceleration
        self.shake = shake
    }
}

/// 把感測器的讀數（約 100 Hz）每 0.1 秒平均成一筆：濾掉引擎震動，檔案也小得多。
public struct MotionAverager: Sendable {
    public static let interval: TimeInterval = 0.1

    private var slot: Int?
    private var count = 0.0
    private var origin = 0.0
    private var time = 0.0
    private var rotation = SIMD3<Double>.zero
    private var acceleration = SIMD3<Double>.zero
    private var squares = 0.0

    public init() {}

    /// 進到下一個 0.1 秒時，回傳前一個 0.1 秒的平均；壞掉的讀數略過。
    public mutating func add(time date: Date, rotation w: SIMD3<Double>, acceleration a: SIMD3<Double>) -> MotionSample? {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite, abs(seconds) < 1e11, (w + a).sum().isFinite else { return nil }
        let current = Int((seconds / Self.interval).rounded(.down))
        let finished = current == slot ? nil : flush()
        if slot == nil {
            slot = current
            origin = seconds
        }
        count += 1
        time += seconds - origin
        rotation += w
        acceleration += a
        squares += (a * a).sum()
        return finished
    }

    /// 取出還沒滿 0.1 秒的最後一筆。
    public mutating func flush() -> MotionSample? {
        guard slot != nil, count > 0 else { return nil }
        let mean = acceleration / count
        let spread = max(0, squares / count - (mean * mean).sum()).squareRoot()
        let sample = MotionSample(time: Date(timeIntervalSince1970: origin + time / count),
                                  rotation: rotation / count, acceleration: mean, shake: spread)
        self = MotionAverager()
        return sample
    }
}

/// 動作感測器的存檔格式，兩個地方共用同一種 18 位元組的紀錄（全部 little-endian）：
/// - 路線記錄：和 `ride-*.csv` 同名的 `.motion`，檔頭 16 位元組（SCMO、版本、車種、開始時間）後面一直附加，
///   一小時約 650 KB。App 中途被結束時，檔頭的車種讓這趟仍算得出傾角。
/// - 行車紀錄：每秒一列 `motion`，內容是 base64（一小時約 1 MB）。
///
/// 每筆：UInt32 距開始的毫秒、Int16×3 角速度、Int16×3 加速度、UInt16 起伏，後三者乘以 2000（範圍約 ±16）。
public enum MotionLog {
    public struct Contents: Equatable, Sendable {
        public var start: Date
        public var vehicle: VehicleMode
        public var samples: [MotionSample]
    }

    /// 路線記錄旁邊那個檔的副檔名。
    public static let fileExtension = "motion"
    public static let headerSize = 16
    static let magic = Array("SCMO".utf8)
    static let version: UInt8 = 1
    static let recordSize = 18
    private static let scale = 2_000.0
    /// 檔案裡的車種代號：只會是機車，汽車不存。
    private static let vehicles: [VehicleMode] = [.car, .motorcycleRedYellow, .motorcycleWhite]

    public static func header(start: Date, vehicle: VehicleMode) -> Data {
        var data = Data(magic)
        data.append(version)
        data.append(UInt8(vehicles.firstIndex(of: vehicle) ?? 0))
        data.append(contentsOf: [0, 0])
        append(start.timeIntervalSince1970.bitPattern, to: &data)
        return data
    }

    public static func records(_ samples: [MotionSample], since start: Date) -> Data {
        var data = Data(capacity: samples.count * recordSize)
        for s in samples {
            let ms = (s.time.timeIntervalSince(start) * 1_000).rounded()
            guard ms.isFinite, ms >= 0, ms <= Double(UInt32.max) else { continue }
            append(UInt32(ms), to: &data)
            for value in [s.rotation.x, s.rotation.y, s.rotation.z, s.acceleration.x, s.acceleration.y, s.acceleration.z] {
                append(Int16(max(-32_767, min(32_767, (value * scale).rounded()))), to: &data)
            }
            append(UInt16(max(0, min(65_535, (s.shake * scale).rounded()))), to: &data)
        }
        return data
    }

    /// 不是這種檔案、版本太新或檔頭不完整就回 nil；最後寫到一半的那筆不採用。
    public static func decode(_ data: Data) -> Contents? {
        let bytes = [UInt8](data)
        guard bytes.count >= headerSize, Array(bytes[0..<4]) == magic, bytes[4] == version,
              vehicles.indices.contains(Int(bytes[5])) else { return nil }
        let start = Double(bitPattern: read(bytes, at: 8, as: UInt64.self))
        guard start.isFinite else { return nil }
        let origin = Date(timeIntervalSince1970: start)
        return Contents(start: origin, vehicle: vehicles[Int(bytes[5])],
                        samples: samples(from: bytes[headerSize...], since: origin))
    }

    /// 沒有檔頭的紀錄（行車紀錄的一列）。時間沒有往前的略過，後面的計算才不會出錯。
    static func samples(from bytes: ArraySlice<UInt8>, since start: Date) -> [MotionSample] {
        var out: [MotionSample] = []
        out.reserveCapacity(bytes.count / recordSize)
        var last: UInt32?
        var at = bytes.startIndex
        while at + recordSize <= bytes.endIndex {
            defer { at += recordSize }
            let ms = read(bytes, at: at, as: UInt32.self)
            if let last, ms <= last { continue }
            last = ms
            func value(_ index: Int) -> Double {
                Double(Int16(bitPattern: read(bytes, at: at + 4 + index * 2, as: UInt16.self))) / scale
            }
            out.append(MotionSample(time: start.addingTimeInterval(Double(ms) / 1_000),
                                    rotation: SIMD3(value(0), value(1), value(2)),
                                    acceleration: SIMD3(value(3), value(4), value(5)),
                                    shake: Double(read(bytes, at: at + 16, as: UInt16.self)) / scale))
        }
        return out
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func read<Bytes: RandomAccessCollection, T: FixedWidthInteger>(_ bytes: Bytes, at index: Int, as type: T.Type) -> T
    where Bytes.Element == UInt8, Bytes.Index == Int {
        var value: T = 0
        for i in 0..<(T.bitWidth / 8) { value |= T(truncatingIfNeeded: bytes[index + i]) << (8 * i) }
        return value
    }
}

extension TripLog {
    /// 機車模式的動作感測器原始資料：約每秒一列，內容是 `MotionLog` 的紀錄轉 base64，時間從這一列的時間起算。
    /// 給之後核對傾角、調整「固定／口袋」的判斷用。
    public static func row(motion samples: [MotionSample]) -> String? {
        guard let first = samples.first else { return nil }
        return motionRow(at: first.time, MotionLog.records(samples, since: first.time).base64EncodedString())
    }
}

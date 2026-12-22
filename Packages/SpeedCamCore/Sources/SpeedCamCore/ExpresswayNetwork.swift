import Foundation

/// 路線記錄判斷「快速道路・高架」用的路網（App 內建的 `expressway_network.json`，由 data-pipeline 的
/// `build_expressway_network.py` 從 OpenStreetMap 產生，ODbL）。
///
/// X＝國道、快速道路、高架道路與它們的匝道；一般道路只有 X 周圍約 100～200 m 內的部分。
public struct ExpresswayNetwork: Sendable {
    public static let supportedVersion = 1

    public struct Way: Sendable, Equatable {
        public let label: Int
        public let flags: Int
        public let points: [GeoPoint]

        public init(label: Int, flags: Int, points: [GeoPoint]) {
            self.label = label
            self.flags = flags
            self.points = points
        }

        /// 國道、快速道路、高架道路或其匝道。
        public var isExpressway: Bool { flags & 1 != 0 }
        public var isLink: Bool { flags & 2 != 0 }
        /// 橋梁或 layer ≥ 1。
        public var isElevated: Bool { flags & 4 != 0 }
        /// 1＝只能順著點的順序走，-1＝只能逆著走，0＝雙向。
        public var oneway: Int { flags & 8 != 0 ? 1 : (flags & 16 != 0 ? -1 : 0) }
        /// 國道（含國道匝道）。
        public var isFreeway: Bool { flags & 32 != 0 }
    }

    /// 一般道路和 X 共用的節點：只有經過這種地方才可能上下快速道路。
    public struct Junction: Sendable, Equatable {
        public enum Kind: Int, Sendable {
            /// 只能從一般道路上 X。
            case on = 0
            /// 只能從 X 下到一般道路。
            case off = 1
            case both = 2
        }

        public let point: GeoPoint
        /// 相接的那條 X（`ways` 的索引）。
        public let way: Int
        public let kind: Kind
        /// 沿匝道 1.5 km 內會到高架：上下時氣壓高度應有明顯變化。
        public let leadsToElevated: Bool

        public init(point: GeoPoint, way: Int, kind: Kind, leadsToElevated: Bool) {
            self.point = point
            self.way = way
            self.kind = kind
            self.leadsToElevated = leadsToElevated
        }
    }

    public let generatedAt: String
    public let labels: [String]
    public let ways: [Way]
    public let junctions: [Junction]
    public let signals: [GeoPoint]

    public init(labels: [String], ways: [Way], junctions: [Junction], signals: [GeoPoint], generatedAt: String = "") {
        self.labels = labels
        self.ways = ways
        self.junctions = junctions
        self.signals = signals
        self.generatedAt = generatedAt
    }

    public func label(of way: Way) -> String {
        labels.indices.contains(way.label) ? labels[way.label] : ""
    }

    public enum DecodeError: Error, Equatable {
        case unsupportedVersion(Int)
        case invalid(String)
    }

    public static func decode(from data: Data) throws -> ExpresswayNetwork {
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        guard raw.version == supportedVersion else { throw DecodeError.unsupportedVersion(raw.version) }
        var ways: [Way] = []
        ways.reserveCapacity(raw.ways.count)
        for way in raw.ways {
            guard raw.labels.indices.contains(way.label) else { throw DecodeError.invalid("label \(way.label)") }
            ways.append(Way(label: way.label, flags: way.flags, points: try points(way.points)))
        }
        let junctions = try raw.junctions.map { j -> Junction in
            guard j.count == 5, ways.indices.contains(j[2]), let kind = Junction.Kind(rawValue: j[3]) else {
                throw DecodeError.invalid("junction")
            }
            return Junction(point: GeoPoint(lat: Double(j[0]) / scale, lon: Double(j[1]) / scale), way: j[2], kind: kind,
                            leadsToElevated: j[4] != 0)
        }
        return ExpresswayNetwork(labels: raw.labels, ways: ways, junctions: junctions,
                                 signals: try points(raw.signals), generatedAt: raw.generatedAt)
    }

    /// 1e-5 度整數；第一點之後存差值。
    private static let scale = 100_000.0

    private static func points(_ values: [Int]) throws -> [GeoPoint] {
        guard values.count % 2 == 0 else { throw DecodeError.invalid("odd coordinates") }
        var out: [GeoPoint] = []
        out.reserveCapacity(values.count / 2)
        var lat = 0, lon = 0
        var i = 0
        while i < values.count {
            lat += values[i]
            lon += values[i + 1]
            out.append(GeoPoint(lat: Double(lat) / scale, lon: Double(lon) / scale))
            i += 2
        }
        return out
    }

    private struct Raw: Decodable {
        let version: Int
        let generatedAt: String
        let labels: [String]
        let ways: [RawWay]
        let junctions: [[Int]]
        let signals: [Int]
    }

    private struct RawWay: Decodable {
        let label: Int
        let flags: Int
        let points: [Int]

        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            label = try c.decode(Int.self)
            flags = try c.decode(Int.self)
            points = try c.decode([Int].self)
        }
    }
}

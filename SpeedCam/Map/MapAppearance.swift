import Foundation
import MapKit
import os
import SpeedCamCore
import UIKit

enum RouteLineStyle: String {
    case current, whiteCasing, darkCasing

    var casingColor: UIColor? {
        switch self {
        case .current: return nil
        case .whiteCasing: return .white
        case .darkCasing: return .black
        }
    }

    static func lineWidth(isPreview: Bool) -> CGFloat { isPreview ? 8 : 7 }

    /// 導航中已經走過的路段（2026-12-07 使用者要求藍線走過的部分改灰色）。
    static let traveledColor = UIColor.systemGray
}

/// 底圖樣式。使用者在設定「地圖樣式」裡選；`-mapStyle roads|dark|apple` 只暫時覆寫（CI 比對用，不儲存）。
/// 2026-12-07 使用者要求接近 Google 導航：凸顯道路本身，不要讓建築和地標搶眼。
/// MapKit 不能改道路顏色，只能關掉 3D 建物／地形、減少地標，深色版則加大道路和背景的對比。
enum MapBaseStyle: String, CaseIterable, Identifiable {
    /// 道路優先：平面地圖，只留加油站、停車場、充電站。
    case roads
    /// 道路優先＋深色底圖。
    case dark
    /// Apple 原本的標準地圖：全部地標、3D 建物。
    case apple

    static let defaultStyle: MapBaseStyle = .roads

    var id: String { rawValue }

    var title: String {
        switch self {
        case .roads: return "道路優先"
        case .dark: return "道路優先（深色）"
        case .apple: return "Apple 原樣"
        }
    }

    var detail: String {
        switch self {
        case .roads: return "只留加油站、停車場和充電站，道路比較清楚"
        case .dark: return "同上，底圖改深色，道路和背景對比最大"
        case .apple: return "Apple 的標準地圖，顯示全部地標和 3D 建物"
        }
    }

    /// 道路優先要隱藏大部分地標、改平面；Apple 原樣不動。
    var focusesOnRoads: Bool { self != .apple }
    var forcesDark: Bool { self == .dark }

    /// 騎車、開車用得到的地標，其餘都隱藏。
    static let keptPlaceCategories: [MKPointOfInterestCategory] = [.gasStation, .parking, .evCharger]

    static var launchOverride: MapBaseStyle? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-mapStyle") else { return nil }
        guard i + 1 < arguments.count, let style = MapBaseStyle(rawValue: arguments[i + 1]) else {
            Logger(subsystem: "tw.speedcammap.app", category: "launch").error("無效的地圖啟動參數：-mapStyle")
            return nil
        }
        return style
    }

    static func resolved(stored: MapBaseStyle) -> MapBaseStyle { launchOverride ?? stored }
}

enum MapEmphasis: String {
    case current, muted
}

enum RouteComparisonMode: String {
    case preview, navigation2D, navigation3D

    /// 導航鏡頭的對照圖也畫出灰色的已走路段。
    var showsTraveled: Bool { self != .preview }
}

/// 只讀本次啟動參數，不寫入使用者偏好設定。
struct MapAppearance {
    let routeLineStyle: RouteLineStyle
    let emphasis: MapEmphasis
    let comparison: RouteComparisonMode?

    // 師大市區接河岸的示意線，只比較繪圖樣式，不代表可行駛路線。
    static let demoPolyline: MKPolyline = {
        let points: [(Double, Double)] = [
            (25.026266, 121.537650), (25.025132, 121.537556),
            (25.023500, 121.536100), (25.022472, 121.535033),
            (25.021279, 121.530923), (25.020242, 121.529817),
            (25.018700, 121.528500), (25.019800, 121.526200),
            (25.018600, 121.525600), (25.016000, 121.526300),
            (25.012700, 121.528500), (25.011100, 121.531000),
            (25.010500, 121.533600), (25.008000, 121.534000),
            (25.005919, 121.534214),
        ]
        let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1) }
        return MKPolyline(coordinates: coordinates, count: coordinates.count)
    }()
    static let demoCameraCenter = CLLocationCoordinate2D(latitude: 25.0165, longitude: 121.5310)
    /// 灰色和藍色的分界點：2D 導航對照的鏡頭中心（中心點離示意線約 350 m，1,500 m 鏡頭拍不到路線）。
    static var demoSplitCoordinate: CLLocationCoordinate2D {
        let count = demoTraveledPolyline.pointCount
        guard count > 0 else { return demoCameraCenter }
        return demoTraveledPolyline.points()[count - 1].coordinate
    }
    /// 示意線走到最接近鏡頭中心的位置為止，當作已經走過的路段。
    static let demoTraveledPolyline: MKPolyline = {
        let points = MapItems.coordinates(of: demoPolyline)
        let center = GeoPoint(lat: demoCameraCenter.latitude, lon: demoCameraCenter.longitude)
        let trail = RouteTrail.traveled(points, upTo: RouteTrail.distanceAlong(points, nearestTo: center))
        let coordinates = trail.map(\.coordinate)
        return MKPolyline(coordinates: coordinates, count: coordinates.count)
    }()

    init(arguments: [String]) {
        routeLineStyle = Self.option("-routeLineStyle", in: arguments) ?? .current
        emphasis = Self.option("-mapEmphasis", in: arguments) ?? .current
        comparison = arguments.contains("-routeStyleDemo")
            ? Self.option("-routeComparison", in: arguments) ?? .preview : nil
    }

    private static func option<T: RawRepresentable>(_ key: String, in arguments: [String]) -> T? where T.RawValue == String {
        guard let i = arguments.firstIndex(of: key) else { return nil }
        guard i + 1 < arguments.count, let value = T(rawValue: arguments[i + 1]) else {
            Logger(subsystem: "tw.speedcammap.app", category: "launch").error("無效的地圖啟動參數：\(key, privacy: .public)")
            return nil
        }
        return value
    }
}

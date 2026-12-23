import SpeedCamCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppPreferences.autoStartCruiseKey) private var autoStartCruise = true
    @State private var mapLanguage = MapLanguage.selected
    @State private var showRestartNotice = false
    @State private var confirmReset = false

    /// 改了語言但還沒重新開啟 App。
    private var languagePending: Bool { mapLanguage != MapLanguage.atLaunch }

    var body: some View {
        AdaptiveNavigationStack {
            Form {
                Section {
                    Picker("搜尋與導航語言", selection: $mapLanguage) {
                        ForEach([MapLanguage.traditionalChinese, .english, .system]) { language in
                            Text(language.shortName).tag(language)
                        }
                    }
                    .pickerStyle(.segmented)
                    if languagePending {
                        Button {
                            restartForLanguage()
                        } label: {
                            Label("立即重新開啟 App，改用「\(mapLanguage.displayName)」", systemImage: "arrow.clockwise")
                        }
                    }
                } header: {
                    Text("搜尋與導航語言")
                } footer: {
                    Text("地圖上的地名、搜尋結果、導航的轉彎指示都會用這個語言，不必改整支手機的語言。App 本身的文字一律是中文。iOS 規定要重新開啟 App 才會生效。目前使用：\(MapLanguage.active)")
                }

                Section {
                    Picker("車種", selection: $model.settings.vehicleMode) {
                        ForEach(VehicleMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("車種")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("紅黃牌機車：避開國道和收費道路，可以走快速道路和市區高架。白牌機車：只走平面道路。機車路線仍是用汽車的路網規劃，不知道哪些路段禁行機車，請依現場標誌行駛。")
                        if !LegacySupport.supportsRoutePreferences {
                            Text("這支 iPhone 的 iOS 太舊，不能要求 Apple 避開高速或收費，機車路線幾乎都會跳提醒，也可能走到快速道路或高架，和 iOS 16 以上的手機不一樣。")
                        }
                    }
                }

                Group {
                    Section {
                        Toggle("開啟 App 時自動開始巡航", isOn: $autoStartCruise)
                        if model.isCruising {
                            Button("停止巡航", role: .destructive) { model.stopCruise() }
                        }
                    } header: {
                        Text("巡航")
                    } footer: {
                        Text("開啟後，打開 App 就會開始偵測測速照相，不用再按「開始巡航」。從多工畫面滑掉 App 也會停止巡航；只鎖定螢幕或切到別的 App 不會停。")
                    }
                    RideSettingsSection {
                        RideListView(recorder: model.rideRecorder, isDaylight: model.isDaylight)
                    }
                    Section("行車紀錄（回報提醒問題用）") {
                        NavigationLink {
                            TripLogView(enabled: Binding(get: { model.tripLogEnabled }, set: model.setTripLogEnabled),
                                        recorder: model.tripRecorder)
                        } label: {
                            LabeledValue("管理行車紀錄", value: model.tripLogEnabled ? "已開啟" : "已關閉")
                                .frame(minHeight: 44)
                        }
                    }
                    Section {
                        NavigationLink {
                            SavedPlacesView()
                        } label: {
                            LabeledValue("管理常用地點", value: savedPlacesSummary)
                        }
                    } header: {
                        Text("常用地點")
                    } footer: {
                        Text("只存在這支手機，不會上傳。搜尋目的地時會列在最上面，點一下就預覽路線。")
                    }
                    MapStyleSettings()
                    SpeedMotionSettings()
                    BannerStyleSettings()
                    Section {
                        Toggle("移動式熱點", isOn: $model.settings.mobileHotspotsEnabled)
                        Toggle("科技執法（非測速）", isOn: $model.settings.nonSpeedTechEnabled)
                        Toggle("聲音照相", isOn: $model.settings.noiseCamerasEnabled)
                    } header: {
                        Text("提醒類型")
                    } footer: {
                        Text("三種預設開啟，需有可靠位置資料才會提醒。移動式是公告熱點，不表示目前有取締。熱點、聲音照相和非測速科技只預告一次、不發超速嗶聲；含測速的科技設備不受「非測速」開關影響。")
                    }
                    Section {
                        NavigationLink {
                            UserCameraEditsView()
                        } label: {
                            LabeledValue("管理照相點",
                                value: "\(model.userCameraEdits.added.count) 新增・\(model.userCameraEdits.modified.count) 修改・\(model.userCameraEdits.hidden.count) 隱藏")
                        }
                    } header: {
                        Text("我的照相點")
                    } footer: {
                        Text("只存在這支手機。可修改、復原、刪除或匯出給維護者；不會自動上傳。")
                    }
                }


                AlertDistanceSettings(settings: $model.settings)

                OverspeedWarningSettings(settings: $model.settings)

                Section {
                    Stepper(value: $model.settings.sectionToleranceKmh, in: AlertSettings.sectionToleranceRange, step: 5) {
                        LabeledValue("區間容許值（預設）", value: "+\(Int(model.settings.sectionToleranceKmh)) km/h")
                    }

                    NavigationLink {
                        SectionToleranceView()
                    } label: {
                        LabeledValue("個別區間設定",
                                     value: model.settings.sectionToleranceOverrides.isEmpty
                                         ? "未設定" : "\(model.settings.sectionToleranceOverrides.count) 段")
                    }
                    Stepper(value: $model.settings.sectionSafetyMargin, in: 0...0.10, step: 0.01) {
                        LabeledValue("安全餘裕", value: "\(Int((model.settings.sectionSafetyMargin * 100).rounded()))%")
                    }
                    Toggle("最後 30 秒、10 秒額外提醒", isOn: $model.settings.sectionFinalCountdown)
                } header: {
                    Text("區間測速")
                } footer: {
                    Text("接近起點時會先預告（距離和照相點相同）。倒數 = 區間長度 ÷（速限＋容許值）×（1＋安全餘裕）− 已經過秒數，隧道裡沒有定位時依時間繼續倒數。容許值也套用在區間內的超速嗶聲。預設 +10（例如北宜公路表定 40 → 以 50 計算），最多 +20；可在「個別區間設定」挑選特定區間另外設定。每分鐘語音提醒一次剩幾秒，歸零時提醒「可依速限行駛」。")
                }

                Section("聲音") {
                    Toggle("語音提醒", isOn: $model.settings.voiceEnabled)
                    Toggle("嗶聲", isOn: $model.settings.beepEnabled)
                    Button("試聽語音") { model.testVoice() }
                    Button("試聽嗶聲") { model.testBeep() }
                }

                // 舊系統沒有 Live Activity，不顯示這一段
                if LegacySupport.supportsLiveActivity {
                    Section {
                        Toggle("Live Activity（鎖定畫面／CarPlay）", isOn: $model.settings.liveActivityEnabled)
                        Toggle("重要時刻跳出提醒", isOn: $model.settings.liveActivityAlertsEnabled)
                            .disabled(!model.settings.liveActivityEnabled)
                        LabeledValue("目前狀態", value: model.liveActivityStatusText)
                    } header: {
                        Text("Live Activity")
                    } footer: {
                        Text("iOS 26 起，Live Activity 會出現在 CarPlay 儀表板（Dashboard）。CarPlay 上的位置和大小由系統決定；想看得更清楚，可以到 iPhone「設定 → 一般 → CarPlay → 選擇車輛 → 顯示」開啟 Smart Display Zoom。「重要時刻跳出提醒」會在接近照相點、超速、區間開始和歸零時提醒；不在 Dashboard 頁面時，CarPlay 會顯示成畫面底部的通知。提醒會有系統提示音，覺得和語音重疊可以關掉。從 App 切換器滑掉 App 後，卡片會在停止更新約 2 分鐘後顯示「已停止更新」；要完全移除，請在 App 設定的「巡航」按「停止巡航」，或在鎖定畫面滑掉卡片。")
                    }
                }

                Section {
                    LabeledValue("資料版本", value: model.database.version)
                    LabeledValue("照相點", value: "\(model.database.cameras.count) 處")
                    LabeledValue("區間測速", value: "\(model.database.sections.count) 段")
                    ForEach(model.database.sources, id: \.self) { source in
                        Text(source).font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(RoadLineStore.attribution).font(.footnote).foregroundStyle(.secondary)
                    Text(RouteHintStore.attribution).font(.footnote).foregroundStyle(.secondary)
                    Text(ExpresswayNetworkStore.attribution).font(.footnote).foregroundStyle(.secondary)
                    if let url = URL(string: "https://www.openstreetmap.org/copyright") {
                        Link("OSM 測速設備／公告定位道路：© OpenStreetMap 貢獻者（ODbL 1.0）", destination: url)
                            .font(.footnote)
                    }
                } header: {
                    Text("資料")
                } footer: {
                    Text("照相點資料僅供參考，請依現場標誌與速限行駛。門牌、燈桿及路口推定位置不是設備實測座標，詳細資訊會標示。官方定位資料依政府資料開放授權條款－第1版；臺北聲音照相清單依 CC0 1.0。OSM 補充設備、定位道路及融合衍生資料庫依 ODbL 分享；Build IPA 的 SpeedCam-data 附完整機讀資料、來源與建置程式。未知速限只提醒，不發超速警示。")
                }

                Section {
                    Button("恢復預設值", role: .destructive) { confirmReset = true }
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: mapLanguage) { newValue in
                MapLanguage.select(newValue)
                showRestartNotice = languagePending
            }
            .confirmationDialog("恢復提醒設定的預設值？", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("恢復預設值", role: .destructive) { model.resetSettings() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("提醒類型、提醒距離、超速警示、區間設定（含個別區間容許值）、聲音與 Live Activity 開關都會改回預設；車種、語言、自動巡航、我的照相點、地圖樣式、測速頁動畫、導航畫面樣式、常用地點、路線記錄與路線顏色、行車紀錄開關與檔案不變。")
            }
            .alert("要現在重新開啟 App 嗎？", isPresented: $showRestartNotice) {
                Button("立即重新開啟") { restartForLanguage() }
                Button("稍後", role: .cancel) {}
            } message: {
                Text("App 會回到主畫面並關閉，再點一次「測速地圖」圖示，地名、搜尋和導航就會改用「\(mapLanguage.displayName)」。")
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private var savedPlacesSummary: String {
        let places = model.savedPlaces
        if places.isEmpty { return "未設定" }
        return [places.home?.displayTitle, places.work?.displayTitle,
                places.favorites.isEmpty ? nil : "\(places.favorites.count) 個常用"]
            .compactMap { $0 }.joined(separator: "・")
    }

    private func restartForLanguage() {
        model.prepareForRelaunch()
        AppRelauncher.closeToHomeScreen()
    }
}

struct BannerStyleSettings: View {
    var selection: Binding<BannerCombineStyle>? = nil

    var body: some View {
        if let selection {
            Self.section(selection)
        } else {
            StoredSelection()
        }
    }

    // 僅正式畫面建立 AppStorage；截圖使用記憶體 Binding。
    private struct StoredSelection: View {
        @AppStorage(AppPreferences.bannerCombineStyleKey) private var style = BannerCombineStyle.defaultStyle
        var body: some View { BannerStyleSettings.section($style) }
    }

    private static func section(_ selection: Binding<BannerCombineStyle>) -> some View {
        Section {
            Picker("字卡樣式", selection: selection) {
                option("大字互換（A）", "照相點近了或超速時換成大字，導航縮成底下一行").tag(BannerCombineStyle.swap)
                option("右上小牌（B）", "導航維持原樣，照相放在右上角，超速時整張變紅").tag(BannerCombineStyle.badge)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("導航中遇到照相點")
        } footer: {
            Text("只改 App 內的字卡；語音、鎖定畫面和 CarPlay 不變。導航中進入區間測速時，一律顯示導航＋區間合併卡。")
        }
    }

    private static func option(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 底圖樣式（2026-12-07 使用者要求接近 Google 導航、凸顯道路）。立即生效，「恢復預設值」不動。
struct MapStyleSettings: View {
    var selection: Binding<MapBaseStyle>? = nil

    var body: some View {
        if let selection {
            Self.section(selection)
        } else {
            StoredSelection()
        }
    }

    // 僅正式畫面建立 AppStorage；截圖使用記憶體 Binding。
    private struct StoredSelection: View {
        @AppStorage(AppPreferences.mapBaseStyleKey) private var style = MapBaseStyle.defaultStyle
        var body: some View { MapStyleSettings.section($style) }
    }

    private static func section(_ selection: Binding<MapBaseStyle>) -> some View {
        Section {
            Picker("地圖樣式", selection: selection) {
                ForEach(MapBaseStyle.allCases) { style in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(style.title)
                        Text(style.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .tag(style)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("地圖樣式")
        } footer: {
            Text("前三種只留加油站、停車場和充電站，讓道路比較清楚。導航走過的路段一律顯示灰色。道路顏色和建物由 Apple 決定，App 無法修改。")
        }
    }
}

/// 測速頁背景動畫（2026-12-16 使用者三種都要、預設路面標線）。立即生效，「恢復預設值」不動。
struct SpeedMotionSettings: View {
    var selection: Binding<SpeedMotionStyle>? = nil

    var body: some View {
        if let selection {
            Self.section(selection)
        } else {
            StoredSelection()
        }
    }

    // 僅正式畫面建立 AppStorage；截圖使用記憶體 Binding。
    private struct StoredSelection: View {
        @AppStorage(AppPreferences.speedMotionStyleKey) private var style = SpeedMotionStyle.defaultStyle
        var body: some View { SpeedMotionSettings.section($style) }
    }

    private static func section(_ selection: Binding<SpeedMotionStyle>) -> some View {
        Section {
            Picker("測速頁動畫", selection: selection) {
                ForEach(SpeedMotionStyle.allCases) { style in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(style.title)
                        Text(style.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .tag(style)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("測速頁動畫")
        } footer: {
            Text("開得越快，動畫流得越快，停車就停住。超速時會淡出，只留提醒。動畫比較耗電；低耗電模式、手機過熱，或 iPhone 開啟「減少動態效果」時不會播放。")
        }
    }
}

private struct AlertDistanceSettings: View {
    @Binding var settings: AlertSettings

    var body: some View {
        Section {
            stepper("一般道路・預告", value: $settings.generalPreDistance, range: settings.generalPreRange)
            stepper("一般道路・近距", value: $settings.generalNearDistance, range: settings.generalNearRange)
            stepper("快速道路・預告", value: $settings.fastPreDistance, range: settings.fastPreRange)
            stepper("快速道路・近距", value: $settings.fastNearDistance, range: settings.fastNearRange)
        } header: {
            Text("提醒距離")
        } footer: {
            Text("照相點速限 \(settings.fastRoadSpeedLimit) 以上視為快速道路或高速公路。法規規定警告標誌設在照相點前：一般道路 100～300 公尺、快速道路與高速公路 300～1,000 公尺。近距一定比預告近至少 50 公尺，調不動時先調另一個。")
        }
    }

    private func stepper(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        Stepper(value: value, in: range, step: 50) {
            LabeledValue(title, value: "\(Int(value.wrappedValue)) m")
        }
    }
}

private struct OverspeedWarningSettings: View {
    @Binding var settings: AlertSettings
    @Environment(\.sizeCategory) private var textSize

    var body: some View {
        Section {
            Stepper(value: $settings.overspeedToleranceKmh, in: 0...20, step: 1) {
                LabeledValue("超速容許值", value: "+\(Int(settings.overspeedToleranceKmh)) km/h")
            }
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if textSize.isAccessibilityCategory {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("嗶聲間隔")
                            Text(settings.overspeedBeepIntervalText).monospacedDigit()
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("嗶聲間隔")
                            Spacer(minLength: 0)
                            Text(settings.overspeedBeepIntervalText).monospacedDigit()
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
                Slider(value: $settings.overspeedBeepInterval,
                    in: AlertSettings.overspeedBeepIntervalRange, step: 0.5) {
                    Text("嗶聲間隔")
                }
                .frame(minHeight: 44)
                .accessibilityLabel("固定照相超速嗶聲間隔")
                .accessibilityValue(settings.overspeedBeepIntervalText)
                HStack {
                    Text("0.5 秒")
                    Spacer()
                    Text("10 秒")
                }
                .font(.caption)
                .accessibilityHidden(true)
            }
        } header: {
            Text("超速警示")
        } footer: {
            Text("接近照相點時，車速超過「速限＋容許值」會依此間隔嗶聲，直到降速或通過。可調 0.5～10 秒、每 0.5 秒一格，預設 5 秒；區間超速嗶聲仍為 15 秒。間隔 1.5 秒以上只在嗶聲時壓低音樂；更短時超速期間會持續壓低。")
        }
    }
}

struct BeepSettingsGalleryView: View {
    @State private var settings: AlertSettings
    private let scenario: String
    private let valid: Bool

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        if let i = arguments.firstIndex(of: "-galleryBeepInterval"), i + 1 < arguments.count {
            scenario = arguments[i + 1]
        } else {
            scenario = ""
        }
        let value = ["min": 0.5, "default": AlertSettings.defaultOverspeedBeepInterval, "max": 10.0][scenario]
        valid = value != nil || scenario == "distances"
        var sample = AlertSettings()
        if let value { sample.overspeedBeepInterval = value }
        // 一般道路的近距已經調到最遠：「近距＋」「預告−」都按不動
        if scenario == "distances" { sample.generalNearDistance = sample.generalNearRange.upperBound }
        _settings = State(initialValue: sample)
    }

    var body: some View {
        AdaptiveNavigationStack {
            Form {
                if scenario == "distances" {
                    AlertDistanceSettings(settings: $settings)
                } else if valid {
                    OverspeedWarningSettings(settings: $settings)
                } else {
                    Text("無效的嗶聲設定 gallery 情境：\(scenario)")
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
        }
        .frame(maxWidth: 375)
        .frame(maxWidth: .infinity)
    }
}

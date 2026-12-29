# 測速地圖（Taiwan SpeedCam）

以地圖為主的台灣測速照相提醒 App（iPhone），汽車與機車都能用。
CarPlay 先用 iOS 26 的 Live Activity 顯示大字提醒；之後申請 CarPlay 導航權限後，再做 CarPlay 上的地圖。

> ⚠️ 照相點資料僅供參考，請依現場標誌與速限行駛。

## 系統需求

| iOS | 差別 |
|---|---|
| 26 以上 | 全部功能，包括 CarPlay 儀表板上的 Live Activity |
| 17～25 | 沒有 CarPlay 儀表板的 Live Activity |
| 15、16 | 只適合用舊手機測 App 內的功能：地圖和定位是另一套做法；iOS 16.2 以前沒有 Live Activity；iOS 15 不能要求 Apple 避開高速或收費，機車路線和新手機不一樣 |

## 功能（Phase 1）

| 功能 | 說明 |
|---|---|
| 地圖主畫面 | Apple 地圖（MapKit），跟著位置與行進方向移動，標出測速照相點與取締方向 |
| 巡航模式 | 不設目的地，只做測速提醒 |
| 導航模式 | 搜尋目的地 → 規劃路線 → 逐向語音導航（500 m、200 m、轉彎點，車速快時多一次 1 km），偏離路線自動重新規劃；能唯一辨識接續的具名非國道主線時，畫面／語音把「上高速公路」改成「上水源快速道路」等實際路名，國道及未知不改 |
| 車種模式 | 汽車／紅黃牌機車（避開國道和收費道路，國道3甲除外，可走快速道路和市區高架）／白牌機車（只走平面道路）。機車路線仍是用汽車的路網規劃，不知道哪些路段禁行機車 |
| 兩段提醒 | 測速照相、闖紅燈及明列「闖紅燈」的科技執法：一般道路預告 300 m、近距 100 m；速限 ≥ 80 為 600／200 m（皆可調整）。已預告後只念距離，有測速功能且仍超速才加「超速」；首次近距仍完整播報 |
| 超速警示 | 接近有測速功能且有一般速限的照相點時超速，預設每 5 秒嗶一聲（可調 0.5～10 秒），直到降速或通過；間隔 ≥1.5 秒只在嗶聲時壓低音樂，更短時持續壓低；不因闖紅燈新增近距而增加超速功能 |
| 移動式熱點 | 「常見移動測速」，明示公告熱點、非即時執法；只預告一次，不做近距提醒或超速嗶聲 |
| 科技／聲音照相 | 科技執法顯示取締項目；有速限且明列測速功能才嗶聲。非測速科技自 2026-11-16 起僅明列「闖紅燈」者加近距（含「闖紅燈及路口淨空」，不由「紅燈右轉」推定）；其他非測速科技與聲音照相只預告一次，純停車科技仍不提醒。三種類型可在設定各自關閉，預設開啟 |
| 方向判斷 | 只提醒取締你這個行車方向的照相點 |
| 區間測速 | 接近起點時預告；顯示倒數、均速、建議車速上限；每分鐘報一次，最後 30 秒、10 秒再各報一次，歸零時提醒；區間超速嗶聲每 15 秒、語音 30 秒內不重複，歸零後停止區間超速提醒（固定照相仍依設定、預設 5 秒）；可靠沿路反向／退回起點會中止，之後可重新進入；隧道裡沒有定位時依時間繼續倒數，固定照相也依時間提醒 |
| Live Activity | 鎖定畫面、動態島，以及 **CarPlay 儀表板**（自訂大字版面） |
| 背景執行 | 螢幕關閉或切到其他 App 仍會提醒；播報時其他音樂自動調小聲 |

## 安裝到 iPhone（不需要 Mac、免費）

請看 **[docs/SETUP.md](docs/SETUP.md)**：申請專用 Apple ID → 在 Windows 用 winget 安裝 iTunes（非 Microsoft Store 版，不需要 iCloud）與 iloader → 用 iloader 把 SideStore 裝到 iPhone → 從 GitHub Actions 下載 IPA → 用 SideStore 安裝。之後每 7 天在 iPhone 上自己續簽，不需要電腦。

## 專案結構

```
project.yml                 XcodeGen 設定（CI 會用它產生 Xcode 專案）
SpeedCam/                   iPhone App
  App/                      App 進入點、中心狀態（AppModel）、設定頁
  Map/                      地圖主畫面、提醒橫幅、操作列
  Navigation/               目的地搜尋、路線規劃、導航
  Location/                 定位（CLLocationUpdate + 背景執行）
  Alerts/                   語音與提示音
  LiveActivity/             Live Activity 控制、預覽頁
  Data/                     內建資料讀取、展示資料
  Resources/                cameras.json（測速資料）、圖示
SpeedCamWidgets/            Widget Extension（Live Activity 畫面）
Shared/                     App 與 Widget 共用的 Live Activity 資料模型與畫面
Packages/SpeedCamCore/      核心邏輯（純 Swift，可在 Linux 測試）
  GeoMath / SpatialIndex    地理計算、空間索引
  CameraAlertEngine         兩段提醒、超速、方向判斷、冷卻
  TurnBackDetector          通過後又往回開的判斷
  SectionSpeedTracker       區間測速倒數與語音時點
  RouteProgress             逐向導航進度、偏離路線偵測
  AnnouncementFormatter     中文語音文字
data-pipeline/              Python：下載政府開放資料 → cameras.json
.github/workflows/          CI、建置 IPA、每週更新資料
```

## 開發流程

沒有 Mac 也能開發：程式推到 GitHub 後，GitHub Actions 的雲端 Mac 會自動編譯。

| Workflow | 何時執行 | 做什麼 |
|---|---|---|
| **CI** | 每次 push | 核心邏輯測試（Swift）、資料處理測試（Python）、iOS 模擬器建置與截圖（Artifacts → `screenshots`） |
| **Build IPA** | 手動 | 下載最新測速資料 → 編譯未簽署的 IPA，給 SideStore／AltStore 側載（`SpeedCam-ipa`）；另提供 ODbL 融合資料庫及來源／程式（`SpeedCam-data`） |
| **Refresh camera data** | 每週一 | 下載政府開放資料，有變動就開 PR |
| **iOS 15 實際執行** | 手動 | 在 iPhone 7、iOS 15.5 模擬器上開啟 App，確認裝得上、開得起來、沒有閃退 |

本機測試：

```bash
# 核心邏輯（需要 Swift 5.9 以上，或用 Docker）
swift test --package-path Packages/SpeedCamCore

# 資料處理
pip install -r data-pipeline/requirements-dev.txt && python3 -m pytest -q data-pipeline
```

目前 Swift **217** 項、Python **372** 項，第二階段 D 本機全通過，均 0 跳過。本機 Windows 既有 Docker 入口為 `python -I -X utf8 build\swift_test.py`；
須同時唯讀掛載 `SpeedCam\Resources` 到 `/SpeedCam/Resources`，才能執行全部真實道路測試，不能把跳過當成通過。
11/08 的 macOS replay log 另以 `python -I -X utf8 scripts\ci\check-replay-1108.py build\replay-1108-r6.log` 驗收；
使用 `scripts/ci/route-replay-1108.json` 的完整 29 案。第二階段 D 的檢查器仍接受既有 r6；不是重新用新資料跑 MapKit。
舊 `replay-1108-fixed.log` 有誤中止，不能當成通過。檢查器的人工測試資料不代表真 MapKit 或實機已通過。

## 資料

- 照相點：內政部警政署「測速執法設置點」（政府資料開放平臺，資料集 7320），依[政府資料開放授權條款－第1版](https://data.gov.tw/license)使用。
- 地方官方補充：新竹含超速科技 178144、新北科技 164507，以及臺北、新北、臺中、嘉市、彰化、雲林、澎湖、南投、金門等已逐欄檢查的固定／科技來源；保留原始取締項目與條件，不把有速限欄的非測速設備當測速。完整來源、版本例外與去重後貢獻見 [資料流程說明](data-pipeline/README.md)。
- OSM：分六區查詢 `highway=speed_camera` 及 enforcement 關聯，和官方作 100 m＋行向比對。© OpenStreetMap 貢獻者，依 [ODbL 1.0](https://www.openstreetmap.org/copyright)使用；融合衍生資料庫與重建來源一起分享，政府原始資料仍保留各自授權。未知方向沿用前方判斷；未知／條件速限只提醒、不發超速警示。
- 國道同名照相點的座標優先採國道警方資料集 **13940**；按國道編號與道路線形稽核，來源衝突／錯位印在建置報告，不直接刪點。
- 區間測速：從開放資料「設置地點」的文字自動產生（例如「台9線68k+600m至56k+600m」），用公路局「省道里程坐標」（資料集 7040）換算座標；另外有人工維護的 `data-pipeline/manual/sections.csv`（北宜公路）。詳見 [data-pipeline/README.md](data-pipeline/README.md)。
- 新北方向別門架與長度採 **126156**，補新店環河路 IKEA／白馬寺及新莊壽山路，校正北宜前三段；第 4 段不在此來源，仍用原里程牌端點。兩方向各自貼齊並快取；中仁相機明確關聯既有區間。沒有可驗證雙端的其他相機維持單點提醒，報告列出全部清單。
- 新增來源失聯、格式異常或筆數縮減時，明確警告並改用隨 repo 保存的官方快照；連快照也失效就明列未套用該來源，保留原主來源／人工資料，不讓新增來源拖垮整體建置，也不靜默少資料。
- 你也可以在 `data-pipeline/manual/cameras_extra.csv` 補充照相點。

**第二階段 D 的本機資料結果（2026-11-12）**：由 1,901 筆主來源＋1 筆既有人工點增至 **2,656 筆**，
地方來源淨增 302、OSM 淨增 452，共 **754 筆提醒點**，不是 754 支經現場證實的新設備。
OSM 候選中 55 筆同時有可核車行向及速限；設備面向不一律反轉當車行向，只採可驗證 from→to，其餘沿用未知行向規則。
至善路一段、國安局前、銀河社區的回報位置都沒有找到對應 OSM 設備，銀河仍沿用人工點及既有速限 40。
新北移動公告實讀 717 列（607 個唯一地區／地點），本機僅 1 點能用既有官方路口定位，且與固定測速重疊，因此淨增 **0**。
高雄 95 有效移動路段及彰化／臺南共 333 列聲音照相都沒有可靠點座標；新竹移動表授權未核，均未發布位置。
本機 7040 下載失敗，區間只有 19 段，**不是完整資料建置**；完整 macOS 建置、新版 iOS App／Widget、6 張新類型 gallery 截圖與新資料 MapKit replay 均未執行。
本輪只在 `copilot/test2-1108` 本機提交，沒有 push、觸發 workflow 或更新 IPA。調查原稿見 [資料來源調查](docs/data_sources_survey.md)，不是所有建議都已採用。

## 路線圖

- **Phase 2**：加入 Apple Developer Program（US$99／年）→ TestFlight → 申請 CarPlay 導航權限 → CarPlay 上的地圖與全螢幕提醒。
- **Phase 3**：重機停車模式（TDX 停車資料＋重機可停／費率的人工整理與使用者回報）。

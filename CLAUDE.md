# CLAUDE.md：專案說明

先讀本檔／`docs\SETUP.md`，重要變更同步更新；歷史原文見 [HISTORY.md](docs/HISTORY.md)，非現行指示。

## 跟使用者溝通

- **對使用者全用繁體中文（台灣用語）**，文件／commit亦同；程式碼／指令／檔名不改。
- 使用者會寫程式但不熟 iOS，只有 Windows、iPhone，沒有 Mac；iOS 編譯、測試、截圖靠 GitHub Actions 的 macOS runner，不要求本機 Xcode。
- 先用免費 Apple ID、iloader＋SideStore 側載。說明寫實際按鈕／指令；不確定的畫面寫「依畫面指示」，不要編造。

## 專案是什麼

台灣測速照相提醒 iPhone App，**主畫面是地圖**，汽／機車皆可。Phase 1 地圖、巡航、MapKit 逐向導航、測速／區間已完成，待實機驗收。
Phase 2 才付 US$99／年入 Apple Developer Program、TestFlight、申請 CarPlay **導航** entitlement／地圖；Phase 3 重機停車（TDX＋人工／回報），均未開始。
CarPlay 畫地圖須逐向導航、一App一類。iOS26 Live Activity免 entitlement，位置由系統定；240×78／240×100／170×78 pt，用 `.supplementalActivityFamilies([.small])`／`@Environment(\.activityFamily)` 做大字。

## 已確認的規格（改之前先問使用者）

- **兩段提醒**：每段一次；一般預告 300 m／近距 100 m，照相點速限 ≥80 時為 600 m／200 m。依法規設置距離，不用使用者認為太遠的 1,000 m。設定頁兩段互相限制，近距至少比預告近 50 m；舊存值顛倒時較遠的當預告、較近的當近距，最早提醒距離不變（2026-12-23）。
- **迴轉後重新提醒（2026-12-23 使用者同意）**：通過冷卻仍是 1 km／10 分；雙向或方向不明的照相點由 Core `TurnBackDetector` 判斷往回開就提早解除：沿自己的軌跡反向走 30 m（橫向 25 m 內）、隔分隔島走 120 m（60 m 內），或沿通過時行向的直線反向走 60 m（40 m 內，繞路口回來）。不可只看車頭相反：北宜 31.7K／32.2K 的路自己會轉 180°。
  全台真實道路試算：一路往前開 2,147 趟誤報 1 次（只看車頭 16 次）；過點 120 m 才迴轉約 95% 重新提醒，對向車道隔 40 m 要過 250 m 才有 93%；山路假想點誤報約 3.5%。有取締方向的點不適用，照舊冷卻。
- **近距語音**：已預告且同目標當下超速念「100公尺，超速」，未超速只念「100公尺」；高速用實際設定的「200公尺」，太近念實距。讀目前狀態，不依賴同秒開始事件；合句不另播超速。首次已在近距內仍保留完整句與既有超速語音，此分支待使用者決定。
- **超速警示**：接近照相點預設每5秒嗶一次；滑桿0.5～10秒、每0.5一格，標題即時「每 N 秒」。App間隔≥1.5秒以0.18秒逐聲對準音訊時鐘，只在嗶時duck；<1.5秒用單一WAV循環持續duck，不另播相機Core嗶聲。降速／通過／隱藏修改／停巡航立即停，可靠定位失聯2.5秒停、不用隧道舊車速嗶；近距／超速語音優先、不補嗶。舊存值缺修訂欄位且為3→5，其餘夾0.5～10、非有限值回5；一般容許值預設0。區間15／30秒、失聯10秒超速顯示及Live Activity不變；背景音訊／CarPlay與逐聲duck實際聽感仍待實機。
- **語音音量（2026-12-07）**：使用者媒體音量0、靜音模式時啟動語音仍很大聲。類別維持 `.playback`（靜音模式照常提醒）；mode 只有輸出含 `carAudio` 才用 `.voicePrompt`，其餘 `.default` 跟媒體音量（voicePrompt獨立音量為推測、待實機）。
- **多來源與新提醒類型（第二階段 D，第 13 項已核准）**：接受官方與 OSM，不碰商業私庫；使用者回報先不做。
  - `mobile`＝「常見移動測速」，橫幅補「公告熱點・非即時執法」；`noise`＝「聲音照相」；`tech`＝「路口科技執法」，保留取締項目與適用條件。
  - 熱點、聲音與其他非測速只預告一次，沒有近距／超速嗶聲。科技明列「超速／測速」走兩段；僅可靠一般速限可嗶，未知／條件速限只提醒；原測速距離、預設5秒嗶聲及區間規格不變。
  - **闖紅燈近距（2026-11-16）**：`redLight`／項目明列闖紅燈的 `tech` 共用原兩段距離／語音／合句／隧道 `tick`；未知速限依當下車速選門檻。已預告只念距離，首次近距完整念類型；**科技執法語音只念「科技執法」（有標示時前加高架／平面），不念取締項目（2026-11-22）**，項目留手機／詳情；手機、Live Activity及300 m內 `navHint` 優先不變。
    共用 `enforcementItemList`，切分後含完整「闖紅燈」即算，含「闖紅燈及路口淨空」／括號內；不推定紅燈右轉／越線／泛稱號誌，不看地址／條件。純停車不報，混合闖紅燈兩段；`mobile`／`noise`不隨文字升級。
    兩段非測速；超速判斷／語音／嗶聲仍只由 `enforcesSpeed` 控制，語意不變；純闖紅燈不新增超速，`redLightSpeed`／測速科技不變。
  - 里程熱點「往某地」僅依**同條省道官方行政區里程證據**選增加／減少方向，再取當地 ±50 m 里程牌方位；新北門牌／燈桿分向車道可依 H7 的 OSM 地物位置＋單行方向唯一核對（H10，2026-11-17 同意）。缺證據保留軸向、不猜地名；方向證據衝突不發布單向、列報告。「雙向」沿道路，缺軸向不發布。
  - 熱點在區間內外皆可單次預告，沒有距折線 100 m 消音或倒數禁報；區間預告／倒數／相機 300 m 覆蓋不變。App／RouteProbe 正常定位、隧道 `tick` 的相機 API 均已移除 `sectionActive`。
  - 不同熱點不設語音間隔；`mobileHotspotVoiceDistance`、累計行駛／消音狀態完整移除，非設為 0。忽略舊設定該欄、保留其他偏好；同相機通過冷卻不變。
  - 已追蹤熱點在 30 m 內仍驗 45° 單向／軸向，只放寬「是否在前方」；最後定位距熱點 30 m 內的 `tick` 也須判向。未知方向備案、其他類型、冷卻與隧道公式不變，不依地址／案例名消音。
  - 同秒「近距／超速 > 區間 > 熱點預告 > 導航」；含熱點先處理區間再排熱點，定位／隧道同入口。Core管排序／跨批插播，低優先urgent不得打斷近距／超速，同級原規則；其他相機／緊急插播不變，不另建佇列／補播。插播先等舊語音停下來再送新的（`SpeechHold`，最多等 1 秒），同批後面的排在後面、不互相換掉；切斷過的語音引擎不再用、換新的才念：iOS 26 模擬器實測切斷後馬上送同一個引擎，剛開 App 時 5／5 次晚約 6 秒，也曾整句卡住、下一句不見。還有沒念完的語音時，關音訊前隔 0.3 秒再確認一次：兩句之間引擎會短暫回報沒在念（2026-12-23）。
  - 科技取締**全是停車**才不成核心目標，仍保留地圖／原始詳情；混合項目仍提醒，語音／橫幅／Live Activity 穩定排序「非停車在前、停車在後」。未知項目、「停車再開」「不停讓行人」不算純停車。
  - 「移動式熱點」「科技執法（非測速）」「聲音照相」各預設開啟（`mobileHotspotsEnabled`、`nonSpeedTechEnabled`、`noiseCamerasEnabled`）；含測速科技不受非測速開關影響。關閉移除該類地圖／核心目標，不重設其他測速／區間。
  - 三類接近用黃、望遠鏡／錄影／喇叭，無可靠測速門檻不畫速限牌；移動熱點不推定速限（2026-11-22 使用者：OSM 僅約26%對得到數字，拿新北官方測速比對約19%不符；斗六公告值仍只留 conditions）。手機列完整項目；Live Activity 放不下先縮第一項「取締：闖紅燈等」，再只留類型；超速／近距導航優先不變。
- **方向判斷**：只報自己行車方向；雙向相機有南北／東西軸向，沿路兩向提醒，橫向不報。資料寫「南北向／東西向」是軸向雙向，不是單向。
- **自行新增／修改／隱藏照相點（2026-11-17）**：選點卡次要新增固定測速／闖紅燈；八方位／四軸雙向／未知正前方30°，近點可靠行向可存實角。H13巡航／導航可靠定位時，回中心上方相機加號一鍵記目前固定點、最後≥8km/h可靠行向、速限nil；背景補路名。8秒確認卡可選40／50／60／70／其他或復原，不停跟隨、不蓋橫幅；卡消失及至少3秒才能再按，本次開啟快速新增點50m內重顯、不重複存。立即套通過冷卻，補速限／地址不清冷卻；未知速限兩段但不嗶，詳情／管理顯「速限未設・只提醒不嗶」。預覽／卡片／表單不顯按鈕，原導航禁選點不變。詳情修改／隱藏／復原，自增可改類型／確認刪除，section不可動。`userCameraEdits.v1.json`本機原子存檔、只有解碼／驗證失敗才改名警告，讀不到（資料保護等）停編輯不改名；Core增量套用，不重設其他相機／區間狀態。設定管理與分享CSV＋核對JSON，不上傳／匯入；CSV斜向退未知軸、空速限仍未知，精確值留JSON，完整規格／操作見SETUP。
- **區間預告**：接近起點一次；速限 ≥80 用 600 m，其他 300 m。語音「前方300公尺，進入區間測速，速限70」；橫幅／Live Activity 用 `SectionApproach.asCameraTarget`。須從起點後方順向接近（`isHeadingToStart`），反向／橫向不報；分不出平行平面道路。
- **進入區間的判定**：`SectionSpeedTracker` 通過起點 60 m 範圍開始；GPS 跳過或匝道併入可在區間前 300 m late-entry，以車速回推時間，超過起點 300 m 才上路不算。arming 後仍須順向沿路跨起點；起點前迴轉、橫離、停等漂移不算。
  **起終點越線（2026-12-01 使用者同意）**：連續可靠定位（間隔 <2.5 秒、兩筆精度 ≤50 m）時，起點與終點都用前後定位內插越線時間；終點順向越過門架線（出口方向取路形末 40 m）、已走 ≥ 公告／路形較短者 60% 即在越線後第一筆完成。不符時沿用最近定位起算、離門架 20 m／超程 150 m／失聯補完成備案。
- **區間中迴轉**：須精度≤30 m、連續可靠定位、行向逆局部道路且持續後退5秒／60 m；或退起點前>60 m持續3秒。發 `.aborted`、清超速、不套五分鐘完成冷卻；須實過起點重入、禁段內late-entry，離開該段路形 200 m 後恢復平常判斷（2026-12-23）。無可靠路形只判退起點，不憑跳點／失聯／髮夾彎方位差中止。
  最近投影後驗連續性；正向候選／投影失配／失聯均清反向證據，段內須重新有正向證據才累積，起點延伸線仍可重確認；5秒／60 m、3秒／60 m及精度不變。中途離開距離保護取公告／路形長度較大值、留600／1,000 m餘量，不改倒數／公告長度。fixture保留79段（71 path／8直線）及北宜4回程，插值非完整實車GPS。
- **隧道裡沒有定位**：每秒呼叫 `SectionSpeedTracker.tick`／`CameraAlertEngine.tick`，超過 2.5 秒沒定位依最後車速／時間延續區間預告、進入、倒數及相機預告／近距；定位恢復接回。
  - 區間保留「預告距離＋200 m」的有向候選但不提前顯示／發聲，失聯進 300／600 m 才預告、再推算進入；沿用 8 km/h 門檻／方向，不套固定相機 20 km/h。
  - 失聯預告／進入須最後行向射線在既有道路寬容＋門架半徑內經起點，避免國5誤入北宜。可靠定位恢復時，前後線段順向跨終點門架才補完成並回推均速時間，不靠 `tick` 宣告通過、不改迴轉門檻。
  - 精度誤差 >100 m 或無車速的 `VehicleFix.isReliable` 不可靠定位不交兩核心，也不推進導航（保留上次進度、不判偏離），當作無定位；畫面車速沿用最後可靠值。
  - 固定相機用「最後定位直線距離－行駛距離」，不推算位置；雪山隧道偏離直線 600 m，彎道可能提早報。地址寫隧道（原資料含區間 54 支）最遠 15 km、非對向即可；其他只算 1.5 km 內／前方 30°，避免宜3等平行道路／捷運地下誤報。最後車速 <20 km/h 不推算。
  - 通過等定位恢復；舊車速不嗶，超過 10 秒結束超速狀態。
- **區間照相機**：已知區間路線300 m內由 `CameraAlertEngine.isCoveredBySection` 排固定提醒，交預告／倒數；中仁已核點以 `sectionGroupID=zhongren-tunnel` 關聯，不放寬全域半徑。未對應仍一般提醒、報告列全單；區間相機找500 m內區間套個別容許值。
- **區間測速倒數**：顯示到終點尚需秒數；每分鐘語音、最後 30／10 秒各一次、歸零提醒；最短時間另加 3% 安全餘裕。
- **區間容許值**：預設 +10（北宜 40→50），0～+20、每 5 一格；「個別區間設定」可多選，同段雙向共用 `SpeedSection.groupID`（去 `-f`／`-r`）。倒數、區間超速及區間相機前嗶聲同門檻。
  **A06 重算**：途中改容許值／安全餘裕，立即依原起始時間重算；下次核心輸出的倒數、建議時速、門檻、歸零狀態一致，不重設超速冷卻。最短時間變長可恢復倒數並再歸零一次；提高容許值只縮短時間，不反轉公式。
- **區間超速節流**：`sectionOverspeedBeepInterval` 預設 15 秒、`sectionOverspeedVoiceInterval` 預設 30 秒，49／51 km/h 抖動不重設冷卻。歸零清區間超速、不再發區間語音／嗶聲；App／Live Activity 共用 `SectionStatus.isOverspeed`。固定相機預設5秒、可調0.5～10秒，不受歸零影響；容許值／3% 不變，歸零非准許超過道路速限。不新增區間設定頁控制項。
- **區間建議時速**：剩餘距離÷剩餘最短秒數（速限＋容許值、含安全餘裕），上限速限＋容許值、無條件捨去。剩公告長度 5%（100～500 m）內不低於前一個建議：GPS 累計距離實測多 0.8～4.9%，照算會掉到 0（2026-12-23）；改容許值就重算。手機橫幅大字、超過變橘，每分鐘倒數一起念；Live Activity「建議≤N・均速 M」，170 pt 放不下用「≤N・均 M」；`sectionRemainingMeters`（取 100 m）：240×100 第三行「剩 X km」，兩行尺寸放得下才併入第二行（2026-11-22 使用者：CarPlay 區間資訊太少）。
- **北宜公路（台9線）**：4 段雙向、表定 40；19–23.1K、26.2–32.2K、33.3–37.2K、56.6–68.6K。前三段用 126156 方向別官方門架／公告長度，保留 `beiyi-N-f/r`／`groupID`／容許值；第 4 段不在該來源，留里程牌端點並列缺口。接路形前裁掉門架外點，不可往回接線造成反向。
  2026-12-01 Mapillary 街景（往台北序列）：26.2K、32.2K、33.3K 測速桿與座標約 20 m 內相符；19K／23.1K／37.2K 未辨識出設備；第 4 段雨霧、間隔大無法核對，仍待實測。證據 `build\stage-gates\gates-report.md`（未進 repo）。
- **車種**：汽車／紅黃牌／白牌（`VehicleMode`），舊 `motorcycle` 對應白牌不變，規則在 `RouteRules`。
  - 請求／路線綁車種世代，預覽切換取消重算、完成前禁開始／舊倒數，說明用實際車種；導航切換重規劃，舊結果不得覆新。
  - 紅黃牌避國道／收費，可走快速／高架；先只避收費取多線，排收費／國道，全不符才退避高速。不可直接 `highwayPreference = .avoid`（會擋快速／高架）；免費國2／4／6／8／10用線形排除。
  - 白牌只走平面，避高速／收費，再排 `data-pipeline/manual/white_plate_restricted.csv`（含新生高架、洲美）。
  - `RoadMatcher`／`Resources/road_lines.json`（OSM）：連續≥800 m且距離中位數≤10 m；平行縣道191／國5僅30 m內不夠。無法分層，僅Apple標高速才比國道；線形載入失敗紅黃牌退平面。
  - 無合規路線選問題最少者，預覽／重規劃提醒。用汽車路網，無完整禁行機車資訊，設定須說明。
- **舊手機支援**：App 最低 iOS 15（iPhone 7／15.8.8）；iOS 17 以上原流程，替代集中 `LegacySupport`：`LegacyMapView`／MKMapView、CLLocationManager。16.2 前無 Live Activity 且隱藏設定；18 前開搜尋不自動鍵盤。
  iOS 15 無 `highwayPreference`／`tollPreference`／`hasHighways`／`hasTolls`，視為有高速、一定比國道，白牌一定提醒，仍可能走快速／高架，設定說明；機車路線用 iOS 16 以上判斷。Widget 維持 26，舊機安裝但不載入（15.5 模擬器已證實）。
- **Live Activity**：使用者要求大字，不做成神盾的小字版面。
- **導航＋區間合併字卡（2026-11-23 使用者看概念圖選定）**：導航中有區間一律合成一張（`NavigationSectionBanner`，與方案 A／B 無關；內部 `stacked` 仍疊放）：上半導航照舊含目的地，下半區間、中間無空隙，均速移到倒數下方、建議時速整條在最下面；資訊和字級不變。單獨的區間卡排列不變。
- **區間橫幅只放三行**：「區間倒數 N 秒」（秒數最大，不加「還要／才能到終點」）；建議時速（超過變橘、改「請放慢：建議 N 以下」）；「均速 M・剩 Xkm」。不顯示名稱（原資料 27～32 字）或「以 N 計算」。
- **其他畫面也要精簡**：不顯「巡航中」，只車速及「km/h・汽車」；Live Activity 超速小字只「超速！」。鎖定巡航右側不重複車速；動態島展開左上只速限／圖示、右上車速、下方大／小字，巡航隱藏右上車速。`Camera.shortAddress`：18 字內原文，過長移括號、多段取首段；詳情留完整地址。
- **主畫面橫幅不透明**：用 `BannerStyle`，地圖路名不得透出；深色底白字對比 ≥4.5:1，小字不用 `.secondary`。
- **同屏橫幅比例（第二階段 B；2026-11-20 使用者實測後縮小）**：照相／導航／區間共用 64 pt 圖示欄、38 pt 主數字（同行「超速！」26、「區間倒數／秒」20，整句「重新規劃中／可依速限行駛」28）、46 pt 主行槽；**不設最小高、依內容決定高度**（原 176 pt 底部空白擋地圖），頂端對齊；長字可撐高不可鎖死，區間仍三行。375／390 pt 與放大文字須 CI 看圖。
- **導航＋照相合併字卡（2026-11-27 使用者：A／B 改成設定）**：導航中有照相、沒有區間時，依設定「導航中遇到照相點」（`AppPreferences.bannerCombineStyleKey`，`@AppStorage`，預設 A `swap`）合併，即時生效、恢復預設值不動；`-bannerCombine` 只暫時覆寫、不儲存，`stacked` 不出現在設定。不再分 `copilot/banner-merge-b` 打包。
  A：一張卡，主從由 Core `NavigationCameraLead` 決定（超速＞重新規劃中＞轉彎點100 m內＞照相近距＞平常導航），另一個縮成底部 40 pt 圖示＋26 pt 距離細條，不放地址／目的地。B：照相小牌（40 pt 速限或類型圖示＋距離，第二行「超速！」優先、否則高架／平面）放在導航大字同一行右側、高 ≤46 pt，**卡片高度與純導航相同、保留目的地行（2026-11-22 使用者：不可撐高）**；超速整張變紅。無導航的區間與照相、語音、Live Activity／CarPlay 均不變；導航＋區間見下方合併字卡。
- **導航文字縮短**：CarPlay／鎖屏／手機用 `ManeuverText.short`「動作＋路名」（如「靠右 上五股楊梅高架」「下交流道 95A出口」），語音保留 Apple 完整句。區間／相機模式轉彎點 300 m 內以 `SpeedCamActivityState.navHint` 顯示下一步，超速優先。
- **「上高速公路」校正**：Core `RoadInstructionResolver` 只在動作點後路形唯一對上 `road_lines.json` 具名非國道主線時，畫面／完整語音一起改「上＋路名」（如「左轉上水源快速道路，朝(永和)、景美前進」／「左轉 上水源快速道路」）；國道、平行／橫跨、入口短、未知／多名歧義均保留 Apple，不猜。
- **人工導航補充提示**：`RouteHintMatcher` 限導航折線依序過提示／確認點且進入行向相符；反向／別支／平行／繞回歧義／未導航不報。5筆6標記：建國下高架、師大地下道、水源南出＋秀朗橋分岔、環河地下道、回程上水源；水源兩點37 m合句「下匝道 不上秀朗橋」，語音靠右往環河路。
  共用提前距離／優先／門檻不重播，起點不在開始導航重念；`RouteProgress.maneuverText` 留短句、手機／Live Activity共用，300 m `navHint`／超速優先不變。僅40 m內且符 `replace_text` 才取代已核Apple原文，其餘步驟／位置不動；載入失敗警告＋log、暫用Apple。
  編輯 `data-pipeline\manual\route_hints.csv`：行向、後續距≥20 m、半徑12～15 m、短句／語音／來源，缺OSM車道資訊標「依使用者實測」。取代片段 `|` 分隔，禁空白萬用；跑 `python -I -X utf8 data-pipeline\build_route_hints.py`、提交 `SpeedCam\Resources\route_hints.json`，pytest驗一致、補OSM分支正反例／replay，不憑座標猜橋上橋下。
- **偏離路線**：離線 50 m 持續 5 秒，或方向差 ≥50° 且離線 30 m 持續 3 秒；未回線每 15 秒重規劃，規劃中不顯舊下一步。換上新路線只用 `initialProgress` 更新畫面，轉彎語音留給下一筆定位照順序念，不漏第一個轉彎。
- **Live Activity 開始和更新**：前景開始失敗每 5 秒重試；重開接手既有，不結束重開。更新不排隊、只留最新，距離／車速最多每 2 秒；接 CarPlay（carAudio）主動更新；設定列狀態／失敗原因。
- **滑掉 App（第二階段 B）**：保留背景巡航，初次 request／每次更新設 120 秒 `staleDate`。Widget 各版（含 `.small`／動態島）過期顯「已停止更新」、隱藏舊車速／距離／倒數／超速底色，非移除。重開接 active／stale；本次不巡航或關 Live Activity 則結束殘留。停止巡航同時取消預覽／每秒工作、重設核心；移除卡片回 App 停巡航或鎖屏滑掉，不能依靠強制結束收尾。
  **多工畫面滑掉＝停巡航（2026-12-07 使用者實測後同意）**：iOS17+ 的 `CLBackgroundActivitySession` 未 invalidate 就被結束，系統會立刻背景叫起 App；原本 `onAppear` 又自動巡航、定位關不掉（滑掉後多一趟17分鐘紀錄）。現在背景啟動（`applicationState == .background`）不巡航、記 `autoStartPending` 等前景再開，並照原規則結束殘留卡片；`applicationWillTerminate`（`AppDelegate`，Apple不保證每次呼叫）盡力停巡航、invalidate、寫完紀錄、最多等1秒收卡。代價：iOS自己結束（記憶體）也不自動接回；15走舊API不被叫起。
- **Live Activity 提醒**：`ActivityAlertPolicy` 對預告／近距／超速／進區間／歸零以 `alertConfiguration` 更新，每次定位最多一則；每分鐘倒數／持續嗶聲只聲音。非 CarPlay Dashboard 時 Apple 說會底部通知；系統預設音、無靜音選項，可用預設開啟的 `liveActivityAlertsEnabled` 關提醒。
- **開啟 App 就自動開始巡航**：`AppPreferences.autoStartCruise` 預設開啟、設定可關；只算前景打開，背景被叫起不算（見上條）。
- **定位恢復（H2）**：定位工作退出清對應世代並記原因；巡航且有權限時每秒／回前景檢查，至少隔 5 秒重啟；舊工作不能清新工作，舊版暫時性 `locationUnknown` 保留工作。
- **搜尋目的地**：`MKLocalSearchCompleter` 邊打邊出候選、快速搜尋（加油站／停車場等）、最近目的地最多 15 筆。搜尋／選候選共用可取消工作，以世代／查詢／畫面存活驗回填；關閉／選定立即失效化，晚到不得改目的地。
- **常用地點（2026-11-27 使用者要求）**：Core `SavedPlaces`：住家、公司各一（再設即取代），常用最多 20、同名 50 m 內更新不重複，改名 trim／空白回原名／30 字；App `SavedPlaceStore` 存 UserDefaults `savedPlaces.v1`，解碼失敗原值備份 `.unreadable` 一次，未編輯時回前景重讀，只存本機、不上傳／匯出。
  搜尋頁沒輸入時最上「常用」：住家／公司大按鈕＋常用列，已設點了預覽（名稱「住家」「公司」），未設進頁內指定模式（選結果／候選／最近即存、不導航）；最近目的地與已存同名 100 m 內不重列，右滑「加入常用」、長按可設住家／公司。選點卡標題列星號（實心＝50 m 內已存）開選單設住家／公司／常用或移除；設定→常用地點可指定（`SearchView(assigning:)` 存後關閉）、改名、刪除、排序。
- **行車紀錄（2026-12-01 使用者同意）**：設定「行車紀錄」預設關，**開關在設定主畫面、語言下面第一個（2026-12-28 使用者：不要進子選單才能開關）**，清單另一頁；開啟後每趟巡航寫 Application Support `TripLogs/trip-*.csv`（Core `TripLog` 九欄：fix／section／camera／note，事件精簡不含 path），檔案保護 completeUntilFirstUserAuthentication、不備份，最多 10 趟／100 MB；只在使用者按分享時離開手機，恢復預設值不動。
  **氣壓第0步（2026-12-02）**：同檔加 `baro`（CMAltimeter 相對高度／kPa）、iOS15+ `alt`（絕對高度／acc／prec），`BarometerRecorder` 隨紀錄開關／巡航起停；開關時先問「動作與健身」（`NSMotionUsageDescription`），拒絕／無氣壓計只記 note。**僅收資料、不影響任何提醒**；高架判斷待實車匝道資料分析後再談。
  **App 資源用量（2026-12-18 使用者要求）**：同檔每 10 秒一列 `perf`（Core `ResourceSample`／`CPUUsageMeter`，App `ResourceRecorder` 跟著寫定位列，不另開計時器）：App CPU（一核100%）、phys_footprint、可用記憶體、發熱、低耗電、電量／充電、亮度、地圖／測速頁／背景、導航、跟隨方式；切頁另記 `page` note。只記錄，給實機判斷耗電。
  **動作感測器（2026-12-28）**：機車模式同檔約每秒一列 `motion`（Core `MotionLog`：100 Hz 平均成 10 Hz 的角速度／加速度，base64），`start` 附車種、途中換車種記 `vehicle`；只給核對傾角用。
  iOS 27 的 `CMAbsoluteAltitudeData.timestamp` 實測是2001起算（舊版寫成2052年），比開機秒數大一天以上改用 reference date；舊檔分析用前一列時間。
  **12/5–6 重機雙機實測（iPhone 7＋12 Pro 共 5 檔，一支手機架、一支口袋；2026-12-28 使用者說 iPhone 7 都固定在手機架上，分析在 `build\stage-baro`、未進 repo）**：建國高架、水源快速、市民高架等上下匝道看得到（約 ±6～17 m／200～700 m），兩機同段差中位數約 1 m；但**迎風造成假高度**：73 次停車有 69 次停下後高度掉（同趟兩機不獨立；2026-12-10 更正，原寫 84／88 是算錯），擬合約 −13～−17 m ×（車速/100）²，80 km/h 以上約 10～17 m、和匝道同量級；40～60 km/h 12/5 約 4～5 m、12/6 幾乎為 0，兩天不一致。高架判斷須先做車速補償＋路形比對，單一常數補償反讓兩機差變大，未定案。
- **路線記錄（2026-12-10 使用者要求）**：和「行車紀錄」（回報問題用）分開。由「更多」→「記錄路線」或測速頁「記錄」開始（2026-12-15 起不再常駐主畫面）：沒巡航就一起開始巡航，記錄中左下才出現經過時間膠囊、底色仍黑（紅底留給超速），按了先確認「結束並儲存／刪除／繼續」；結束跳摘要，設定→路線記錄看清單、左滑刪除。停止巡航（含滑掉 App）自動存檔，不跳摘要。
  Core `RideLog`：可靠定位每秒一點寫 Application Support `Rides/ride-*.csv`（每點直接寫、排除備份），結束另存同名 JSON 摘要；中途被結束只剩 CSV 時，看清單補算。不上傳、不自動刪、恢復預設值不動。寫檔失敗停止記錄並顯示訊息，不影響提醒。
  **快速道路・高架（2026-12-22 使用者看設計圖選定）**：摘要在 G 值前列出每段（編號、OSM 路名、時間、「X上 → Y下」、公里）與合計，點一段地圖放大、「看全程」回來；第一次打開才在背景算（「正在判斷」），結果存進摘要 JSON（`ExpresswayAnalysis.version` 變了重算）。Core `ExpresswayDetector` 是 12/21 離線試算的兩狀態 Viterbi 移植（GPS＋行向＋OSM 路口，有氣壓再加高度），全台路網 `Resources/expressway_network.json`（`data-pipeline\build_expressway_network.py` 由 OSM PBF 產生，ODbL），對照測試用沿路網合成的軌跡、不放使用者路線。CSV 第7欄存氣壓相對高度（`BarometerRecorder` 記錄中才開、和行車紀錄共用同一串流；拒絕權限照常記錄、只用 GPS）。
  設定「路線顏色」（`RideRouteColors`，`AppPreferences.rideRouteColorsKey`）：預設依道路種類分色（方案 D：一般藍、國道 #2F3B52、快速道路・高架 #3FB5A3，白邊；避開提醒用的紅黃橘綠、色弱模擬可分）、或整條藍色；兩種都有編號圓牌，恢復預設值不動。只驗過台北幾條路與合成軌跡，平行平面道路可能誤判。
  **最大傾角（2026-12-28 使用者看設計圖選定）**：只有機車模式，摘要在四格數字下面、快速道路・高架上面，「向左／向右」各一格，點一下地圖放大到那個彎（圓點旁寫「右 41°・52 km/h」）；汽車不顯示也不讀陀螺儀，舊紀錄沒有存車種、不補算。**沒有設定、沒有手動切換**：以固定為主用陀螺儀，偵測到可能放口袋的那幾段改用 GPS、數字前寫「約」；騎完才算，中途裝上手機架也分得開。沒有真的偵測到就不寫「口袋」（太短／沒資料另有說法）。
  `MotionRecorder` 整個 App 只用一個 `CMMotionManager`（100 Hz、不用權限），只在「機車且（記錄路線或行車紀錄巡航中）」才開；原始資料存同名 `.motion`（檔頭有車種，App 中途被結束也算得出來），寫失敗只停這個檔；只留最近 10 趟，清掉前先算好存進摘要 JSON（`LeanAnalysis.version` 變了且原始資料還在才重算）。
  Core `LeanEstimator`：直行的重力＝上、加減速與側傾方向＝前，不必歸零；側傾轉速積分＋「車速×轉向速度」互補濾波，超過 15° 要 GPS 同側佐證，低於 10° 不列，未滿 20 km/h 不算。固定／口袋看過彎、停車、每次坐回去時手機有沒有自己動，以及和 GPS 差多少；**門檻全由模擬調出（`build\stage-lean`，未進 repo），還沒有實車陀螺儀資料**。模擬：手機架每個彎誤差約 ±2°；幾乎不動的口袋分不出來，但那時陀螺儀也一樣準。改算法要重產 `lean_parity.json`（合成騎乘，不放使用者路線）。
  最高車速須相鄰點（≤2.6秒、差≤15 km/h）佐證；行進時間與距離同一門檻（任一點≥1 m/s），停等與停著失聯的漂移不算。**G 值由 GPS 車速變化／車速×轉向速度推算、約3秒平均、標「估計」**，不用加速度計（傾角另用陀螺儀，見上）；相鄰點變化＞1.2 G 視為 GPS 跳動不採用；12/5–6 兩機同趟最大值（加速／煞車／過彎）0.43／0.31／0.70 對 0.38／0.31／0.63、0.51／0.36／0.77 對 0.48／0.34／0.77。瞬間急煞會偏低，未用真正的 G 感測器核對。
- **測速頁（2026-12-15 使用者看設計圖選定）**：不畫地圖的整頁，巡航中點地圖左下車速膠囊進、頁內「地圖」回；不存檔，打開 App 一律先進地圖，只做直式。切換只換畫面，巡航／導航／語音／記錄不動；地圖在測速頁不掛載，回來直接回到目前位置。
  **目前車速固定在螢幕正中央，任何狀態都不能移動**；「超速！」在正上方、速限牌在正下方的固定位置；上半部不加外框：圖示＋類型・高架／平面＋地址（或取締項目）、距離或區間倒數、剩餘距離條；區間的均速／剩餘在副標、建議時速用綠／橘字不用色塊；超速整頁紅。導航中不顯示下一個轉彎，只聽語音。
  內容由 Core `SpeedPageContent` 決定（區間＞已預告照相＞區間預告）；已偵測但未到提醒距離只寫「前方有照相點」、不給距離，避免誤寫「前方沒有照相點」。
  **背景動畫（2026-12-16 使用者看比較圖後要求三種都做、預設路面標線、流動速度跟著時速）**：設定「測速頁動畫」（`SpeedMotionStyle`，`AppPreferences.speedMotionStyleKey`）`road` 路面標線／`sides` 兩側白點／`stars` 星空／`off` 關閉，即時生效、恢復預設值不動；`-speedMotion` 只暫時覆寫。位置、平滑車速與淡出由 Core `SpeedPageMotion` 算（上限140 km/h），App 用 `TimelineView`＋`Canvas` 畫，iOS 17 以上60格、15／16為30格。
  **接近照相點、區間測速照常播放，只有超速（整頁紅）時收起（2026-12-17 使用者看示範後決定）**；沒巡航也不播，兩者0.6秒淡出後移除，再出現時接著原本流速。**停車（<4 km/h）停在原地、不淡出（2026-12-17 使用者）**，停住5秒後暫停重畫。「減少動態效果」、低耗電模式、手機過熱（`thermalState` serious以上）不播。不蓋車速與速限牌；實際耗電未量。
- **下排按鈕收合（2026-12-15 使用者：按鈕太多）**：地圖下排只留車速膠囊、搜尋（導航中換「結束導航」）、「更多」；「更多」往上滑出記錄路線／車種／設定，選了、點外面或 5 秒沒操作就收（VoiceOver 不自動收），開著時藏右側相機加號／回中心，導航預覽中打開會暫停倒數。
  **主畫面沒有停止巡航鍵**：靠滑掉 App（實機效果待使用者確認）或設定→巡航→「停止巡航」；沒在巡航時左下才換成綠色「開始巡航」。`AppModel` 必須留在 App 層的 `@StateObject`，放進視窗裡的 view 會在 iOS 回收背景視窗時一起消失、巡航中斷。
- **地圖選點（第二階段 B）**：17+ `MapFeature`、16 MKMapView的 `selectableMapFeatures`，全版長按任意點、15僅長按。先卡片名稱／地址／原座標，主動作「開始導航」外觀不變、另有中性次要「新增照相點」；按開始導航才進3秒地點／10秒路線預覽，不直導航。導航／預覽禁選點，相機仍詳情、預覽藏相機；開卡停跟隨／自動回中心、藏底部／回中心，只一主動作。反查失敗提示＋log、仍用原座標；取消／改選使舊結果失效。POI／長按／相機分流／清晰度須iOS操作看圖。
- **區間在地圖上順著路形畫**：里程牌產 `path`（[[緯度, 經度], ...]），Douglas–Peucker 簡化 6 m；`SpeedSection.displayPath` 畫、無 path 用直線，同段雙向只畫一次。`SectionPathSnapper` 以 Apple 貼路：先起終點一次規劃，長度 0.85～1.2 倍／偏路形 ≤200 m 才採，否則每 1.2 km 分段。
  Application Support的 `snappedSectionPaths.v2.json` 按方向別 `section.id`＋有序精確端點簽章驗，端點變重算、不讀v1／跨 `groupID`。每向一次、間隔1.5秒、近中心優先；同步核心不重設倒數。Apple 明確找不到路才記失敗7天；沒網路／伺服器／持續限流不寫快取，10分鐘後重排。背景估長按ID就地套用、保留active／原起時／預告／超速節流／重入及完成冷卻，不覆新路形，長度未變也不重設。
- **回到目前位置按鈕**：右下 `MapFollowController` 依 `MapFollowCamera.distance` 車速縮放，預設行向朝上；跟隨再按依序行向→北方→3D、記住選擇。巡航 App 自算 MapCamera，無定位用 `.userLocation` 系統跟隨。
- **地圖對照（第二階段 B／E，僅內部用途）**：`MapAppearance` 的 `current` 純藍／`whiteCasing` 白框／`darkCasing` 黑框及 `current`／`muted` 底圖僅啟動參數、不持久化；藍線 7 pt、預覽 8 pt／0.85、外描 3 pt，新舊橘區間線皆在導航線下。muted 限 MKMapView iOS 16+，15 原底圖；3D 選擇／55°／高度不改。使用者 2026-11-13 不採新路線描邊，維持純藍線。
- **地圖樣式（2026-12-07 使用者要求接近 Google 導航、凸顯道路）**：設定「地圖樣式」（`MapBaseStyle`，`AppPreferences.mapBaseStyleKey`）即時生效、恢復預設值不動。**2026-12-10 使用者：三種都不清楚、要淺色**，原因是 `SpeedCamApp` 的 `.preferredColorScheme(.dark)` 讓地圖一律深色；現在地圖自己決定深淺（App 其他畫面仍深色）：預設 `auto` 依 Core `Daylight` 太陽高度白天淺色／日落後深色，`roads`＝一律淺色、`dark`＝一律深色、`apple`＝全部地標且深淺同自動。淺色時狀態列（白字）下墊黑色漸層、照相點方向三角形加深色邊；17+ 目前位置用藍點（原為強調色黃色，淺色底看不清楚），指南針自己畫在狀態列下方（內建的會疊到電池；`MapCompass(scope:)` 移出 `mapControls` 後 iOS 26 截圖完全不見，`2faf9c5` 就是這樣），只在非北方朝上時出現。前三種：17+ `elevation: .flat`、16 `elevationStyle = .flat`＋`showsBuildings=false`、15 `showsBuildings=false`，地標只留加油站／停車場／充電站；**CI 看圖：iOS 26 新舊地圖的建物（2D 輪廓、3D 立體）仍在**，15 的截圖沒看到建物（只一張、無對照）。MapKit 不能改道路顏色。`-mapStyle` 只暫時覆寫；CI 截圖一律附 `-mapStyle roads`，避免自動模式隨時間變深淺。
  **導航走過的路段灰色**：`RouteTrail` 依 `總長－剩餘距離` 切同一條折線，App 每前進 10 m 換一次灰線（`systemGray`、與藍線同寬、疊在藍線上）；偏離路線保留舊灰線、新路線重算，預覽不畫。
- **自動回到中心**：`AutoRecenterPolicy`：滑走後精度 ≤30 m、車速 ≥15 km/h 持續 5 秒，且 10 秒沒碰地圖才回中心。地下無 GPS 通常不觸發，地面／高架捷運、台鐵、高鐵無法分辨（iOS 也算汽車）；TDX 軌道線形留待之後。
- **高架／平面標示**：地址 `level`：「高架」→elevated，「高架下／平面」→surface，高架相機 350 m 內未標者→surface；語音「高架測速照相／平面測速照相」、橫幅／詳情標籤。CMAltimeter 高度變化排除另一層留待之後。
- **導航走在高架上略過平面非測速（2026-11-22，使用者建國高架實測）**：Core `GradeSeparatedRoute` 要 Apple 指示「上…高架／快速道路／高速公路／國道」（排除「朝上」、跨子句），或前段已在上面且這次不是下／出口／匝道／轉彎，**且**該步路形疊在 `road_lines.json` 國道＋名稱含高架／快速道路的主線（不含快速公路）；沿路 40 m 內的 `tech`／`redLight`／`noise` 非測速、未標高架、地址無「高架」者，在該段由 `CameraAlertEngine.suppressedCameraIDs` 略過，追蹤中直接放掉、不記冷卻。偏離路線／英文指示／巡航不略過；測速類（含平面測速）、移動熱點照舊。資料端：一邊明寫高架、另一邊是無「高架」實際地址的官方設備不合併（135957 建國／市民高架兩支、基隆東岸高架與下方路口分開）。
- **略過確定不在目前走的路上的照相點（2026-12-28 使用者：「如果你可以確定不是我目前走的路，可以改」）**：不能確定就照常提醒；略過的照樣畫在地圖上、照樣追蹤，但不當目標、不記通過冷卻，之後真的走那條路還是會提醒。
  **導航中**（`RouteCameraFilter`）要全部成立：正沿著路線走（`RouteProgress.isFollowing`：離路線 30 m 內、精度 ≤30 m、行向與前後 40 m 的路線差 <50°，停著沿用）；照相點座標核對過（`Resources/camera_roads.json`，約 83%，其餘照常提醒）；照相點那條路前後 800 m 和路線沒有同方向重疊（轉彎前直走會到的仍提醒）；離整條路線超過「近距提醒距離＋30 m」，所以臨時離開路線仍來得及近距提醒；離人 700 m 內。
  **機車模式**（巡航、導航都算）不提醒國道照相點，**國道3甲開放大型重機、照常提醒**；貼著國道同方向走（50 m＋定位誤差內，可能忘了切換車種）、精度 >40 m 或線形沒載入就照常提醒。汽車巡航不變。
  行車紀錄 `camera` 列記 `skip id=… reason=route|freeway`，供實車核對；CI 回放和 App 用同一套並另外獨立核對距離。試算：7 份實車紀錄 203 次真的經過的提醒全部保留，32 次沒經過的少 17 次（把騎過的軌跡當導航路線：導航規則 13 次，機車模式再 4 次國道的）。`camera_roads.json` 用 `data-pipeline\build_camera_roads.py` 在本機手動重產（全台 OSM PBF），新照相點沒重產前只是照常提醒。
- **導航前先預覽**：選目的地→地點約 3 秒（或點）→整線預覽→開始導航或 10 秒自動開始；拖圖或打開「更多」暫停倒數，可取消（`AppModel.NavigationPreview`／`NavigationPreviewCard`）。預覽不畫相機、照畫區間。
  **開始導航就先顯示第一個轉彎（2026-12-28 使用者同意）**：不等可靠定位。Core `RouteProgressTracker.initialProgress`（和重新規劃共用）：10 秒內的可靠定位算現在的位置，沒有或太舊就算在路線起點；手機與 Live Activity 都顯示，距離等可靠定位才變，語音不變。停著時 iOS 會暫停定位更新（12/5 實車紀錄最長 34 分鐘沒有新定位），所以開始和結束導航都要自己更新一次 Live Activity，不能等下一筆定位。
- **搜尋與導航語言**／**地圖與搜尋的語言**：設定最上「跟隨iPhone／繁體中文／English」，按「立即重新開啟 App」回主畫面結束後再點圖示。MapKit無指定API，寫App的 `AppleLanguages`、重開生效，地址地區另設 `AppleLocale`；CI已核zh-Hant-TW路名／候選中文，zh-Hant／en lproj皆名「測速地圖」，不改整支英文iPhone。

## UI 設計原則（按鈕、提醒文字、橫幅）

參考 taste-skill（MIT 2.5.0），**不要安裝／套用該網站 skill**。
- 一眼可懂，一畫面一重要資訊大字，其餘縮小／移除。
- 同套按鈕／圓角、一個主要強調色動作；灰色只真停用，可按鍵不可像停用，顏色不分功能。文字「動詞＋受詞」，圖示有 `accessibilityLabel`、點擊 ≥44 pt。
- 白話短句、獨看可懂、同件事同說法不重複；超速加「超速！」不只靠色；放不下先短句再縮字。
- 紅＝超速、黃＝接近、橘＝區間／注意、綠＝正常／依速限；不透明底、白字 ≥4.5:1、小字不用 `.secondary`。
- 同類同外觀、邊界齊、框最多再一層；動畫僅操作回應、尊重減少動態（唯一例外：測速頁背景動畫，見上）。
- 新狀態加 CI／gallery，**實際看圖才完成**；測最窄／最長字／放大字。用系統字型，不用照片、Google Fonts、隨機色、hover、滿屏區塊、shader／捲動裝飾。

## 程式結構

| 路徑 | 用途 |
|---|---|
| `project.yml` | XcodeGen，不提交 xcodeproj |
| `SpeedCam` | AppModel（ObservableObject）／設定／Map／Navigation／Location／Alerts／LiveActivity／Data；RootView 地圖同步 LegacyMapView（15／16），舊API集中 LegacySupport |
| `SpeedCam\Resources` | cameras.json佔位、CI下載；road_lines.json／route_hints.json追蹤；zh-Hant／en名稱 |
| `Packages\SpeedCamCore` | 純Swift邏輯／SPM測試；相機、區間、語音、車種、線形 |
| `Shared`／`SpeedCamWidgets` | ActivityAttributes／共用畫面／Widget |
| `data-pipeline` | 標準函式庫工具／manual／snapshots／pytest |
| `scripts\ci`／`scripts\swift-test.py` | 遠端CI／本機Docker；詳 `docs\CI.md`，安裝見SETUP |

### 啟動參數（CI／內部用途，不代表手勢或實播驗收）

- `-demo`／`-demoIfEmpty`：展示／空才展示；`-demoStop 秒數`：展示的車開到那一刻就停住（22＝離照相點 220 m、31＝70 m）；`-autoStartCruise NO`：不自巡航；`-legacyUI`：強制舊流程。
- 環境變數 `SPEEDCAM_FIRST_SCREEN=檔案路徑`（只在模擬器編譯）：第一個畫面送出後寫入程序編號；CI 等到它才開始算秒數、拍照，見 `docs\CI.md`「CI 分流、截圖與下載」。
- `-gallery` 看Activity，以下gallery選項均配它：`-galleryMiddle`／`-galleryBottom` 中／底部；`-galleryBanners` 手機長字；`-galleryBanners -galleryHints` 人工提示／170×78 navHint。
- `-galleryBanners -galleryBannerPair camera|section|zero|rerouting|overspeed -galleryWidth 375|390`：導航＋相機／區間／歸零／重規劃或照相超速（「超速！」）同屏；camera／overspeed 頁另列近距、轉彎點60 m內、科技執法等主從狀態，標題標出合併方式。`-bannerCombine stacked|swap|badge` 覆寫合併方式（內部比對用，不儲存）；CI 的 `29b／33b／49b／50b` 是方案 B。
- `-galleryTypes mobile|tech|noise`：三類CarPlay三尺寸／鎖屏／動態島，加 `-galleryBanners -galleryWidth 375` 看手機詳情；`-galleryLock` 鎖屏／動態島（外框示意）；`-galleryStale` 過期三尺寸，可加Lock；`-galleryPlaces` 375 pt長名稱／地址及反查中／失敗，可加Bottom。
- `-galleryUserCameras place|fixed|fixed-current|redLight|redLight-current|both|official|added|modified|settings|empty`：375pt選點／表單／詳情／管理，15也可用；純記憶體假資料，不碰個人編輯檔。`-galleryBottom`看表單備註／詳情底部／隱藏清單，settings加`-galleryMiddle`看修改清單；完整截圖含兩種字級。
- `-galleryUserCameras quick-button|quick-confirmation|quick-navigation|quick-camera|quick-section|unset|unset-edit`：行車按鈕／確認卡（含導航、照相、區間同屏）／速限未設詳情與修改表單；375pt、一般／放大字、iOS15也拍。確認卡示例固定顯示、不啟動定位／反查或倒數，不代表手勢／實播驗收。
- `-galleryBeepInterval min|default|max|distances`：正式嗶聲滑桿的0.5／5／10秒、近距頂到上限的「提醒距離」，純記憶體設定示例，375pt一般／放大字，iOS15也拍，不讀寫個人偏好。
- `-galleryTripLog list|empty|recording|settings`：行車紀錄清單頁／設定主畫面的開關記憶體示例，375pt一般／放大字，iOS15也拍，不讀寫 `TripLogs`。
- `-gallerySpeedPage cruise|parked|ahead|camera|overspeed|section|section-fast|zero|approach|tech|stopped|motion-settings`：測速頁各狀態／動畫設定，可加 `-speedMotion road|sides|stars|off`；`-galleryControls idle|more`：下排按鈕平常／記錄中／導航超速／沒巡航，及更多選單／選車種。皆375pt記憶體示例，iOS15也拍；`-speedPage`（可配 `-demo`）直接進正式測速頁。
- `-galleryRide recording|summary|list|empty|settings`：路線記錄中（淺灰底模擬淺色地圖）／摘要／清單／設定區塊記憶體示例，375pt一般／放大字，iOS15也拍，不讀寫 `Rides`；`summary|summary-blue|summary-gps|summary-selected|summary-dark|summary-computing|summary-none` 加 `-galleryMiddle` 捲到快速道路・高架（分色／整條藍／只用 GPS／點一段放大／深色地圖／計算中／沒有走）；`lean|lean-selected|lean-pocket|lean-mixed|lean-one-side|lean-none|lean-computing` 加 `-galleryMiddle` 捲到最大傾角（固定／點右彎／口袋且點左彎／部分口袋／只有一側／沒有彎／計算中）。
- `-gallerySavedPlaces search|assign|card|card-menu|settings|rename|banner-style`：常用地點搜尋／指定／選點卡星號與選單／管理／改名及A／B設定，記憶體示例、不讀寫個人地點或偏好；375pt一般／放大字，iOS15也拍。
- `-switchPages 秒數`：測速頁和地圖一直互換，只給 CI 量記憶體（`docs\CI.md`「CPU 與記憶體」）。
- `-speechProbe all|app|cutoff|restart|reuseWord|reuseCut`：導航念到一半插播緊急語音，結果只寫 log，只給 CI 用（`docs\CI.md`「語音插播」）。
- `-search 文字`／`-typeSearch 文字`：搜尋／約45秒輸刪；`-settings` 設定；`-vehicleMode car|motorcycleRedYellow|motorcycleWhite` 車種覆寫不儲存。
- `-mapCenter 緯度,經度 -mapSpan 度數` 範圍；`-previewTo 緯度,經度,名稱` 預覽，加 `-previewHold place|route` 停在地點卡／路線卡不往下走；`-selectPlace 緯度,經度,名稱` 正式選點反查、不預覽，與previewTo並用則預覽優先。
- `-routeLineStyle current|whiteCasing|darkCasing -mapEmphasis current|muted` 內部樣式不存。
- `-routeStyleDemo -routeComparison preview|navigation2D|navigation3D` 固定師大至河岸示意，非可駛路線，不搜尋／規劃／貼齊／巡航；中心25.0165,121.5310朝南，預覽5,000 m／0°、2D導航以灰藍分界點為中心1,500 m／0°、3D導航3,800 m／55°（導航兩種畫灰色已走段到離鏡頭中心最近處），預設preview、新舊各3×2、15有備案；不改一般預覽倒數。
- `-mapStyle auto|roads|dark|apple` 底圖樣式暫時覆寫不存；styles 截圖 41／42 為三樣式×2D／3D×新舊地圖，15 拍 roads／dark 2D。

## 建置與測試

repo根目錄執行；日常跑預設快測試，**改 `scripts\ci\` 或 workflow 另跑 slow**。不可刪測試、放寬斷言或缺資料跳過。

```powershell
python -m pytest -q data-pipeline
python -m pytest -q data-pipeline -m slow
python -m pytest -q data-pipeline -m "slow or not slow"
python -I -X utf8 scripts\swift-test.py
python -I -X utf8 scripts\swift-test.py --filter SectionSpeedTrackerTests
```

前三行依序快／僅慢／全部；`-m "not slow"` 是 **deselected非skip**，治本後實測約>5秒才標slow，CI `_tests.yml` 全跑。
Swift原始碼掛載、Resources **唯讀** `/SpeedCam/Resources`、`.build` 用named volume；參數照傳，舊 `build\swift_test.py` 轉接scripts追蹤版。

完整驗收由**驗收者**先push分支，再用main已註冊入口：

```powershell
gh workflow run build-ipa.yml --repo sigma449/speed_camera_warning --ref copilot/test2-1108 -f acceptance=true -f screenshots=full
```

完整驗收同commit／資料指紋，iOS26／15及三組replay全過才IPA、核內嵌位元組；發布閘門見CI，禁舊包補綠。
搜尋改動加search-stress，提醒／區間／導航加replay，15改動測舊版，UI下載真圖看；base64須明確啟用。
**分流／檢查器／ODbL發布／截圖下載／macOS對照統一見 `docs\CI.md`**；不混run，獨立IPA／plan／compare非完整驗收。

## 資料來源

來源現況／限制見 `data-pipeline\README.md`；**淨增非新設備數，舊快照非HEAD完整建置**。
- 7320警政署（opdadm.moi.gov.tw）＋地方固定／科技；178144 HTML未核與CSV同版，新竹移動授權未清不接。
- 7040里程轉座標／行向；13940國道同名同向校正、歧義警告，主線>150 m全列不自刪；126156北宜1～3等方向別門架／長度不可直接反轉。manual補區間／長度，北宜4等無雙端不猜終點，OSM隧道口非實測門架。
- 公告限同區精確門牌／原桿號、無歧義道路或唯一同層路口，不取中心；保留method／依據、標「位置依公告地址推定」。斗六空地區不沿上列、速限留conditions；雲林CRS、臺南路段／高雄舊移動缺證不接，PDF變版重核。
- OSM僅可核from→to，不反轉direction／猜forward或way中心、不覆官方值，保留ID／URL／方法；線形非完整禁行法規。衍生庫／fixture依ODbL署名。
- 可選源失聯／異常／縮減須警告回已核快照，快照壞僅略該源；非即時，必要源仍擋發布。查漏臺北130111／警方PDF／立院附件，PDF用 `pdftotext -enc UTF-8 -layout`。
- **三支人工測速（2026-11-16）**：`data-pipeline\manual\cameras_extra.csv` 有銀河往新店240.6°／40（不合348號）、國安局前仰德大道一段下山148.7°／40、至善路一段往仰德大道275.2°／50；皆使用者確認測速非聲音，街景估位約20 m誤差，官方／OSM無對應設備證據，備用桿僅推定。銀河24.9555732,121.5698732／40未重新現場核。導航CSV保留way／URL、缺車道資訊明標依實測；不宣稱已收齊全臺。
- **聲音／新北熱點分向車道（H7：2026-11-16；H10：2026-11-17，使用者同意）**：臺北 tp-noise、彰化 173697、新北 ntpc-mobile 門牌／燈桿共用 `Geocoder.locate(..., allow_divided=True)`；其他移動來源仍嚴格。同名、同層、同等級、反向單行、左右並排且局部軸向差 ≤15° 才成立；方向能以 OSM 地物位置＋單行方向唯一核對才給 heading，否則取兩側投影中點、axis，`conditions` 加「分向車道無法判定，沿路雙向」。不同軸向／路口轉角／第三分支仍拒絕；35 m、完整門牌、推定位置標示、150 m 去重／固定優先不變。H10 從同 MD5 既有 PBF 補回 72 個 way 的單行標記：原 49 列為 2 單向、31 雙向發布、12 去重、2 固定優先、2 因 `oneway=no` 拒絕，淨增 33 熱點；兩份完整基準原 210 點全欄位不變。臺北仍 25／28、彰化 7／9。細節見 `data-pipeline\README.md` H7／H10 節。
- **官方新公告監看（H8，使用者 2026-11-16 同意）**：`data-pipeline\watch_announcements.py` 只產生待人工核對清單，**絕不自動增修照相點**；入口與關鍵字在 `announcement_sources.json`，調查見 `docs\announcement_sources.md`，首份清單 `docs\announcements_pending.md`（12 個月只命中 3 則，都不是三支人工點的證據）。用法：`python -I -X utf8 data-pipeline\watch_announcements.py --cameras <完整 cameras.json> --output-dir build\announcements`，加 `--update-seen` 才更新已見索引。每週 Refresh camera data 在資料驗證後執行，新公告附在同一份資料 PR。
- **備用桿候選調查（H9，2026-11-16，未進 repo）**：`build\stage-h9\report.md`、`candidates.csv`。公開來源（OSM 現況／歷史、消防栓備註、測速警告牌、KartaView）只找到 6 筆低～中把握度線索，**三支已知人工點 0／3 找得到**；Mapillary 需使用者提供唯讀 token 才能試。結論：未公告桿位目前只能靠使用者現場／街景確認。

## 容易踩到的坑

- `MKRoute.Step` 指示是**這一步走完**的動作，不是開始；轉彎位置用 `MapItems.stepInfos` 每步折線實長，不用可能差2.3%的 Step.distance。
- Info.plist `CFBundleDisplayName`／`CFBundleName` 僅英數，中文放zh-Hant／en lproj、跑check-bundle-names；免費側載限制／-80045見SETUP，無App Groups／APNs。
- Python3.13憑證由sources.ssl_context關VERIFY_X509_STRICT、仍驗鏈。
- 方向欄非必車行向（過港孔名），用normalize.heading_from_address；「市民高架道下建國／光復南路」是速限80的高架匝道附近，不是平面，經緯度不能分層。
- 不以 `ForEach(array.indices)` 索引更新陣列，改自帶id資料；Int前防NaN／infinity。
- iOS15用ObservableObject非@Observable；新API包#available、不可直接存新型別（Any／AnyObject）。ViewBuilder最多10項、設定Form已10，增加用Group；onChange單參數，SF Symbol給Symbols備案。
- struct放檔案層級非ViewBuilder，available不改作用域；MKAnnotationView.image的SF Symbol先點陣化才有色。
- 背景定位會重啟程序，launch_app先terminate兩次、非巡航加-autoStartCruise NO；sheet／改鏡頭等啟動後1.2秒。
- 截圖用固定routeStyleDemo，不依Apple當天規劃；存活／PID／搜尋完成政策見CI，PNG不證明內容／手勢／存活。
- 公路局 7040 會擋掉一部分 GitHub 機器（`data / prepare` 失敗、log 寫「來源回傳 HTML」）：隔一下 `gh run rerun RUN_ID --failed` 換一台；使用者的電腦一直拿不到，不能從本機判斷來源有沒有恢復。
- 回放即時向 Apple 要路線，**隧道封閉時會繞開而失敗**：2026-12-22 21:00～12-23 06:00 蘇澳—東澳南下線養護封閉（自由時報、ETtoday 刊登的公告），21:51、00:36 兩次東澳案例被改走台9丁（19.5 km、離隧道照相 2.3 km），報「缺少隧道推算」但 App 沒壞；02:36 又走隧道，早於公告的 06:00，原因沒查到。隧道類失敗先比對 `replay-tunnels-evidence` 的路線有沒有經過隧道、再查公路局封閉公告，封閉就等開放後（多為夜間，改白天）重跑，不放寬檢查。`67689eb` 把東澳起點移到往南車道，只修正被認成往北車道，**擋不住封路**。macOS 機器排隊滿 15 分鐘會被取消（steps=0），用 `gh run rerun RUN_ID --failed` 在同一個 run 只補那幾項。
- pipefail禁 `指令 | grep -q`（SIGPIPE），先存再比。aboveLabels仍在3D建物下、無公開API置頂；muted不保證平坦，16+有overlay時showsBuildings無效，不能假稱修好。

## Git

- **在 `copilot/test2-1108` 開發；2026-12-03、12-23 各合併一次到 main，之後再合併仍須使用者同意，平常不動main**。
- **Copilot只本機commit，不push／觸發workflow**；驗收者負責遠端。
- commit繁中、首行改什麼／內文原因、附Copilot Co-authored-by。
- 不提交 `docs\speed_camera_detector_test2_1108.docx`／`docs\copilot_review.md`；調查、`build\survey2\`、`build\stage-f\`／原回放唯讀，不回復他人變更／放寬測試。

## 目前進度（2026-12-28）

`9b3ccd9`已push，完整驗收 run 46827592065 全過（iOS26／15、三組replay、IPA）；本機Python 836通過。經使用者同意合併到 main 兩次：2026-12-03 PR #3（`39413cd`）、2026-12-23 PR #4（`4adccb9`，36 個 commit，PR CI run 51260911096 第一次就全過）；main 沒有併回分支，合併當下兩邊只差每週資料 `cameras.json`。每週資料 PR #2（`data/refresh`）從 11/23 起未合併，不影響 IPA（建置時另抓最新資料）。
2026-12-07 `e066470`（滑掉＝停巡航）完整驗收 run 47744094920 全過、IPA 已給使用者；CI iOS26 log 有 13 次「背景啟動：不自動巡航」、15 為 0，正常啟動截圖仍自動巡航。待使用者實機重測：滑掉後只剩一個紀錄檔、定位箭頭幾秒內消失、卡片是否收掉。
2026-12-07 `81e681c`（走過路段灰色、地圖樣式設定、語音跟媒體音量、iOS27絕對高度時間）完整驗收 run 47778114538 全過（screenshots=all），IPA 已給使用者；灰線只在 iOS26 模擬器的新舊地圖 3D 看圖確認（15 與 2D 當時沒拍到路線）；之後修設定說明（16+建物仍在）與 2D 對照鏡頭置中。待使用者實機：淺色／深色樣式觀感、媒體音量 0 時語音是否靜音、CarPlay 語音。使用者 12/10 回覆：三種樣式都不清楚（已改淺色）、兩次啟動沒有大聲語音但不確定、灰線未測。
2026-12-10 `86560cb`（淺色地圖）完整驗收 run 48515634410 全過；`47fa1ca`（路線記錄＋Copilot 審查修正）run 48518960128 測試／iOS26／15／三組 replay 全過，IPA 工作排隊 15 分鐘沒分到 macOS 機器被取消（推測機器不足），未出包；`2faf9c5`（藍點）run 48531161629 全過、IPA 已給使用者，但 iOS 17+ 轉向時沒有指南針；`5062dc6` 修好，截圖 41 系列（run 48544266172，`all` 超過 50 分鐘上限被中斷、未出包）看過指南針在電池下方，完整驗收 run 48557756609（`full`）全過、IPA 已給使用者。按指南針轉回北方待實機。截圖看過：記錄按鈕／摘要／清單兩版一般與放大字正常。待實機：實際記錄一趟（鎖屏、隧道、停止巡航存檔）、G 值合不合理、淺色地圖觀感。
2026-12-15 `f0376bf`（測速頁、下排按鈕收合）完整驗收 run 49480122033 全過，但看圖發現選車種蓋到車速、放大字時「開始巡航」被截斷、iPhone 7 放大字上半部沒對齊左邊，未交付；`c3efa61` 修好，完整驗收 run 49492325680（`full`）全過、兩版看圖確認、IPA 已給使用者。CI 截圖沒拍到設定的「停止巡航」（只在巡航中出現，截圖時沒巡航）。待實機：點車速膠囊進測速頁／按「地圖」回來、「更多」5 秒自動收合、滑掉 App 後定位箭頭消失、設定裡「停止巡航」。
2026-12-17 `aad15ae`（測速頁三種動畫）run 49960118673 第一次卡在公路局 7040 回 403、重跑後全過，給過試用 IPA；`3d69c12`（停車停在原地、只有超速時收起）完整驗收 run 49990342974（`full`）全過、IPA 已給使用者。兩版看圖：照相點／區間／停車有動畫，超速／沒巡航沒有，`off` 前後兩張相同；兩側白點（小螢幕）與星空會從上方文字後面經過，但很暗、字清楚。待實機：流暢度、發熱耗電、會不會分心、淡出與再出現、「減少動態效果」。
2026-12-18 模擬器 CPU／記憶體量測（`search-stress.yml` 的 `test=performance`／`performance-map`，見 `docs\CI.md`）：測速頁動畫 iOS 26 約15%、15 約6%，關閉／停車約2%，背景2～4%；5 分鐘長跑記憶體不持續成長、`leaks` 最多 288 B。iPhone 7 地圖約30～37%（車頭／北方朝上、有無區間差不多）。iOS 26 地圖常在 MapKit 重畫區間虛線（`overlayupdatequeue` 產生貼圖）時吃滿一核、靜下來約30%，模擬器 Metal 與忙碌主機會放大，實機未量。`ea374d5` 修貼路重複（每向只算一次，第一次開 App 貼完 iOS 15 709→365 秒、iOS 26 653→437 秒）。`4530fbf`（行車紀錄每 10 秒記 `perf`）完整驗收 run 50250115681（`full`）全過、IPA 已給使用者；兩版一般／放大字行車紀錄設定頁看過，加長的說明完整顯示。待實機：開行車紀錄騎一趟，比地圖／測速頁 CPU、掉電與發熱。
2026-12-22 路線記錄「快速道路・高架」清單與「路線顏色」設定：`2792e1d` 完整驗收 run 51026679673 全過、IPA 已給使用者，看圖發現放大單段時「看全程」蓋住編號；`5cc0b29` 修好，完整驗收 run 51061592259（`full`）全過、兩版一般／放大字看圖確認、IPA 已給使用者。Swift 判斷與 Python 試算在三條合成軌跡一致。待實機：舊紀錄打開後路段對不對、iPhone 7 第一次判斷要多久（未量）、新騎一趟有沒有漏判／誤判、「動作與健身」詢問。
2026-12-24 `0fc91fa`（使用者同意的七項修正：重新規劃後第一個轉彎語音、近距不能設得比預告遠、搜尋後全選保留先前選的、迴轉重新提醒、建議時速不掉到 0、區間中迴轉離開後恢復判斷、插播等舊語音停下來）完整驗收 run 51347522501（`full`）全過、IPA 已給使用者；重試到第 10 次都是 macOS 機器不足，沒有測試失敗。語音檢查 run 51354874276（`0426d9d`，App 程式碼相同）iOS26／15 各 24 輪都依序念完。兩版看圖確認「提醒距離」按鈕變灰與放大字；iOS26 的 `01b` 拍到主畫面（App 還沒開始執行就拍，見 `docs\CI.md`「CI 分流、截圖與下載」），該畫面程式碼和前一版 `addc35f` 相同、那次截圖正常；這種情形現在會擋下，見下一段。待實機：迴轉後重新提醒、重新規劃後第一個轉彎、插播語音實際聽感、區間末段建議時速、區間中迴轉離開後再走一次。
2026-12-24 `58e96ac`（只改 CI 截圖，App 平常的行為不變，沒有重出 IPA）：兩版要等 App 有畫面才拍，10 秒沒有畫面就留下證據、重新啟動，三次不行就失敗；展示開車與導航預覽改成停住再拍（`-demoStop`／`-previewHold`）。iOS26 擋下 3 次真的案例（14.8、40.6、47.2 秒才有畫面），重新啟動都正常；原因是模擬器剛開機時整台機器過載。`full` 兩版在 `5f60478` 全過（run 51531016848、51528547397），改成停住後 `map` 兩版在 `58e96ac` 全過並看過圖（run 51562767180、51562774767）。細節見 `docs\CI.md`「CI 分流、截圖與下載」。
2026-12-28 `50a10ae`（開始導航就先顯示第一個轉彎；結束導航馬上收掉鎖定畫面的下一步）完整驗收 run 52211106244（`full`）全過、IPA 已給使用者；前兩次各有一項沒分到 macOS 機器，沒有測試失敗。兩版看圖：沒有可靠定位也有綠色導航卡（iOS26 `17`、iOS15 `11`），iOS26 那次的「40m」「剩 8.5km」和 App 紀錄的路線相符（第一步 36 m、全長 8,479 m）；其他有差的圖只差路況、搜尋結果、Apple 當下的路線和動畫位置。CI 只看得到鎖定畫面卡片有開始，拍不到內容。待實機：室內或停車場開始導航（手機和鎖定畫面都先有第一個轉彎，開動後距離開始變）、停著結束導航（鎖定畫面的下一步馬上消失）、沒有可靠定位時換車種重新規劃。
使用者 11 月下旬實車：大部分正常，剩照相點位正確性與北宜區間起終點太慢（`9030bcb` 改門架越線、待再測）；下列項目未逐項回報，不宣稱已通過。氣壓高架判斷只到第0步收資料；2026-12-21「騎完再算」上下快速道路／高架的離線試算（12/5–6 五檔，OSM 路網＋氣壓＋紅燈停，見 `build\stage-elev\README.md`、未進 repo）使用者核對大部分正確，依回饋修正後兩機上下時間差 ≤25 秒；只驗過台北這幾條路；2026-12-22 已做進路線記錄。

**待實機**：鎖屏／停巡航／滑掉分開看2分鐘過期／定位箭頭；全版選點／反查／相機分流／預覽／VoiceOver；iPhone7背景定位／語音／流暢度、主力跟隨動畫、7與12 Pro提示差；車種／重規劃、提醒時機／方向／近距、隧道GPS／北宜進出、台64晚150 m；CarPlay位置／尺寸／更新／非Dashboard通知與音訊（App未求通知權限、Apple未明說必要性）。

**已知問題／待辦**：
- **山路繞彎提早算通過（2026-12-23 發現，牽涉冷卻規格，待使用者決定）**：`behindAndClose`（直線 <200 m、在後方、最近 <250 m）會把還沒到的照相點先記成通過，真的到時不提醒。全台 3,688 個來車方向試算 15 個（北宜 31.7K 兩向、32.2K、43.1K、46.7K 等）；2026-12-06 實車往宜蘭經過 32.2K 熱點整趟沒提醒。同日另一支手機約 20 秒沒定位，推算誤判通過（實際最近還有 280 m 以上），真的到時也沒提醒，是同一類。
  建議修法（未做）：記成通過時實際最近距離 >60 m 就不算真的到，之後照相點又在前方、比最遠時靠近 30 m 以上（或比最近時近 20 m）就重新提醒。試算（本機 `build\stage-fix7`，未進 repo）：漏報 14→0（每次加的定位誤差不同，與上面 15 差 1），旁邊不會經過的 7,706 段路提醒 2,843→2,872 次；沒定位時已通過、恢復後又報 21→46／37,408，還沒到就恢復卻漏報 42→6／13,096；12/5–6 五份實車紀錄多 7 次提醒，之後都騎到 4～29 m 內。
- 國道3甲開放大型重機，但紅黃牌規劃路線仍當國道避開（`road_lines.py` 的 `FREEWAY_REFS`），要不要放行待使用者決定。
- 規劃中拖圖暫停，路線算好後仍重新倒數；隧道備案不看 `axis`（只有軸向的隧道照相點 10 支，7 支屬區間）。
- 和平西路／重慶南路口多功能科技執法（2026-10-01 啟用；闖紅燈、不停讓行人等，無超速）目前資料沒有（2026-12-22 版查過），要加須使用者同意並核座標。
- `83881-32` redLight融合超速／50、原enforcesSpeed=true，類型衝突待核，非新增加兩段。
- 純停車／混合排序／闖紅燈近距缺新版看圖與實播；科技gallery僅300 m。
- iOS15 放大字時，「我的照相點」已修改項目的原始速限／方向那行會被截斷（`5cc0b29` 就有；「目前」那行完整）。
- 無可靠path未貼齊只可退起點判迴轉；貼齊失敗留里程牌：台61 157.8–151.6／41.5–46.9、台64 1.6–5.4、台9 110.96–108.224。
- 長隧道舊速誤差（模擬慢15%早1.7 km，變快未驗）；髮夾彎／平行／上下層誤報、誤差<100 m的不準GPS仍有限制。機車非完整法規、15尤有限制。
- TDX運輸／氣壓即時分層未做，B09 runtime快取暫緩；導航預覽仍顯示下排按鈕、「取消」是強調黃色，是否改及Phase2／3待使用者決定。App 被系統結束後不自動恢復巡航是 2026-12-07 的決定，不是待辦。

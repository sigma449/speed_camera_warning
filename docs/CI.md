# CI、完整驗收與 macOS 執行對照

## 完整驗收入口

建置環境為 macos-26／Xcode26.6、App最低iOS15／Widget26、Swift5／strict concurrency minimal；
側載名稱、最低OS與強連結檢查仍保留。

由**已在 main 註冊**的 `build-ipa.yml` 接收 `acceptance=true`，呼叫同分支的 `_acceptance.yml`。
新檔只有 `workflow_call`，不必先合併 main 才能使用。驗收者將本機提交更新到遠端同名分支後執行：

```powershell
gh workflow run build-ipa.yml --repo sigma449/speed_camera_warning --ref copilot/test2-1108 -f acceptance=true -f screenshots=full
```

一次 run 的順序：

```text
Linux 準備 ci-data（公路局 7040 被擋就在 1 分鐘內停止）
  → Linux Swift＋Python（平行，兩者都必須成功）
    → 兩台 Mac 平行：ios26；replay-ios15 依序做 1108／1107／tunnels 回放、IPA、iOS 15
      （沒分到 Mac 就在同一輪再要，兩台各最多八次；replay-ios15 的第八次改要 Intel 的）
      → summary：全部有同 commit、同資料的成功證據，再開一次 IPA 核對，才發布 SpeedCam-ipa
```

**看結果只看 `summary` 這一項，不看整輪的紅勾或綠勾**：前一次沒分到 Mac 時，GitHub 會把整輪標成失敗，
但後面那次分到、全部做完，`summary` 就會通過並發布 IPA。單獨打包 IPA 沒有 `summary`，看有沒有產生 `SpeedCam-ipa`。

### 要不到 Mac 時怎麼辦（2026-12-31）

GitHub 的 Mac 不夠用時，工作等 15 分鐘還沒分到就會被丟掉，`needs.<job>.result` 是 `abandoned`（23 次全都是，其他情形都不是）。
2026-12-10～30 要了 216 次、86 次沒分到；台灣時間 11～17 點約 15%，20 點以後約 65%，12/22 以後特別嚴重。
以前一次驗收要六台，任何一台沒分到都得等整輪跑完（約一小時）才能重跑。現在：

- 只要兩台。`ios26` 自己一台，其餘五項在 `replay-ios15` 依序做；其中一項失敗仍做完其他項，整個工作算失敗。
- 沒分到就在同一輪再要，`ios26`、`replay-ios15` 和一般 CI 的 `ios-build` 都是最多八次；單獨打包 IPA 沒分到就改用 Intel。後一次只在前一次是 `abandoned` 時才會跑；**真的失敗不重試**。
- Intel 的 Mac（`macos-26-intel`）是另一批機器，試過六次都幾秒就分到，但跑模擬器比較不穩，只當最後備用（`replay-ios15` 的第八次）：
  - 三組回放、IPA 每次都過。IPA 的檔案、Xcode 與 arm64 架構都和平常的相同；單獨打包 6 分鐘、整輪 8 分鐘（run 52930859679）。
  - iOS 15 四次過三次，161 張圖和平常的一致，整串 69 分鐘（平常 35～40，run 52900348482）；另一次 App 在模擬器的繪圖驅動裡中止
    （`MTLSimDriver` 的 `sendXPCMessageWithReplySync`，虛擬顯示服務沒有回應，run 52933189993），實機沒有這個元件，不是 App 的錯。
  - iOS 26 不能用：拖到 25 分鐘才有第一張圖，拍到第 44 張後 `simctl` 卡住、一直到逾時。
- 都沒分到，`summary` 失敗；用 `gh run rerun --job 最後那次的 JOB_ID` 只補那一台，**不要用 `--failed`**，那會把另一台已經做完的也重做。
- 兩台都一次分到時一輪 55 分鐘（資料與測試 4 分、`ios26` 50～52 分、`replay-ios15` 38～40 分），每多要一次加 15 分。
- 台灣時間 11～17 點開始最容易分到，晚上就讓它自己再要。`-f machine=macos-26-intel` 適合只打包 IPA；完整驗收也可以加（iOS 26 以外都用 Intel），
  和沒加的是不同的 concurrency group，兩輪可以同時跑，不會互相取消。

所有 checkout 固定到該次 `github.sha`，不是執行到一半再讀分支最新版本。
資料只準備一次；所有消費端下載同 run 的 `ci-data`，並核對 prepare job 傳出的 manifest SHA-256。
`skipped`、缺少或重複證據、不同 commit／資料指紋、檢查器失敗，都不算通過。
IPA 在 Mac 上先存成 `ipa-candidate`（3 天），**不是驗收通過的版本**；`summary` 核對過內嵌資料與指紋才存成 `SpeedCam-ipa`。
摘要寫入 `GITHUB_STEP_SUMMARY` 與 `acceptance-summary`；列 commit、資料點數／方向別區間數／類型數、
各 job、三組檢查器及 `SpeedCam-ipa`。單獨存在 IPA artifact 不代替完整驗收結論。

原來的獨立入口保留：

| 用途 | 指令；`REF` 換成待測分支 |
|---|---|
| 只產生未簽署 IPA | `gh workflow run build-ipa.yml --repo sigma449/speed_camera_warning --ref REF` |
| iOS 15 | `gh workflow run ios15-test.yml --repo sigma449/speed_camera_warning --ref REF -f screenshots=full` |
| 搜尋壓測 | `gh workflow run search-stress.yml --repo sigma449/speed_camera_warning --ref REF -f runs=3` |
| CPU／記憶體 | `gh workflow run search-stress.yml --repo sigma449/speed_camera_warning --ref REF -f test=performance` |
| 語音插播 | `gh workflow run search-stress.yml --repo sigma449/speed_camera_warning --ref REF -f test=speech` |
| 規劃探索 | `gh workflow run route-probe.yml --repo sigma449/speed_camera_warning --ref REF -f mode=plan -f cases=scripts/ci/route-probe-cases.json` |
| 1108 replay | `gh workflow run route-probe.yml --repo sigma449/speed_camera_warning --ref REF -f mode=replay -f cases=scripts/ci/route-replay-1108.json` |
| 1107／隧道 replay | 上列 `cases` 改為 `scripts/ci/route-replay-1107.json`／`scripts/ci/route-replay-tunnels.json` |

獨立 Build IPA／tag 打包明列「不是完整驗收通過」。`plan`／`compare` 不準備相機資料，仍是原本的探索模式，
允許部分規劃成功；不能據此宣稱 replay 驗收通過。自訂 replay 清單至少執行共通檢查，不冒充三組指定驗收。

### CPU 與記憶體

`performance` 用 Release 版與同輪完整資料，在 iOS 26 與 iPhone 7／iOS 15.5 模擬器沿真實區間以約 79 km/h 模擬行駛，
量第一次啟動（區間貼路中）、地圖、導航、測速頁各動畫、停車、切到背景，以及三段 5 分鐘長跑（地圖、測速頁、每 5 秒切換兩頁）。
`scripts\ci\performance.py` 讀核心記錄的累計 CPU 時間與 footprint；結果在 `perf-ios26-evidence`／`perf-ios15-evidence` 的
`performance/`：`performance.md` 總表、每 2 秒樣本、截圖、`leaks`／`vmmap`／`sample` 佐證。
百分比以 Mac 一個核心為 100%，**只能互相比較與找異常成長，不能換算成 iPhone 的耗電、發熱或流暢度**；沒有門檻，量不到或 App 結束才失敗。

- 先看「整機忙碌」：模擬器剛開機時機器滿載，App 的 CPU 時間也會跟著變大，忙碌程度差很多的兩列不能比。
  腳本會等機器閒下來、等貼路做完才量其他情境，導航前後各量一次確認沒有順序影響。
- `test=performance-map` 只量地圖：等貼路做完後比車頭朝上／北方朝上、反向沒有區間、導航，每項附 10 秒 `sample` 與當下最忙的程序（`*-top.txt`）。
- `simctl location start` 不給可用的行車方向，App 只在模擬器版用前後兩點補上（`LocationProvider`，實機不編譯），才跑得到區間倒數與朝前的地圖。
- iOS 26 另建一台全新模擬器量：映像檔內建的那台每秒約 10 次「Failed to get a device identity」，整台機器一直滿載（2026-12-17／18 三輪都有）。
  全新的剛開機仍有 `diagnosticd`／`apsd` 等系統程序在忙，機器忙時 log 會印「最忙的程序」；iOS 26 地圖的數字仍偏高、會忽高忽低，判讀時對照整機忙碌與 `*-sample.txt`。

### 語音插播

`test=speech` 在 iOS 26 與 iPhone 7／iOS 15.5 模擬器用 Release 版開 App 的 `-speechProbe all`，再重開 20 次各測一種情境的第一次插播：
導航念到一半時插播「100公尺，超速」和區間語音。`app` 是正式寫法、`cutoff` 不等就切斷、`restart` 停止後馬上再念；
`reuseWord`／`reuseCut` 是切斷後繼續用同一個語音引擎的對照組，只印結果（2026-12-23：iOS 26 剛開 App 時 `reuseCut` 5／5 次晚約 6 秒，iOS 15 正常）。`scripts\ci\speech-check.py` 只看系統回報的時間：
兩句緊急語音沒有依序在 9 秒內念完、舊語音 2 秒內沒停、排隊的舊語音仍念出來、或還沒念完就關掉音訊就失敗。
iOS 26 對切斷的句子也回報「念完」，所以看多久停下來、不看名稱。log 只記字數，證據是 `speech-ios26-evidence`／`speech-ios15-evidence` 的 `speech.log`。
**不錄音，不能證明實機聽起來如何**。不下載照相點資料。

## 資料完整性與發布契約

`data-bundle.py prepare` 先移除自己輸出目錄中的舊成功包，再執行真正的 `build_cameras.py`。
產物是 `cameras.json`、`sources.json`、`data-build.log`、`manifest.json`，另留公路局原始檔 `mileposts-7040.csv.gz` 供日後核對；manifest 含 commit、
產生時間、點數／區間數／各類型數、建置模式、來源健康狀態及前三檔的 SHA-256。
消費端核對外部傳入的 manifest hash 與 commit，不能只相信包內自行宣告的值，也不重新抓資料。

發布政策 v1（`data-bundle.py release_blockers`）同時要求：

- 線上完整建置、多來源及自動區間均開啟，7040 成功且有資料；失聯回 HTML 的模式不算完整。
- 相機至少 500 點，7320 本輪可用原始列至少 500；相機及區間 ID 不重複。
- **至少 70 個方向別區間**，並保留北宜 1～4 雙向、台64 中和東／西、自強／辛亥雙向、
  新店環河路雙向，共 16 個必要 ID。
- 已核斗六四個穩定 ID 仍是 `mobile`、沒有測速門檻；銀河人工點仍是固定測速 40。

70 的依據是已核完整版本 79／82 個方向，保留約 11～15% 的資料變動空間，但攔住曾只剩 19 段的降級產物；
**不是永久鎖死 82，也不是只要滿 70 就可發布**。必要 ID、7040、主來源及關鍵點仍各自把關。
若官方確實停用／重整必要資料，應先核實並更新政策及版本化證據，不能為了綠勾直接調低門檻。

`complete` 只代表上述必要完整性政策過關，不代表所有外部來源都是即時資料。
可選來源的已驗證快照回退／失聯／資料警告會明列於 `sources.json`、摘要與完整建置 log。
缺必要資料時，非發布用途可以明示降級供 smoke；完整 CI、完整驗收、replay 和 IPA 都要求發布閘門。
7040 降級不能靠相機數夠多、舊 repo JSON 或前一輪 artifact 補成可發布資料。

**來源同時下載（2026-12-31）**：GitHub 的機器有十幾個政府網址每次都連不上（28 輪都一樣：高雄 8 個、臺中 2 個、澎湖 2 個、苗栗 2 個、新竹市、宜蘭），
以前逐一等到逾時，資料步驟要 14～23 分鐘。現在互不相關的來源在背景同時下載（`sources.Background`），同一個網站最多兩個連線；
取用、合併和 log 的順序都和逐一下載相同，用同一份錄下的回應讓新舊兩版各跑一次，結果逐字相同。
測試一律不能連外（`tests\conftest.py`），漏掉替身會直接失敗。
公告門牌／桿號的四份官方原檔（300 多 MB）只在有新地址時才下載：平常要查的一百多個，核對過的快照都有答案，
重抓的答案也相同（2026-12-31 比過三份；新北門牌因原檔少 36 列，本來每次都退回快照）。公告道路也一樣，快照有的路名就不查 OSM；
原本 36 個行政區每次只有前幾區查得到，其餘因服務忙碌退回快照，結果看運氣。每週更新資料時加 `--recheck-addresses` 完整上網比對。

**重跑會不會拿到舊資料**：同名 artifact 有兩份時，GitHub 挑編號最大的，不一定最新（2026-12-31 真的拿到前一次失敗留下的空包，
manifest 不符被擋下）。所以沒成功的資料包另外叫 `ci-data-failed-次數`。整輪重跑（不加 `--failed`）會有兩份成功的 `ci-data`，一樣可能對不上，請避免。

**`data / prepare` 因 7040 擋下時，隔一下重跑**：公路局網站會擋掉一部分 GitHub 機器，log 寫「7040 里程牌來源無法取得……來源回傳 HTML」。
要發布的建置（`--release` → `--require-mileposts`）一開始就確認 7040，擋下就馬上停止，不再等其他來源。
2026-12-24 同一時間兩輪，一輪被擋、另一輪拿到完整的 27,361 處；`gh run rerun RUN_ID --failed` 會換一台機器。
使用者的 Windows 一直只拿到 HTML，**不能從本機試連來判斷來源有沒有恢復**（那天因此白等一小時）。

每週更新也產生新資料包，但寫回 repo 前重用 builder 的 `unchanged` 判斷：
只有日期／排版不同時保留原檔，不開日期變更 PR；相機、區間、來源報告或建置狀態改變仍寫入本輪完整位元組。
這項保留日期只限每週更新，測試／App／IPA 的安裝仍一律核對同輪包的精確位元組。

IPA 打包前核對 `.app` 中 cameras 的完整位元組；打包後再開 ZIP 核對，並記錄
`commit`、`manifestSHA256`、`dataSHA256`、`ipaSHA256`。指定 `--ipa` 就強制發布政策，不因漏寫 `--release` 放行。
`SpeedCam-data`（資料、來源與處理程式）成功上傳後才上傳 `SpeedCam-ipa`，維持 ODbL 機讀資料提供。

## CI 分流、截圖與下載

一般 CI 的純文件變更只跑便宜的分類與摘要，不下載資料或啟動 iOS。
`SpeedCam`（含 Resources）、Shared、Widget、Core、資料處理、`scripts/ci`、workflow、`project.yml`
以及未知路徑仍跑完整測試與 iOS；Swift／Python 任一失敗，macOS 不啟動。
手動 CI 可用 `full=true` 覆寫文件分流。

CI 的截圖 `auto`：App／Shared／Widget／`scripts/ci`／`project.yml` 改動擴大為 `full`，其餘預設 `smoke`。
也可明確指定情境。完整驗收預設 `full`，不准 `none`；改選其他情境會在結果列出實際範圍，不代表全套 UI 驗收。

| 情境 | iOS 26 | iOS 15 |
|---|---|---|
| `smoke` | 5 張：啟動、設定、375 pt 照相／區間、過期卡片 | 2 張：啟動、設定 |
| `gallery` | 橫幅（含導航＋照相 A／B）、窄版／大字、Live Activity、過期、選點、我的照相點、嗶聲滑桿、常用地點與字卡設定、行車紀錄、路線記錄、測速頁與下排按鈕 | 我的照相點 47 張、嗶聲滑桿與提醒距離 8 張、常用地點與字卡設定 14 張、行車紀錄 8 張、路線記錄 41 張、測速頁與下排按鈕 27 張；不載入 Live Activity |
| `map` | 展示（含測速頁）、地圖、選點、預覽、新舊地圖 | 對應舊地圖與測速頁 |
| `search` | 語言候選、搜尋壓測 | 候選、搜尋壓測 |
| `full` | 206 張；gallery＋map＋search | 161 張；不含內部對照 |
| `styles` | 明確選取才拍 36 張：24 張路線描邊對照＋12 張底圖樣式（淺色／深色／Apple 原樣 × 2D／3D 導航 × 新舊地圖，含灰色已走路段） | 4 張：2 張內部比較＋淺色／深色 2D |
| `all` | 242 張 | 165 張 |
| `none` | 只建置，不宣稱畫面驗收 | 同左 |

展示倒數和等外部服務（地圖、路線、搜尋）的時間沒有縮短。UI-ready 缺失仍警告拍圖；**App 存活查不到、程序被換掉或截圖失敗則失敗**。
PNG 存在不代表 App 存活，也不代表人工看圖、POI／長按手勢、語音或 CarPlay 已驗收。

**App 有畫面才開始拍（2026-12-24）**：iOS 26 模擬器剛開機的前十分鐘，偶爾有 1～2 次啟動要十幾秒才有畫面；以前從下啟動指令起固定等 8～10 秒就拍，
會拍到全白或主畫面，程序還在所以存活檢查照樣通過（12 月有 8 個版本的截圖遇過，全白 13 張、主畫面 1 張，都在最前面的 `01*`）。
現在 App 的第一個畫面送出後會把程序編號寫進 `screenshots/launch/first-screen`（路徑由環境變數 `SPEEDCAM_FIRST_SCREEN` 指定，只在模擬器編譯，IPA 不含）；
兩版共用的 `launch_app`（`scripts\ci\simulator-capture.sh`）等到這個記號才回來，**之後的 `sleep` 都從有畫面起算**。
巡航中的 App 被結束後會被 iOS 在背景叫起來，所以啟動前要先結束兩次、等 3 秒；前一次是 `-autoStartCruise NO -gallery` 的預覽頁就不會，
2026-12-31 起直接換成新的，兩版各約 150 張、每張省約 4 秒。固定的預覽頁有畫面後等 2～3 秒就拍（第一張等 10 秒）。
超過 10 秒沒有畫面就收集證據、用同樣參數重新啟動；**三次都不行就失敗，不會拍**。每張先拍，再確認程序還是同一個、狀態列以下不是整片同一個顏色，任一不過就失敗；
先拍是因為機器忙時光查一次程序就要 1～8 秒，先查會拍到後面的時刻。

展示開車（`02`、`02b`、`03`、`21`）和導航預覽（`15`、`16`、`19`、`20`、`25`；iOS 15 是 `02`、`02b`、`03`、`09`、`10`、`12`、`13`）會一直往前走，
拍照指令自己卻可能晚十幾秒（最慢 18.4 秒，開機 27 分鐘後還量到 11.5 秒），**算好第幾秒去拍一定會有拍錯的時候**：「近距」拍到已經開過照相點、「地點」拍到下一步的路線預覽都發生過。
所以每張各自啟動，用啟動參數讓 App 停在要拍的那一刻：`-demoStop 22`／`31` 停在離照相點 220 m／70 m（位置不動、車速照報），
`-previewHold place|route` 停在地點卡／路線卡（倒數固定顯示 10）。只有 `04`（區間裡約 2 分鐘）和 `17`（已經開始導航；iOS 15 是 `11`）照平常流程走，也順便確認預覽會自己往下走；
模擬器的固定定位沒有車速、不算可靠定位，所以這兩張也用來看「還沒有可靠定位就開始導航」時，上方有沒有先顯示第一個轉彎。

`launch/` 跟截圖一起上傳：`times.csv` 每次啟動一列（啟動指令回來後幾秒有畫面，負數是指令比畫面晚回來；正常或太慢；啟動參數）；太慢的那次另有 `<程序>-sample-*.txt`（App 停在哪個函式）、
`<程序>-busy-*.txt`（整機最忙的程序）、`<程序>-system.log`（App 和 SpringBoard 的系統紀錄）。`search-stress.sh` 自己啟動 App，另有完成檢查，不在此列。
iOS 26 截圖裡的搜尋打字測試原本也自己啟動，2026-12-31 有一輪用到 iOS 在背景叫起來、沒帶參數的 App，搜尋頁沒打開就失敗（run 52933189993），
改成一樣走 `launch_app`，遇到會自動重來。

**為什麼會慢（2026-12-24 查）**：iOS 26 模擬器每次都是全新的，開機後約十分鐘，模擬器和 Mac 各自的開機工作同時在跑（光模擬器內建 App 和小工具就有四十多個程序），整台機器過載；iOS 15 沒有這個現象。
五次太慢（5.4、5.7、14.8、40.6、47.2 秒）留下的紀錄，系統負載 158～472：兩次是 CPU 用滿（兩百多個程序在搶），三次 CPU 沒滿、卻有 112～140 個程序在等硬碟。
40.6 秒那次取樣 324 次有 321 次停在讀一個系統小設定檔，14.8 秒那次停在第一次載入中文字型，47.2 秒那次連取樣工具都跑不動；這三次重新啟動就正常。
12 月那幾次沒有留下紀錄，推測是同一個原因。
試過停掉模擬器一直重試的推播服務（`launchctl bootout system/com.apple.apsd`；`CoreSimulator.log` 一輪有兩萬多次「Failed to get a device identity」）：
錯誤降到 169 次、CPU 用得比較少，但開機後 12 分鐘內各 26 次啟動，平均 1.23 秒變 1.65 秒才有畫面、超過 5 秒的都是 2 次，**沒有比較快，已退回**。
2026-12-31 也試過讓開機和建置重疊：建置從 1.5～2 分變成 5.5、8 分，第一張圖在 6.9、11.5 分出現，而之前 23 次中位 6 分（4.5～11.4），**沒有比較早，已退回**。
之後要再查負載，看證據裡的 `host-processes.log`（整個工作期間各程序用掉的 CPU 時間）。

### H12／H13 我的照相點截圖

兩版入口共用 `scripts\ci\user-camera-screenshots.sh`，`gallery`／`full`／`all` 都拍，不增加 smoke。
每版 47 張：375 pt 內容寬、一般字級與 accessibility-large；變更字級失敗即失敗，不以假大字照片通過。
所有情境都加 `-gallery -galleryUserCameras`，只用記憶體假資料，不讀寫 `userCameraEdits.v1.json`；
iOS 15 也走正式表單／詳情／管理元件，不退為一般啟動畫面。這些是版面示例，不代表已驗證點擊、分享或語音。

檔名如下，其中 `P` 在 iOS 26 為 `47-user-camera`、iOS 15 為 `ios15-17-user-camera`；
`T` 分別為 `normal`、`large-text`，每個組合各有一張：

| 檔名 | 內容 |
|---|---|
| `P-place-T-375.png` | 選點卡原主動作＋次要新增 |
| `P-fixed-T-375.png` | 新增測速、沒有目前行向 |
| `P-fixed-current-T-375.png` | 新增測速、目前行向預設 |
| `P-redLight-T-375.png` | 新增闖紅燈、沒有速限／目前行向 |
| `P-redLight-current-T-375.png` | 新增闖紅燈、目前行向 |
| `P-both-T-375.png` | 雙向的四種軸向選擇 |
| `P-official-T-375.png` | 官方詳情：修改／隱藏 |
| `P-added-T-375.png` | 自增詳情：標記／修改／刪除 |
| `P-modified-T-375.png` | 已修改詳情：標記／還原 |
| `P-settings-T-375.png` | 我的照相點有資料、起始位置 |
| `P-settings-modified-T-375.png` | 已修改清單與還原 |
| `P-settings-hidden-T-375.png` | 已隱藏清單與復原／匯出 |
| `P-empty-T-375.png` | 空清單與新增說明 |
| `P-quick-button-T-375.png` | 行車中快速新增按鈕，位於回中心正上方 |
| `P-quick-confirmation-T-375.png` | 非阻擋確認卡、速限快選與復原 |
| `P-quick-navigation-T-375.png` | 確認卡＋導航橫幅同屏 |
| `P-quick-camera-T-375.png` | 確認卡＋照相橫幅同屏 |
| `P-quick-section-T-375.png` | 確認卡＋區間橫幅同屏 |
| `P-unset-T-375.png` | 速限未設詳情與修改入口 |
| `P-unset-edit-T-375.png` | 速限未設修改表單，不預填猜測速限 |
| `P-fixed-bottom-large-text-375.png` | 測速表單的備註／不阻擋警告 |
| `P-fixed-current-bottom-large-text-375.png` | 目前行向與警告底部 |
| `P-redLight-bottom-large-text-375.png` | 闖紅燈表單備註／警告 |
| `P-redLight-current-bottom-large-text-375.png` | 闖紅燈目前行向與警告底部 |
| `P-both-bottom-large-text-375.png` | 雙向表單備註／警告 |
| `P-modified-bottom-large-text-375.png` | 長詳情底部的還原動作 |
| `P-unset-edit-bottom-large-text-375.png` | 速限未設表單的備註底部 |

需下載真圖逐張確認：選單選項／按鈕不可截斷、≥44 pt、中性動作不似停用，長字可捲動；
另以 iOS 實際操作核對兩版的新增→修改→隱藏／復原→分享流程。尚未跑該 commit 的遠端建置／看圖，不得宣稱通過。
快速新增 gallery 不啟動真定位／背景反查／8 秒倒數，只示範相同按鈕、確認卡與橫幅元件；不讀寫個人檔案。

### 嗶聲滑桿與提醒距離截圖

兩版共用 `scripts\ci\beep-settings-screenshots.sh`，納入 `gallery`／`full`／`all`，不增加 smoke。
`-gallery -galleryBeepInterval min|default|max|distances` 使用正式設定區塊與純記憶體偏好，不啟動巡航、不讀寫個人設定；
`distances` 是「提醒距離」，一般道路的近距已調到最遠，「近距＋」「預告−」應該是灰的。每版 8 張，375 pt、一般字級與 accessibility-large；文字大小設定失敗即失敗：

| iOS 26 檔名；`T` 為 `normal`／`large-text` | iOS 15 對應檔名 |
|---|---|
| `48-beep-interval-min-T-375.png` | `ios15-18-beep-interval-min-T-375.png` |
| `48-beep-interval-default-T-375.png` | `ios15-18-beep-interval-default-T-375.png` |
| `48-beep-interval-max-T-375.png` | `ios15-18-beep-interval-max-T-375.png` |
| `48-beep-interval-distances-T-375.png` | `ios15-18-beep-interval-distances-T-375.png` |

需重拍上述兩版共 12 張，下載真圖確認滑桿位置、即時「每0.5／5／10秒」與逐聲壓低音樂說明、放大字無截斷，並實測 VoiceOver 數值與單位。
截圖不證明音訊節拍；0.18 秒 WAV、10 秒內各間隔的時間點／聲數與取消／改值由 Core 測試，
背景／CarPlay、≥1.5 秒逐聲恢復音量／更短間隔持續壓低、語音讓路、音訊中斷／恢復及降速等停止延遲仍須實機聽驗。未執行該 commit 的遠端建置／看圖，不得宣稱通過。

### 常用地點與導航字卡設定截圖

兩版共用 `scripts\ci\saved-places-screenshots.sh`，`gallery`／`full`／`all` 各拍 14 張，不增加 smoke。
`-gallery -gallerySavedPlaces` 使用記憶體的地點、最近目的地及字卡設定，不讀寫個人清單。
檔名中的 `P` 在 iOS 26 是 `51-saved-places`，iOS 15 是 `ios15-19-saved-places`；`T` 是 `normal` 或 `large-text`（accessibility-large）。均為 375 pt。

| 檔名 | 下載真圖後核對 |
|---|---|
| `P-search-T-375.png` | 住家與公司並排，分得出已設定／未設定；三筆常用列在「附近」前，最近不重複列出住家 |
| `P-assign-T-375.png` | 標題「設定公司」，沒有常用捷徑與鍵盤遮擋 |
| `P-card-T-375.png` | 住家附近的星號實心且為黃色，關閉鈕、主次按鈕與地址清楚 |
| `P-card-menu-T-375.png` | 自動打開的選單可設住家／公司、加入常用、移除既有住家 |
| `P-settings-T-375.png` | 住家與公司狀態、三筆常用及長名稱可讀，可進入編輯 |
| `P-rename-T-375.png` | 長名稱可編輯，「儲存」「取消」清楚可見 |
| `P-banner-style-T-375.png` | A／B 選項、說明與適用範圍可讀，沒有內部疊放選項 |

iOS 26 導航＋照相對照：`29`／`49`（一般字級）、`33`／`50`（放大字）不加參數，乾淨設定為方案 A；
**`b` 檔是方案 B**，以 `-bannerCombine badge` 暫時覆寫：

| 375 pt | 一般字級 | 放大字 |
|---|---|---|
| 照相 | `29b-banners-navigation-camera-badge-375.png` | `33b-banners-navigation-camera-badge-large-text-375.png` |
| 超速 | `49b-banners-navigation-overspeed-badge-375.png` | `50b-banners-navigation-overspeed-badge-large-text-375.png` |

核對 A 的底部細條與 B 的右上小牌位置，B 不應撐高導航卡；超速要有「超速！」，不只看顏色。大字可捲動，不能讓長字擋住操作。

這些截圖不是操作測試：指定地點後不導航、重開後保留、改名／刪除／排序、切換樣式立即生效，仍須在 iOS 核對。

### 行車紀錄截圖

兩版共用 `scripts\ci\trip-log-screenshots.sh`，`gallery`／`full`／`all` 各拍 8 張，不增加 smoke。
`-gallery -galleryTripLog list|empty|recording|settings` 只用記憶體假資料，不讀寫 `Application Support\TripLogs`。
檔名中的 `P` 在 iOS 26 是 `52-trip-log`，iOS 15 是 `ios15-20-trip-log`；`T` 是 `normal` 或 `large-text`。均為 375 pt。

| 檔名 | 下載真圖後核對 |
|---|---|
| `P-settings-T-375.png` | 設定主畫面那一塊：「巡航時自動記錄」開關、「查看和分享紀錄」和說明都完整 |
| `P-list-T-375.png` | 說明可讀；每趟「日期・時長・大小」與分享圖示清楚，「全部刪除」為紅字；這頁沒有開關 |
| `P-empty-T-375.png` | 空清單說明完整，寫出要到設定打開哪個開關 |
| `P-recording-T-375.png` | 記錄中那趟標「記錄中」，大字不截斷 |

截圖不證明實際寫檔、鎖屏背景寫入、檔案保護或分享面板；這些須實機確認。

### 路線記錄截圖

兩版共用 `scripts\ci\ride-screenshots.sh`，`gallery`／`full`／`all` 各拍 33 張。
`-gallery -galleryRide recording|summary|list|empty|settings` 只用記憶體假資料，不讀寫 `Application Support\Rides`；`summary`、`summary-blue`、`summary-gps`、`summary-selected`（點一段放大）、`summary-dark`（深色地圖）、`summary-computing`、`summary-none` 再加 `-galleryMiddle` 捲到「快速道路・高架」，檔名多 `-middle`。
`lean`（手機固定，兩側都有）、`lean-selected`（點「向右」，地圖放大到那個彎）、`lean-pocket`（口袋、數字前有「約」、點「向左」、深色地圖）、`lean-mixed`（部分路段在口袋）、`lean-one-side`（一側寫「－」）、`lean-none`、`lean-computing` 加 `-galleryMiddle` 捲到「最大傾角」；放大字只拍 `lean-pocket` 和 `lean-mixed`。看放大後圓點旁的字有沒有超出地圖、蓋到「看全程」。模擬器沒有陀螺儀，這些是固定的示例數字，不代表實際讀得到感測器。
檔名 `P-情境-T-375.png`：`P` 在 iOS 26 是 `53-ride`，iOS 15 是 `ios15-22-ride`；`T` 是 `normal` 或 `large-text`。
`recording` 看計時、切換提示和右側按鈕有沒有互相擠壓；`summary` 看地圖線與起終點、數字不截斷、G 值標「估計」；
`list`／`empty` 看每趟日期、距離、時間、最高車速與空清單說明。不證明實際記錄、存檔或確認選單，須實機確認。

### 測速頁與下排按鈕截圖

兩版共用 `scripts\ci\speed-page-screenshots.sh`，`gallery`／`full`／`all` 各拍 27 張，不增加 smoke。
`-gallery -gallerySpeedPage` 和 `-gallery -galleryControls` 重用正式元件，資料只在記憶體，不啟動巡航、不讀寫個人資料。
375 pt 寬；`P` 在 iOS 26 為 `54`，iOS 15 為 `ios15-23`；`T` 為 `normal` 或 `large-text`。字級設定或還原失敗都會報錯。

| 檔名 | 情境 |
|---|---|
| `P-speed-情境-normal-375.png` | `cruise`、`parked`（停車，動畫停在原地）、`camera`、`overspeed`、`section`、`section-fast`、`zero`、`approach`、`tech`、`stopped`；另可用 `ahead` 看未到提醒距離 |
| `P-motion-動畫-normal-375.png`、`P-motion-動畫-later-normal-375.png` | `road`、`sides`、`stars`、`off`（`-gallerySpeedPage section -speedMotion 動畫`，覆寫不儲存），同一次啟動隔一秒各拍一張 |
| `P-speed-motion-settings-T-375.png` | 設定的「測速頁動畫」選項，記憶體示例 |
| `P-speed-情境-large-text-375.png` | `camera`、`section-fast`、`stopped`、`motion-settings` |
| `P-controls-頁-T-375.png` | `idle`：平常、記錄中、導航超速、沒巡航；`more`：更多選單與紅黃牌選取狀態 |

`map`／`full`／`all` 另用 `-demo -speedPage` 在正式頁面拍 `02b-demo-speed-page.png`／`ios15-02b-demo-speed-page.png`。
動畫只證明有畫、前後兩張不同、沒蓋到文字；`off` 兩張要一樣。流暢度、耗電、淡出過程和「減少動態效果」要實機看。
看真圖時核對各狀態車速都在螢幕正中央，超速和沒巡航沒有動畫、其他狀態都有，iPhone 7 放大字不蓋住車速／按鈕，朝向提示、長名稱與取締項目可讀。
截圖不驗證手勢：須在 iOS 操作核對頁面切換不停止巡航／導航／記錄、更多選單外點只會收起、VoiceOver 不自動收選單，以及預覽暫停倒數與切換車種。

### 下載截圖與驗收資料

base64 預設關閉，需時加 `-f print-screenshots=true`。一般用 artifact，將 `RUN_ID` 換成該次執行編號：

```powershell
gh run watch RUN_ID --repo sigma449/speed_camera_warning --exit-status
gh run download RUN_ID --repo sigma449/speed_camera_warning -n screenshots -D build\h3\screenshots
gh run download RUN_ID --repo sigma449/speed_camera_warning -n ios15-screenshots -D build\h3\ios15
gh run download RUN_ID --repo sigma449/speed_camera_warning -n acceptance-summary -D build\h3\summary
gh run download RUN_ID --repo sigma449/speed_camera_warning -n SpeedCam-ipa -D build\h3\ipa
```

其他 artifact：`ci-data`（7 天）、`core-tests-evidence`／`pipeline-tests-evidence`、
`ios26-evidence`、`replay-ios15-evidence`（macOS 證據 14 天；後者的 `evidence/` 下，三組回放、`ipa`、`ios15` 各一個資料夾，
回放的 `replay.log`、`checker-result.json` 在各自的 `route-probe/`）、`ipa-candidate`（3 天）、`search-stress`；獨立路線工作改從 `route-probe-evidence` 下載完整 route-probe 目錄。
IPA／資料與完整驗收摘要保留 30 天。非驗收 CI 摘要為 `ci-summary`。

手動 concurrency 按 workflow／ref／測試組合區分；route-probe 額外含 mode 與 cases，三組 replay 不互相取消。
同組新手動驗收可取消舊 run；不取消執行中的 tag 打包。reusable 子流程不另設相同群組，避免取消自己的 caller。

## 三組 replay 的檢查政策

`route-probe.sh` 的 replay 分支經 `run-replay.py` 保存 producer stdout＋stderr，再立即執行適用檢查器；
producer 或檢查器任一非零都讓 workflow 失敗，完整結論另存 `checker-result.json`／`checker.log`。

| 清單 | 必要檢查 |
|---|---|
| 1108 | 原 `check-replay-1108.py`，29 案、方向／語音／提示／全域覆蓋等既有要求完全保留 |
| 1107 | 全部指定案例、唯一開始結束、完整結尾、動作點 100%、區間進入→完成且不得中止／殘留；另核五個已隔離區間案例 |
| tunnels | 共通檢查＋同隧道推算預告與語音；非雪山另驗近距，雪山至少八個不同相機預告；辛亥完整區間生命週期 |

1107 五案是台64 西／東、自強南向、辛亥南／北；不把其他僅在名稱寫「經自強」但當天實際繞路的案例硬算必經。
隧道案無折返設定，`entered→aborted` 不能通過。舊 log 不改寫；既有東澳中止可能在真回放再次被揭露。
東澳案的起點要落在往南車道（原本離往北車道較近，Apple 會先往北到蘇港路迴轉）；隧道封閉時 Apple 會改走別條路，
報「缺少必要的隧道推算」，先看路線有沒有經過隧道、查封閉公告，開放後再重跑，不放寬檢查。

1108 仍以完整 `route_geometry`／分段折線獨立投影：缺段、假稱 `matched=false`、經過卻漏提醒／語音／navHint 均拒絕。
六個提示點可由不同案例覆蓋，但不能全跳過；必要短段保留起點餘量與前後 300 m 語音／畫面核對。
北宜八方向各需起點前 300 m 餘量的預告→進入→完成。水源校正須實際有 Apple 原文輸入，沒提供不算已驗到。
有 heading／axis 證據的熱點都核，最小夾角 >45° 才失敗；軸向不猜地名單向，折返不豁免方向。
IKEA 非測速例外、近鄰歧義與缺證據拒絕等既有條件保留。
E 已取消的區間內熱點禁報／相鄰 1,000 m 間隔不恢復。

H5（使用者 2026-11-16 決定）讓闖紅燈也走兩段；RouteProbe 的相機預告／近距新增 Core 實算的
`usesTwoStageAlert`，非測速科技近距必須有此資格，不在 Python 重寫中文取締項目比對。
原熱點近距禁令不改，另拒絕聲音照相近距、明載沒有兩段資格的近距，以及非測速近距卻標示超速。
舊測速／闖紅燈紀錄可不帶新欄位，但非測速科技近距不能缺少資格；其他語音、方向、IKEA、門架與全域覆蓋檢查不放寬。

## macOS 變更逐步／逐行對照

以下依實際腳本順序列命令與條件；沒有將 Linux 測試當成 iOS SDK 建置通過。
未列為改動的 App／Widget 建置目標、Release／Debug 用途、語言、展示等待及 runtime 安裝邏輯保持原狀。

### `_macos.yml` 每個 step

| 命令或條件 | 現在的行為／與原本的差異 |
|---|---|
| `timeout-minutes`／env | `_macos.yml` 各工作共用 job 100、主步驟 85 分鐘（Intel 是 160／145），留收證據時間；同一組截圖依機器快慢可差 20 分鐘，`all` 約 50 分鐘。task／label／SHA／manifest／情境／mode／cases／runs／acceptance 明確傳入 |
| checkout `ref: github.sha` | 每台 runner 固定同個 commit；不再各自讀可能移動的 branch |
| `setup-python` | 明確 Python 3.12，不依 runner 預設版本 |
| download `ci-data` 的 `if` | iOS／IPA／replay 才取同輪包；stress、plan、compare 不抓資料 |
| `args=()`／`--release` | IPA 與完整驗收強制發布政策；其他消費端核對同輪包 |
| `parts`／`CI_PARTS` | `task: parts` 時，同一台 Mac 依序做的項目；各項的證據、`run.log` 與結果各自一份 |
| `data-bundle.py verify ... --install` | 核 commit、外傳 manifest hash 及各檔 hash 後才安裝；刪掉 macOS 重新下載及 repo 舊資料退路 |
| `mkdir`／`select-xcode.sh ... tee` | 保留原 Xcode 選擇，把 stdout／stderr 完整存 `xcode-selection.log`；pipefail 保留失敗 |
| `macos-job.sh ... tee` | 共用實際執行本體，完整輸出存 `run.log`；非零不再被後續輸出掩蓋 |
| `if: always()` 收集／record | 建置、啟動、截圖或檢查器失敗後仍嘗試取診斷；寫入當時 job 狀態、commit、manifest、情境、PNG 清單及 Python 版本 |
| 可選 base64 的 `if` | 只有明確啟用才印縮圖，預設不增加大量 log |
| 原始 PNG／搜尋 upload | always 保存已產出的內容，缺檔警告不是成功的 UI 證據 |
| `ipa-candidate` upload | 完整驗收的 IPA 先留候選檔，等 `summary` 通過才發布；不是驗收通過的版本 |
| `*-evidence` upload | 最後 always 上傳；包含完整建置 log、xcresult、工具版本、來源報告及整個 route-probe，不再只有 JSONL 或截圖前上傳 |
| `SpeedCam-data`／`SpeedCam-ipa` 的 `if` | 只給單獨打包用（`task: ipa` 且成功）；資料先上傳、IPA 後上傳。完整驗收改由 `summary` 在全部通過後發布，順序相同 |

### `macos-job.sh` 每條執行路徑

| 命令或條件 | 行為與退出碼 |
|---|---|
| `set -euo pipefail` | 未定義參數／命令失敗立即非零；tee 不吞 producer 失敗 |
| `CI_TASK=parts` 迴圈 | 依序用同一支腳本做 `CI_PARTS` 的每一項（`replay-*` 是回放）；每項做完把 `build/route-probe` 收進自己的證據、收診斷、寫結果；有一項失敗，最後回 1 |
| `case CI_TASK`／label 正規式 | 僅允許五種工作及小寫英數連字號 label，無效回 64 |
| `EVIDENCE`／`mkdir` | 每個 label 各自留證據，不混三組 replay |
| acceptance＋`none` | iOS26／15 完整驗收不能無截圖，回 64 |
| probe `case PROBE_MODE` | 僅 plan／compare／replay，無效回 64 |
| 內嵌 Python 檢查 cases | 必須是 repo `scripts/ci` 內既存 JSON，不能跳到任意檔案 |
| `export DATA_BUILD_LOG` | replay 檢查器收到的就是同輪資料來源／行向報告 |
| `route-probe.sh`／`exit 0` | 子命令失敗先由 `set -e` 退出；只有成功才到 exit，不是無條件成功 |
| `install-xcodegen.sh`／`xcodegen generate` | 官方編好的固定版本，核對 SHA-256；抓不到、對不上或不能執行才用 `brew`（Intel 的 brew 要自己編譯 8 分鐘）。保留實際產專案，不用舊 xcodeproj 或 DerivedData 快取取代建置 |
| CONFIGURATION／SDK／DESTINATION | iOS26／stress 為 Debug Simulator；iOS15 為 Release Simulator；IPA 為 Release iPhoneOS |
| `COMMAND=(xcodebuild ...)` | 保留 SpeedCam scheme（含 Widget）、unsigned、derivedDataPath；新增完整 `build.xcresult` |
| IPA signing 參數 | 延用 `CODE_SIGNING_REQUIRED=NO`／空 identity，不變成簽署發版 |
| `COMMAND ... tee build.log` | 直接使用 xcodebuild 真退出碼，完整首尾、warning／error 都留存，不 grep 節錄當唯一證據 |
| `APP_PATH` | 依實際 Configuration／SDK 決定，不共用 Debug／Release 二進位 |
| ios26 `screenshots.sh` | 傳情境，保留各情境原等待、最窄／大字及新舊地圖 |
| ios15 `check-min-os` | Release App 先驗最低版本及強連結相容性 |
| ios15 `install-ios15-runtime` | 安裝包直接解到定位、不改位置重新打包（2026-12-31，一般 Mac 從約 8 分鐘變 4.6 分鐘），內容與擁有者不變。B09 快取暫緩，沒有拿新版系統冒充 iOS15 |
| ios15 `ios15-run.sh` | 真 iPhone7／iOS15.5 模擬器，傳情境並嚴格驗存活／搜尋完成 |
| stress `search-stress.sh` | 傳 runs；任一輪未完成或無法確認便非零 |
| IPA `mkdir`／`cp -R` | 由本次 Release App 建 Payload，不拿以前 IPA |
| IPA `check-bundle-names`／`check-min-os` | 保留免費側載名稱與舊系統弱連結檢查 |
| IPA `verify --app-data` | zip 前驗內嵌 cameras 與測試包逐位元組相同且可發布 |
| IPA `zip` | 原未簽署 Payload 打包 |
| IPA `verify --ipa`／`cp manifest` | zip 後再驗、產 IPA 指紋，複製到 evidence 供最後摘要核對 |

### 模擬器與 RouteProbe 內部改動

| 位置／每段操作 | 行為變更與保留項 |
|---|---|
| `screenshots.sh`／`ios15-run.sh` 引入 capture-groups、none、各 `if selected` | 原情境只是分組，full 不包含 styles；未知情境回 64，沒有刪原截圖或大幅砍等待 |
| 兩腳本＋search-stress 寫 `simulator-udid.txt` | always 診斷可找回本次模擬器，不靠猜最後一台 |
| 兩腳本引入 `simulator-capture.sh` | `launch_app`／`shot` 合併成一份；App 有畫面才開始算等待時間，見「CI 分流、截圖與下載」 |
| `assert_running` 的三次查詢 | 保存 launchctl 輸出；本輪 PID＋bundle 才成功；程序缺失回 1、三次查不到回 2，另嘗試留失敗圖 |
| `STRESS_START`／`check_search_finished` | JSON stdout 與 simctl stderr 分檔，保存真退出碼、列位元組數／PID／開始時間及錯誤片段；仍嚴格驗合法 JSON、本輪 PID／時間與完成訊息，完成後再查程序存活。空輸出、壞 JSON、查詢失敗或缺完成事件都不通過 |
| search-stress `failures`／最後 exit | 拒絕非正整數 runs；失敗輪數大於零回 1，不被診斷 echo 蓋成 0 |
| `launch_app` 的 `LAST_LAUNCH` | 前一次是不巡航的預覽頁就直接換成新的，不先結束兩次；太慢要重新啟動時仍照原本的方式 |
| `route-probe.sh` 的 `restore_language` | 回放把系統語言改成繁中，結束時改回原本的，免得影響同一台上新建的模擬器 |
| `route-probe.sh` swiftc 新增 deadline 檔 | 只編進 macOS probe；沒有把新 SDK API 加進 App |
| RouteProbe 指定車種 plan／replay 呼叫 | 整次 RoutePlanner.plan 最多 180 秒，包含實際車種重試路徑；底層原有 cancel handler 保留 |
| 搜尋 resolve／各呼叫端 | 傳案名，60 秒期限；取消會呼叫該次 MKLocalSearch.cancel，不用搜尋中心冒充結果 |
| deadline state／operation／timer／cancel | MainActor 單次續接；到期取消底層工作並回錯，不等待不合作子工作；晚到結果不能二次 resume |
| RouteProbe 最後 return | 全案例成功、動作點數大於零且 100% 相符才回 0；原探索用 plan／compare 不改嚴格度 |
| replay shell 分支 | producer 完整輸出先存檔，再跑分組檢查器，兩者任何非零都失敗 |
| `collect-diagnostics.py` | 每個查詢最多 90 秒；記版本、simctl、已知 UDID 的程序及兩小時 App log（含已保存的 info／debug）、相關 crash／CoreSimulator log；逾時保留已取得輸出並明列失敗 |

診斷工具失敗會留下退出碼／警告，不替代前面的存活或語意閘門；平台硬取消、整個 job 逾時或檔案系統失效時，
`always()` 不能保證補齊所有 artifact。B09 runtime 下載／修包快取未實作，也未共用跨 SDK／工具鏈的二進位。

## 本機契約與界線

快測試／僅 slow／全部測試、Swift 完整與 `--filter` 指令統一見根目錄
[`CLAUDE.md` 的「建置與測試」](../CLAUDE.md#建置與測試)。
日常跑快測試；改 `scripts\ci\` 或 workflow 另跑 slow。pytest.ini 預設以
`-m "not slow"` deselect，**不是 skip**；`_tests.yml` 用 `-m "slow or not slow"`，
因此 CI 的 Python job 仍執行全部，不因本機選取少驗。

H6 的量測發現：契約原本已把 sleep 換成空程式，主要成本是 Windows 為每個
sleep／xcrun／python3 替身反覆啟動 Bash。測試專用 `BASH_ENV` 將相同替身載為函式，
以子 shell 保留原 stdout／stderr／退出碼與程序隔離；仍保留可執行檔供 `command`／`exec` 使用。
`shell_workspace(wait_seconds=0)` 設定測試等待，也可在該次環境覆寫 `CI_CONTRACT_WAIT_SECONDS`。
假 simctl 另記住 create 的 iOS15 runtime，避免已完成的 UI marker 被誤當新系統而空輪詢60次。
只有治本後實測約超過5秒的個別參數案例標 slow；**正式 `.sh` 的內容、等待／輪詢次數完全沒改**。

追蹤版 Swift 入口為 `scripts\swift-test.py`，本機 `build\swift_test.py` 轉接它。
原始碼仍 bind mount `/pkg`、Resources 仍唯讀掛 `/SpeedCam/Resources`；
`/pkg/.build` 另掛 `speedcam-swift62-build-<checkout雜湊>` named volume，
以 `volume-nocopy` 避免首次複製 Windows 舊快取；不同 checkout 不共用編譯狀態。
volume 留供下次執行，其他 Swift 參數與退出碼原樣保留，沒有改 iOS15 runtime／Xcode 快取政策。

Python job 包含實際 shell＋假 simctl、固定小 replay log、YAML／依賴圖／摘要、假 xcodebuild 失敗與診斷逾時契約。
每週更新另外直接抽取 workflow 的 shell 執行，核對僅日期不同不改檔、相機／來源有變仍更新。
完整／7040 失聯 fixture 走真正 builder，再驗資料包到 `.app`／IPA ZIP；原始輸入有 LF 正規化雜湊。
容量展開為 509 點／72 段及降級 505 點／70 段（2026-11-16 加入兩個使用者街景確認的人工點後）；後者即使達數量仍不可發布。
另核斗六五候選→四點、銀河40、北宜門架、區間不能假造雙端等已核參考。
這是小型合成容量／流程契約，**不是完整7040原檔、F版82段新下載或實車 GPS**。

Swift 的新三項回歸在普通本機使用同一 builder 擷取的 7 點／21 段小 fixture；
CI 設 `SPEEDCAM_CURRENT_DATABASE_REQUIRED=1`，必須載入同輪完整 artifact，逐段驗預告→進入→完成及反向不進入，
不能因缺資料跳過或退回 fixture。RouteProbe 期限另有五項純 Swift 取消／晚到回歸。

歷次驗證原文與證據位置見 `HISTORY.md`，H6 的時間／選取／規格對照放 `build\stage-h6\`。
YAML／本機契約通過不是 GitHub 服務端、iOS SDK、真 simctl／MapKit、目視或實播證據；
新的 macOS 編譯、三組回放及外部資料仍須驗收者執行確認，不由 Copilot push／觸發。

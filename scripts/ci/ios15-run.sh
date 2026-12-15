#!/usr/bin/env bash
# 在 iPhone 7、iOS 15.5 模擬器上實際開啟 App：確認裝得上、開得起來、主要畫面正常、沒有閃退。
# 截圖存到 screenshots/。
set -euo pipefail

APP_PATH="${1:?用法：ios15-run.sh path/to/SpeedCam.app}"
source "$(dirname "${BASH_SOURCE[0]}")/capture-groups.sh"
configure_capture "${2:-smoke}"
if [[ "${CAPTURE_PROFILE}" == none ]]; then
  echo "本次明確略過截圖，不代表畫面驗收通過"
  exit 0
fi
BUNDLE_ID="tw.speedcammap.app"
OUT="screenshots"
mkdir -p "${OUT}"
source "$(dirname "${BASH_SOURCE[0]}")/simulator-checks.sh"

UDID=$(xcrun simctl create "iPhone 7 iOS 15" com.apple.CoreSimulator.SimDeviceType.iPhone-7 com.apple.CoreSimulator.SimRuntime.iOS-15-5)
echo "模擬器 ${UDID}"
printf '%s\n' "${UDID}" > "${OUT}/simulator-udid.txt"
xcrun simctl boot "${UDID}"
xcrun simctl bootstatus "${UDID}" -b
xcrun simctl install "${UDID}" "${APP_PATH}"
echo "App 裝得上（含最低版本 iOS 26 的 Widget Extension）"
xcrun simctl privacy "${UDID}" grant location "${BUNDLE_ID}" || true
xcrun simctl privacy "${UDID}" grant location-always "${BUNDLE_ID}" || true
xcrun simctl location "${UDID}" set 25.0300,121.5650 || true

launch_app() {
  xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" 2>/dev/null || true
  sleep 2
  xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" 2>/dev/null || true
  sleep 1
  local result
  # 地圖樣式預設「自動」會看時間切換深淺；截圖固定淺色才能互相比較（App 取第一個 -mapStyle，各步驟可另外指定）。
  result=$(xcrun simctl launch --terminate-running-process "${UDID}" "${BUNDLE_ID}" "$@" -mapStyle roads)
  echo "${result}"
  APP_PID="${result##*: }"
  if [[ ! "${APP_PID}" =~ ^[0-9]+$ ]]; then
    echo "::error::無法取得 App PID"
    return 1
  fi
}

wait_for_ui() {
  local marker="$1" output
  for ((attempt=0; attempt<60; attempt++)); do
    if ! output=$(xcrun simctl spawn "${UDID}" log show --last 3m --style compact \
      --predicate "subsystem == \"tw.speedcammap.app\" AND category == \"ui\" AND processID == ${APP_PID}" 2>&1); then
      echo "::warning::無法讀取本次 App 的畫面狀態；仍繼續截圖"
      echo "${output}"
      return 0
    fi
    if [[ "${output}" == *"${marker}"* ]]; then
      sleep 6
      return 0
    fi
    sleep 1
  done
  echo "::warning::未取得畫面狀態：${marker}；Apple 路線、搜尋或載入時間可能改變，仍繼續截圖"
  echo "${output}"
  return 0
}

shot() {
  local status=0
  assert_running "$1" || status=$?
  xcrun simctl io "${UDID}" screenshot "${OUT}/$1.png"
  if [[ ! -s "${OUT}/$1.png" ]]; then
    echo "::error::截圖沒有產生：$1"
    return 1
  fi
  echo "已截圖 $1"
  return "${status}"
}

report_crashes() {
  CRASH=$(find "${HOME}/Library/Logs/DiagnosticReports" /Library/Logs/DiagnosticReports -name "SpeedCam*.ips" -mmin -40 2>/dev/null | head -1 || true)
  if [[ -z "${CRASH}" ]]; then
    echo "沒有 SpeedCam 的閃退報告"
    return 0
  fi
  echo "::error::找到閃退報告 ${CRASH}"
  python3 - "${CRASH}" <<'PY' || head -c 6000 "${CRASH}"
import json, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
header, _, body = text.partition("\n")
report = json.loads(body)
print("exception:", json.dumps(report.get("exception"), ensure_ascii=False))
print("termination:", json.dumps(report.get("termination"), ensure_ascii=False)[:800])
images = report.get("usedImages", [])
for t in report.get("threads", []):
    if not t.get("triggered"):
        continue
    for f in t.get("frames", [])[:40]:
        img = images[f.get("imageIndex", 0)].get("name", "?") if images else "?"
        print(f"  {img:28} {f.get('symbol', '?')}  {f.get('sourceFile', '')}:{f.get('sourceLine', '')}")
PY
  return 1
}

if selected smoke || selected map; then
# 1) 一般啟動：自動巡航（CLLocationManager 定位）、MKMapView
launch_app
sleep 25
assert_running "一般啟動"
shot "ios15-01-cruise"
fi

if selected map; then
# 2) 展示模式：假軌跡以 62 km/h 往北開，會碰到照相點提醒、超速、區間倒數
launch_app -demo
sleep 22
assert_running "展示模式（接近照相點）"
shot "ios15-02-demo-camera"
sleep 12
shot "ios15-03-demo-near"
sleep 60
assert_running "展示模式（區間倒數）"
shot "ios15-04-demo-section"

launch_app -demo -speedPage
sleep 22
shot "ios15-02b-demo-speed-page"
fi

if selected smoke || selected map; then
# 3) 設定頁（NavigationView、LabeledValue，沒有 Live Activity 那一段）
launch_app -autoStartCruise NO -settings
sleep 10
assert_running "設定頁"
shot "ios15-05-settings"
fi

if selected search; then
# 4) 搜尋候選
launch_app -autoStartCruise NO -search "台北車站" -AppleLanguages "(zh-Hant-TW)" -AppleLocale zh_TW
sleep 15
assert_running "搜尋"
shot "ios15-06-search"

# 5) 搜尋壓力測試：反覆輸入、刪除約 45 秒
STRESS_START=$(date "+%Y-%m-%d %H:%M:%S")
launch_app -autoStartCruise NO -AppleLanguages "(zh-Hant-TW)" -AppleLocale zh_TW -typeSearch "台北車站"
sleep 55
assert_running "搜尋壓力測試"
shot "ios15-07-search-stress"
check_search_finished ios15 "${STRESS_START}"
fi

if selected map; then
# 6) 北宜區間：MKMapView 上畫區間
launch_app -autoStartCruise NO -mapCenter "24.905,121.695" -mapSpan 0.16
sleep 30
assert_running "區間"
shot "ios15-08-sections"

# 7) 導航預覽：汽車、紅黃牌、白牌（iOS 15 不能要求避開高速，機車應該會跳提醒）
launch_app -autoStartCruise NO -previewTo "25.0478,121.5170,台北車站"
sleep 5
shot "ios15-09-preview-place"
sleep 5
assert_running "導航預覽"
shot "ios15-10-preview-route"
sleep 14
assert_running "開始導航"
shot "ios15-11-navigation"
launch_app -autoStartCruise NO -vehicleMode motorcycleRedYellow -previewTo "24.8016,120.9717,新竹車站"
sleep 10
shot "ios15-12-preview-red-yellow"
launch_app -autoStartCruise NO -vehicleMode motorcycleWhite -previewTo "24.8016,120.9717,新竹車站"
sleep 10
assert_running "機車導航預覽"
shot "ios15-13-preview-white"
fi

if selected styles; then
# iOS 15 的 muted 參數應維持原底圖，白色路線描邊仍可用。
launch_app -autoStartCruise NO -routeStyleDemo \
  -routeLineStyle whiteCasing -mapEmphasis muted -routeComparison preview
wait_for_ui "map comparison ready mode=preview style=whiteCasing emphasis=muted legacy=true source=demo"
sleep 6
assert_running "路線描邊與淡化底圖備案"
shot "ios15-14-route-whiteCasing-muted-fallback"

launch_app -autoStartCruise NO -routeStyleDemo \
  -routeLineStyle whiteCasing -mapEmphasis muted -routeComparison navigation3D
wait_for_ui "map comparison ready mode=navigation3D style=whiteCasing emphasis=muted legacy=true source=demo"
sleep 6
shot "ios15-16-route-navigation3d-fallback"

# 道路優先／深色底圖在 iOS 15（無 MKStandardMapConfiguration）只能關地標和建物。
for map_style in roads dark; do
  launch_app -autoStartCruise NO -routeStyleDemo -mapStyle "${map_style}" -routeComparison navigation2D
  wait_for_ui "map comparison ready mode=navigation2D style=current emphasis=current legacy=true source=demo map=${map_style}"
  sleep 6
  shot "ios15-21-map-style-${map_style}-navigation2D"
done
fi

if selected map; then
launch_app -autoStartCruise NO -selectPlace "25.0478,121.5170,台北車站" \
  -AppleLanguages "(zh-Hant-TW)" -AppleLocale zh_TW
wait_for_ui "place selection ready legacy=true"
sleep 6
assert_running "地圖選點卡"
shot "ios15-15-map-selected-place"
fi

if selected gallery; then
source "$(dirname "${BASH_SOURCE[0]}")/user-camera-screenshots.sh"
capture_user_camera_edits "ios15-17-user-camera"
source "$(dirname "${BASH_SOURCE[0]}")/beep-settings-screenshots.sh"
capture_beep_settings "ios15-18-beep-interval"
source "$(dirname "${BASH_SOURCE[0]}")/saved-places-screenshots.sh"
capture_saved_places "ios15-19-saved-places"
source "$(dirname "${BASH_SOURCE[0]}")/trip-log-screenshots.sh"
capture_trip_log "ios15-20-trip-log"
source "$(dirname "${BASH_SOURCE[0]}")/ride-screenshots.sh"
capture_rides "ios15-22-ride"
source "$(dirname "${BASH_SOURCE[0]}")/speed-page-screenshots.sh"
capture_speed_page "ios15-23"
fi

xcrun simctl spawn "${UDID}" log show --last 20m --style compact \
  --predicate 'subsystem == "tw.speedcammap.app"' 2>/dev/null | grep -E "arguments|appeared|applied|opened|preview|typing|route plan|road_lines" | tail -60 || true

report_crashes
ls -la "${OUT}"
echo "iOS 15.5 測試完成，沒有閃退"

#!/usr/bin/env bash
# 編譯並執行路線實測（route-probe.swift）。
# 直接編譯 App 的 RoutePlanner 和 SpeedCamCore，測到的就是 App 實際的選路程式。
# 包成有 bundle ID 的 App 再執行，因為 MapKit 的路線規劃可能不接受沒有 bundle ID 的程式。
set -euo pipefail

MODE="${1:-plan}"
CASES="${2:-scripts/ci/route-probe-cases.json}"
OUTPUT="${3:-route-probe-results.jsonl}"
BUILD="build/route-probe"
APP="${BUILD}/RouteProbe.app"

mkdir -p "${APP}/Contents/MacOS"
cat > "${APP}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>tw.speedcam.routeprobe</string>
  <key>CFBundleName</key>
  <string>RouteProbe</string>
  <key>CFBundleExecutable</key>
  <string>RouteProbe</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
</dict>
</plist>
PLIST

swiftc -swift-version 5 -emit-library -static -emit-module -module-name SpeedCamCore \
  -emit-module-path "${BUILD}/SpeedCamCore.swiftmodule" \
  Packages/SpeedCamCore/Sources/SpeedCamCore/*.swift -o "${BUILD}/libSpeedCamCore.a"
# 多個檔案時，頂層程式碼一定要放在 main.swift
cp scripts/ci/route-probe.swift "${BUILD}/main.swift"
swiftc -swift-version 5 -I "${BUILD}" -L "${BUILD}" -lSpeedCamCore \
  "${BUILD}/main.swift" scripts/ci/request-deadline.swift \
  SpeedCam/Navigation/RoutePlanner.swift SpeedCam/Data/MapItems.swift SpeedCam/Data/LegacySupport.swift \
  -o "${APP}/Contents/MacOS/RouteProbe"
codesign --force --sign - "${APP}"

# 路名和步驟文字跟著系統語言。同一台 Mac 後面還要跑別的項目（新建的模擬器會沿用），結束時改回原本的。
OLD_LANGUAGES=$(defaults read -g AppleLanguages 2>/dev/null || true)
OLD_LOCALE=$(defaults read -g AppleLocale 2>/dev/null || true)
restore_language() {
  if [[ -n "${OLD_LANGUAGES}" ]]; then defaults write -g AppleLanguages "${OLD_LANGUAGES}"; else defaults delete -g AppleLanguages; fi
  if [[ -n "${OLD_LOCALE}" ]]; then defaults write -g AppleLocale "${OLD_LOCALE}"; else defaults delete -g AppleLocale; fi
}
trap restore_language EXIT
defaults write -g AppleLanguages -array zh-Hant-TW en
defaults write -g AppleLocale -string zh_TW
killall geod 2>/dev/null || true

COMMAND=("${APP}/Contents/MacOS/RouteProbe" "${MODE}" "${CASES}" "${OUTPUT}" SpeedCam/Resources/road_lines.json
  SpeedCam/Resources/cameras.json SpeedCam/Resources/route_hints.json SpeedCam/Resources/camera_roads.json
  -AppleLanguages '(zh-Hant-TW, en)' -AppleLocale zh_TW)
if [[ "${MODE}" == replay ]]; then
  python3 scripts/ci/run-replay.py --cases "${CASES}" --data-log "${DATA_BUILD_LOG:?必須提供同輪資料建置報告}" \
    --directory "${BUILD}" -- bash scripts/ci/exec-command.sh "${COMMAND[@]}"
else
  "${COMMAND[@]}" 2>&1 | tee "${BUILD}/probe.log"
fi

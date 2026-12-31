#!/usr/bin/env bash
# 共用工作本體；下載、驗指紋、always 診斷及 artifact 由 caller 負責。
set -euo pipefail

case "${CI_TASK:?}" in parts|ios26|ios15|ipa|probe|stress|perf-ios26|perf-ios15|perf-ios26-map|perf-ios15-map|speech-ios26|speech-ios15) ;; *) echo "::error::未知 macOS 工作"; exit 64 ;; esac
if [[ ! "${CI_LABEL:?}" =~ ^[a-z0-9-]+$ ]]; then
  echo "::error::工作名稱只能包含小寫英數字與連字號"
  exit 64
fi
EVIDENCE="build/evidence/${CI_LABEL}"
mkdir -p "${EVIDENCE}"

# 同一台 Mac 依序做完 CI_PARTS 的每一項，少要幾次機器。每項留自己的證據與結果；
# 一項失敗仍做完其他項，最後整個工作才算失敗。
if [[ "${CI_TASK}" == parts ]]; then
  FAILED=""
  for PART in ${CI_PARTS:?}; do
    TASK="${PART}"
    if [[ "${PART}" == replay-* ]]; then TASK=probe; fi
    mkdir -p "build/evidence/${PART}"
    echo "---- ${PART} 開始 $(date -u +%H:%M:%SZ) ----"
    STATUS=success
    CI_TASK="${TASK}" CI_LABEL="${PART}" PROBE_MODE=replay PROBE_CASES="scripts/ci/route-${PART}.json" \
      bash scripts/ci/macos-job.sh 2>&1 | tee "build/evidence/${PART}/run.log" || STATUS=failure
    if [[ "${STATUS}" == failure ]]; then
      FAILED+=" ${PART}"
      echo "::error::${PART} 沒有通過"
    fi
    # 下一組回放會用同樣的檔名，先收進這一項的證據
    if [[ -d build/route-probe ]]; then mv build/route-probe "build/evidence/${PART}/"; fi
    python3 scripts/ci/collect-diagnostics.py --label "${PART}" || echo "::warning::${PART} 的診斷沒有收完整"
    python3 scripts/ci/ci-results.py record --job "${PART}" --status "${STATUS}"
  done
  [[ -z "${FAILED}" ]] || exit 1
  exit 0
fi
if [[ "${ACCEPTANCE:-false}" == true && "${CAPTURE_SCENARIOS:-smoke}" == none &&
      ( "${CI_TASK}" == ios26 || "${CI_TASK}" == ios15 ) ]]; then
  echo "::error::完整驗收不能略過 iOS 截圖"
  exit 64
fi

if [[ "${CI_TASK}" == probe ]]; then
  case "${PROBE_MODE:?}" in plan|compare|replay) ;; *) echo "::error::未知路線模式"; exit 64 ;; esac
  python3 - "${PROBE_CASES:?}" <<'PY'
from pathlib import Path
import sys
root = Path("scripts/ci").resolve()
path = Path(sys.argv[1]).resolve()
if not path.is_relative_to(root) or path.suffix != ".json" or not path.is_file():
    raise SystemExit("案例必須是 scripts/ci 內既存的 JSON")
PY
  export DATA_BUILD_LOG="build/ci-data/data-build.log"
  bash scripts/ci/route-probe.sh "${PROBE_MODE}" "${PROBE_CASES}" build/route-probe/results.jsonl
  exit 0
fi

bash scripts/ci/install-xcodegen.sh build/tools
export PATH="${PWD}/build/tools/xcodegen/bin:${PATH}"
xcodegen generate

# 模擬器開機要兩分多鐘，剛開機時整台機器又特別忙；先在背景開機，和建置重疊。
# 要等工具裝好才開：2026-12-31 同時進行時，平常 7 秒的 brew 變成 200 秒。
# 只是為了省時間：這裡開不起來就算了，screenshots.sh 會再開一次，真的不行由它報錯
if [[ "${CI_TASK}" == ios26 && "${CAPTURE_SCENARIOS:-smoke}" != none ]]; then
  if SIMULATOR=$(bash scripts/ci/pick-iphone.sh); then
    xcrun simctl boot "${SIMULATOR}" > "${EVIDENCE}/simulator-boot.log" 2>&1 &
  else
    echo "::warning::還找不到模擬器，等建置完再開機"
  fi
fi

# iOS 15.5 模擬器要下載 5 GB 再解開，也和建置重疊；用到的時候才等它做完
RUNTIME_LOG="${EVIDENCE}/ios15-runtime.log"
if [[ "${CI_TASK}" == ios15 || "${CI_TASK}" == perf-ios15* || "${CI_TASK}" == speech-ios15 ]]; then
  bash scripts/ci/install-ios15-runtime.sh > "${RUNTIME_LOG}" 2>&1 &
  RUNTIME=$!
fi
wait_for_ios15() {
  local code=0
  wait "${RUNTIME}" || code=$?
  cat "${RUNTIME_LOG}"
  return "${code}"
}

CONFIGURATION=Debug
SDK=iphonesimulator
DESTINATION='generic/platform=iOS Simulator'
if [[ "${CI_TASK}" == ios15 || "${CI_TASK}" == ipa || "${CI_TASK}" == perf-* || "${CI_TASK}" == speech-* ]]; then CONFIGURATION=Release; fi
if [[ "${CI_TASK}" == ipa ]]; then SDK=iphoneos; DESTINATION='generic/platform=iOS'; fi
COMMAND=(xcodebuild -project SpeedCam.xcodeproj -scheme SpeedCam -configuration "${CONFIGURATION}"
  -sdk "${SDK}" -destination "${DESTINATION}" -derivedDataPath build
  -resultBundlePath "${EVIDENCE}/build.xcresult" CODE_SIGNING_ALLOWED=NO)
if [[ "${CI_TASK}" == ipa ]]; then COMMAND+=(CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=); fi
"${COMMAND[@]}" build 2>&1 | tee "${EVIDENCE}/build.log"
APP_PATH="build/Build/Products/${CONFIGURATION}-${SDK}/SpeedCam.app"

case "${CI_TASK}" in
  ios26)
    bash scripts/ci/screenshots.sh "${APP_PATH}" "${CAPTURE_SCENARIOS:-smoke}"
    ;;
  ios15)
    bash scripts/ci/check-min-os.sh "${APP_PATH}"
    wait_for_ios15
    bash scripts/ci/ios15-run.sh "${APP_PATH}" "${CAPTURE_SCENARIOS:-smoke}"
    ;;
  stress)
    bash scripts/ci/search-stress.sh "${APP_PATH}" "${STRESS_RUNS:-3}"
    ;;
  perf-*)
    PERF_SYSTEM="${CI_TASK#perf-}"; PERF_SYSTEM="${PERF_SYSTEM%-map}"
    if [[ "${PERF_SYSTEM}" == ios15 ]]; then wait_for_ios15; fi
    python3 scripts/ci/performance.py --system "${PERF_SYSTEM}" --app "${APP_PATH}" --output "${EVIDENCE}/performance" \
      --set "$([[ "${CI_TASK}" == *-map ]] && echo map || echo full)"
    ;;
  speech-*)
    if [[ "${CI_TASK}" == speech-ios15 ]]; then wait_for_ios15; fi
    python3 scripts/ci/speech-check.py --system "${CI_TASK#speech-}" --app "${APP_PATH}" --output "${EVIDENCE}/speech.log"
    ;;
  ipa)
    mkdir -p build/ipa/Payload
    cp -R "${APP_PATH}" build/ipa/Payload/
    bash scripts/ci/check-bundle-names.sh build/ipa/Payload/SpeedCam.app
    bash scripts/ci/check-min-os.sh build/ipa/Payload/SpeedCam.app
    python3 scripts/ci/data-bundle.py verify --commit "${COMMIT:?}" --manifest-sha "${MANIFEST_SHA:?}" \
      --release --app-data build/ipa/Payload/SpeedCam.app/cameras.json
    (cd build/ipa && zip -qry SpeedCam.ipa Payload)
    python3 scripts/ci/data-bundle.py verify --commit "${COMMIT}" --manifest-sha "${MANIFEST_SHA}" \
      --ipa build/ipa/SpeedCam.ipa
    cp build/ipa/SpeedCam.manifest.json "${EVIDENCE}/ipa-manifest.json"
    ;;
esac

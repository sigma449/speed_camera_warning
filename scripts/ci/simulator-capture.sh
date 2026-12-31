#!/usr/bin/env bash
# 兩版截圖入口共用：啟動 App、等它有畫面、拍照（判斷與證據見 launch-check.py）。
# 要先有 UDID、BUNDLE_ID、OUT，並引入 simulator-checks.sh。
LAUNCH_DIR="${OUT}/launch"
LAUNCH_CHECK="$(dirname "${BASH_SOURCE[0]}")/launch-check.py"
mkdir -p "${LAUNCH_DIR}"

# 巡航中的 App 被結束後，iOS 會在背景把它重新叫起來（背景定位）；這時直接 launch 只會把背景那個帶到前景，
# 啟動參數不會生效。所以：
# - 每次啟動前先結束兩次（中間等一下，把背景重新叫起來的那個也結束）
# - 不需要巡航的截圖加上「-autoStartCruise NO」，就不會再被背景叫起來；前一次是這樣開的預覽頁時，
#   直接換成新的，不必結束兩次（每張省約 4 秒，兩版各約 150 張）
# App 有畫面才回來，之後的 sleep 都從有畫面起算；太慢就留下證據、重新啟動，三次都不行就失敗。
# 萬一還是用到背景叫起來的那個，它沒有收到參數，也不會留下畫面記號，一樣會重新啟動。
# 要留 App 的錯誤輸出時設 APP_STDERR（完整路徑）。
launch_app() {
  local attempt result
  for attempt in 1 2 3; do
    if [[ "${LAST_LAUNCH:-}" != "-autoStartCruise NO -gallery"* ]]; then
      xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" 2>/dev/null || true
      sleep 2
      xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" 2>/dev/null || true
      sleep 1
    fi
    LAST_LAUNCH=""
    rm -f "${LAUNCH_DIR}/first-screen"
    # 地圖樣式預設「自動」會看時間切換深淺；截圖固定淺色才能互相比較（App 取第一個 -mapStyle，各步驟可另外指定）。
    result=$(SIMCTL_CHILD_SPEEDCAM_FIRST_SCREEN="${PWD}/${LAUNCH_DIR}/first-screen" \
      xcrun simctl launch --terminate-running-process ${APP_STDERR:+"--stderr=${APP_STDERR}"} \
      "${UDID}" "${BUNDLE_ID}" "$@" -mapStyle roads)
    echo "${result}"
    APP_PID="${result##*: }"
    if [[ ! "${APP_PID}" =~ ^[0-9]+$ ]]; then
      echo "::error::無法取得 App PID"
      return 1
    fi
    if python3 "${LAUNCH_CHECK}" wait "${LAUNCH_DIR}" "${APP_PID}" "${UDID}" --arguments="$*"; then
      LAST_LAUNCH="$*"
      return 0
    fi
  done
  echo "::error::App 啟動三次都沒有及時出現畫面；證據在 ${LAUNCH_DIR}"
  return 1
}

# 先拍再查程序：拍完還是同一個程序，拍的當下就一定活著。這道指令自己可能晚十幾秒，
# 所以會往前走的畫面（展示開車、導航預覽）要用 -demoStop、-previewHold 停住再拍，不能算秒數。
shot() {
  xcrun simctl io "${UDID}" screenshot "${OUT}/$1.png"
  if [[ ! -s "${OUT}/$1.png" ]]; then
    echo "::error::截圖沒有產生：$1"
    return 1
  fi
  assert_running "$1" || return 1
  if ! python3 "${LAUNCH_CHECK}" picture "${OUT}/$1.png"; then
    echo "::error::「$1」整片空白，或無法判定"
    return 1
  fi
  echo "已截圖 $1"
}

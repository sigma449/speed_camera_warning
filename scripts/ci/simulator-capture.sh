#!/usr/bin/env bash
# 兩版截圖入口共用：啟動 App、拍照，並確認拍的時候 App 已經有畫面（見 launch-check.py）。
# 要先有 UDID、BUNDLE_ID、OUT，並引入 simulator-checks.sh。
LAUNCH_DIR="${OUT}/launch"
LAUNCH_CHECK="$(dirname "${BASH_SOURCE[0]}")/launch-check.py"
mkdir -p "${LAUNCH_DIR}"

# 巡航中的 App 被結束後，iOS 會在背景把它重新叫起來（背景定位）；這時直接 launch 只會把背景那個帶到前景，
# 啟動參數不會生效。所以：
# - 每次啟動前先結束兩次（中間等一下，把背景重新叫起來的那個也結束）
# - 不需要巡航的截圖加上「-autoStartCruise NO」，就不會再被背景叫起來
launch_app() {
  LAUNCH_ARGS=("$@")
  xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" 2>/dev/null || true
  sleep 2
  xcrun simctl terminate "${UDID}" "${BUNDLE_ID}" 2>/dev/null || true
  sleep 1
  rm -f "${LAUNCH_DIR}/first-screen"
  local result
  # 地圖樣式預設「自動」會看時間切換深淺；截圖固定淺色才能互相比較（App 取第一個 -mapStyle，各步驟可另外指定）。
  result=$(SIMCTL_CHILD_SPEEDCAM_FIRST_SCREEN="${PWD}/${LAUNCH_DIR}/first-screen" \
    xcrun simctl launch --terminate-running-process "${UDID}" "${BUNDLE_ID}" "$@" -mapStyle roads)
  echo > "${LAUNCH_DIR}/launched"
  echo "${result}"
  APP_PID="${result##*: }"
  if [[ ! "${APP_PID}" =~ ^[0-9]+$ ]]; then
    echo "::error::無法取得 App PID"
    return 1
  fi
  UNCHECKED_PID="${APP_PID}"
}

# 正常啟動時拍的時間和以前一樣，檢查都在拍完之後。App 還沒有畫面就收集證據、用同樣參數重新啟動、
# 等同樣久再拍，所以有先後順序的截圖（例如導航預覽）也對得上；三次都不行就失敗。
shot() {
  local name="$1" attempt status waited
  for attempt in 1 2 3; do
    status=0
    echo > "${LAUNCH_DIR}/asked"
    assert_running "${name}" || status=$?
    echo > "${LAUNCH_DIR}/shot"
    xcrun simctl io "${UDID}" screenshot "${OUT}/${name}.png"
    if [[ ! -s "${OUT}/${name}.png" ]]; then
      echo "::error::截圖沒有產生：${name}"
      return 1
    fi
    # 同一次啟動只查第一張；搜尋壓測不用 launch_app 啟動，另有完成檢查。
    if [[ "${status}" -eq 0 && "${UNCHECKED_PID:-}" == "${APP_PID}" ]]; then
      waited=$(python3 "${LAUNCH_CHECK}" verify "${LAUNCH_DIR}" "${APP_PID}" "${OUT}/${name}.png") || status=$?
      if [[ "${status}" -eq 3 ]]; then
        mv "${OUT}/${name}.png" "${LAUNCH_DIR}/${name}-${attempt}.png"
        python3 "${LAUNCH_CHECK}" investigate "${LAUNCH_DIR}" "${APP_PID}" "${LAUNCH_DIR}/${name}-${attempt}.png" \
          --udid "${UDID}" || echo "::warning::無法收集「${name}」的啟動證據"
        if [[ "${attempt}" -lt 3 ]]; then
          launch_app ${LAUNCH_ARGS[@]+"${LAUNCH_ARGS[@]}"} || return $?
          sleep "${waited}"
        fi
        continue
      elif [[ "${status}" -ne 0 ]]; then
        echo "::error::無法判定「${name}」拍的時候 App 有沒有畫面"
        return "${status}"
      fi
      UNCHECKED_PID=""
    fi
    echo "已截圖 ${name}"
    return "${status}"
  done
  echo "::error::「${name}」啟動三次，拍的時候 App 都沒有正常畫面；證據在 ${LAUNCH_DIR}"
  return 1
}

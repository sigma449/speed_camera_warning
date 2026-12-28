#!/usr/bin/env bash
# 行車紀錄示例只用記憶體，不啟動巡航。
capture_trip_log() {
  local prefix="$1" text scenario size
  for text in normal large-text; do
    size=large
    if [[ "${text}" == large-text ]]; then size=accessibility-large; fi
    if ! xcrun simctl ui "${UDID}" content_size "${size}"; then
      echo "::error::無法設定行車紀錄截圖的文字大小：${size}"
      return 1
    fi
    # settings：設定主畫面上的開關（2026-12-28 從子畫面移上來）
    for scenario in list empty recording settings; do
      launch_app -autoStartCruise NO -gallery -galleryTripLog "${scenario}"
      sleep 3
      shot "${prefix}-${scenario}-${text}-375"
    done
  done
  if ! xcrun simctl ui "${UDID}" content_size large; then
    echo "::error::無法還原文字大小"
    return 1
  fi
}

#!/usr/bin/env bash
# 路線記錄（使用者按「記錄」）示例只用記憶體，不啟動巡航。
capture_rides() {
  local prefix="$1" text scenario size
  for text in normal large-text; do
    size=large
    if [[ "${text}" == large-text ]]; then size=accessibility-large; fi
    if ! xcrun simctl ui "${UDID}" content_size "${size}"; then
      echo "::error::無法設定路線記錄截圖的文字大小：${size}"
      return 1
    fi
    for scenario in button recording summary list empty; do
      launch_app -autoStartCruise NO -gallery -galleryRide "${scenario}"
      sleep 3
      shot "${prefix}-${scenario}-${text}-375"
    done
  done
  if ! xcrun simctl ui "${UDID}" content_size large; then
    echo "::error::無法還原文字大小"
    return 1
  fi
}

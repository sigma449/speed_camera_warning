#!/usr/bin/env bash
# 測速頁與底部操作區使用記憶體示例，不啟動巡航。
capture_speed_page() (
  local prefix="$1" text scenario size
  local -a scenarios
  trap '
    if ! xcrun simctl ui "${UDID}" content_size large; then
      echo "::error::無法還原測速頁截圖的文字大小"
      exit 1
    fi
  ' EXIT
  for text in normal large-text; do
    if [[ "${text}" == normal ]]; then
      size=large
      scenarios=(cruise camera overspeed section section-fast zero approach tech stopped)
    else
      size=accessibility-large
      scenarios=(camera section-fast stopped)
    fi
    if ! xcrun simctl ui "${UDID}" content_size "${size}"; then
      echo "::error::無法設定測速頁截圖的文字大小：${size}"
      return 1
    fi
    for scenario in "${scenarios[@]}"; do
      launch_app -autoStartCruise NO -gallery -gallerySpeedPage "${scenario}"
      sleep 3
      shot "${prefix}-speed-${scenario}-${text}-375"
    done
    for scenario in idle more; do
      launch_app -autoStartCruise NO -gallery -galleryControls "${scenario}"
      sleep 3
      shot "${prefix}-controls-${scenario}-${text}-375"
    done
  done
)

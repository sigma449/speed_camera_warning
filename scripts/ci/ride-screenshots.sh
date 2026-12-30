#!/usr/bin/env bash
# 路線記錄（使用者按「記錄」）示例只用記憶體，不啟動巡航。
capture_rides() {
  local prefix="$1" text scenario size leans replays
  for text in normal large-text; do
    size=large
    if [[ "${text}" == large-text ]]; then size=accessibility-large; fi
    if ! xcrun simctl ui "${UDID}" content_size "${size}"; then
      echo "::error::無法設定路線記錄截圖的文字大小：${size}"
      return 1
    fi
    for scenario in recording summary list empty settings; do
      launch_app -autoStartCruise NO -gallery -galleryRide "${scenario}"
      sleep 3
      shot "${prefix}-${scenario}-${text}-375"
    done
    # 快速道路・高架（2026-12-22）：捲到該區塊拍分色／整條藍色／只用 GPS／點一段放大／深色地圖／計算中／沒有走
    for scenario in summary summary-blue summary-gps summary-selected summary-dark summary-computing summary-none; do
      launch_app -autoStartCruise NO -gallery -galleryRide "${scenario}" -galleryMiddle
      sleep 3
      shot "${prefix}-${scenario}-middle-${text}-375"
    done
    # 最大傾角（2026-12-28）：捲到該區塊拍固定／點右彎／口袋且點左彎／部分在口袋／只有一側／沒有彎／計算中；
    # 放大字只拍字最多的兩種
    leans=(lean lean-selected lean-pocket lean-mixed lean-one-side lean-none lean-computing)
    if [[ "${text}" == large-text ]]; then leans=(lean-pocket lean-mixed); fi
    for scenario in "${leans[@]}"; do
      launch_app -autoStartCruise NO -gallery -galleryRide "${scenario}" -galleryMiddle
      sleep 3
      shot "${prefix}-${scenario}-middle-${text}-375"
    done
    # 回放（2026-12-30）：播到一半／最快／右彎／口袋估計／汽車／收不到定位／深色地圖；放大字只拍字最多的一種
    replays=(replay replay-fast replay-right replay-pocket replay-car replay-tunnel replay-dark)
    if [[ "${text}" == large-text ]]; then replays=(replay-pocket); fi
    for scenario in "${replays[@]}"; do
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

#!/usr/bin/env bash
# 測速頁與底部操作區使用記憶體示例，不啟動巡航。
capture_speed_page() (
  local prefix="$1" text scenario size motion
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
      scenarios=(cruise parked camera overspeed section section-fast zero approach tech stopped motion-settings)
    else
      size=accessibility-large
      scenarios=(camera section-fast stopped motion-settings)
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
    if [[ "${text}" == normal ]]; then
      # 每種動畫隔一秒拍兩張，比對才知道真的在動；區間的文字最多又有速限牌，順便看會不會疊到。
      for motion in road sides stars off; do
        launch_app -autoStartCruise NO -gallery -gallerySpeedPage section -speedMotion "${motion}"
        sleep 3
        shot "${prefix}-motion-${motion}-normal-375"
        sleep 1
        shot "${prefix}-motion-${motion}-later-normal-375"
      done
    fi
  done
)

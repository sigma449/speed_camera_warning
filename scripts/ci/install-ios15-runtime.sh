#!/usr/bin/env bash
# 安裝 iOS 15.5 模擬器（Apple 官方 CDN，不用登入）。
# 這是舊格式的安裝包，預設會裝到 Xcode 裡面，所以直接解開、放到 CoreSimulator 的位置。
# 2026-12-31 前是改掉安裝位置、重新打包再安裝，5 GB 多寫兩次，要 6 分鐘。
set -euo pipefail

URL="https://devimages-cdn.apple.com/downloads/xcode/simulators/com.apple.pkg.iPhoneSimulatorSDK15_5-15.5.1.1653527639.dmg"
DESTINATION="/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 15.5.simruntime"
WORK="${RUNNER_TEMP:-/tmp}/ios15-runtime"
MOUNT="${WORK}/mount"

mkdir -p "${WORK}" "${MOUNT}"
echo "下載 iOS 15.5 模擬器"
curl -fsSL --retry 3 -o "${WORK}/runtime.dmg" "${URL}"
ls -lh "${WORK}/runtime.dmg"

hdiutil attach "${WORK}/runtime.dmg" -mountpoint "${MOUNT}" -nobrowse -quiet
PKG=$(ls "${MOUNT}"/*.pkg | head -1)
echo "安裝包：${PKG}"

pkgutil --expand-full "${PKG}" "${WORK}/expanded"
echo "已解開：$(ls "${WORK}/expanded/Payload" | tr '\n' ' ')"
[[ -f "${WORK}/expanded/Payload/Contents/Info.plist" ]] || { echo "::error::安裝包的內容和預期不同"; exit 1; }
sudo chown -R root:wheel "${WORK}/expanded/Payload"
sudo mkdir -p "$(dirname "${DESTINATION}")"
sudo mv "${WORK}/expanded/Payload" "${DESTINATION}"
echo "已放到 ${DESTINATION}"
hdiutil detach "${MOUNT}" -quiet || true
rm -f "${WORK}/runtime.dmg"

# CoreSimulator 要一點時間才會發現新的版本
# pipefail 下不用「| grep -q」：grep 提早結束會讓 simctl 收到 SIGPIPE 而誤判失敗，先存再比
for _ in $(seq 1 30); do
  runtimes=$(xcrun simctl list runtimes || true)   # CoreSimulator 還在載入時可能暫時失敗，繼續等
  if [[ "${runtimes}" == *"iOS 15.5"* ]]; then break; fi
  sleep 5
done
runtimes=$(xcrun simctl list runtimes)
echo "${runtimes}"
[[ "${runtimes}" == *"iOS 15.5"* ]] || { echo "::error::安裝後找不到 iOS 15.5 模擬器"; exit 1; }

#!/usr/bin/env bash
# 準備 XcodeGen：用官方編好的版本並核對指紋；抓不到、對不上或不能執行才用 brew。
# Intel 機器的 brew 沒有現成檔，要自己編譯 8 分多鐘（2026-12-31）。
# 換版本時兩個值一起改，指紋在 https://github.com/yonaskolb/XcodeGen/releases 每個檔案旁邊。
set -euo pipefail

VERSION=2.49.1
SHA256=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
DIRECTORY="${1:?要放的資料夾}"

if "${DIRECTORY}/xcodegen/bin/xcodegen" --version 2>/dev/null; then exit 0; fi
rm -rf "${DIRECTORY}"
mkdir -p "${DIRECTORY}"
if curl -fsSL --retry 2 --max-time 60 -o "${DIRECTORY}/xcodegen.zip" \
     "https://github.com/yonaskolb/XcodeGen/releases/download/${VERSION}/xcodegen.zip" &&
   echo "${SHA256}  ${DIRECTORY}/xcodegen.zip" | shasum -a 256 -c - &&
   unzip -q "${DIRECTORY}/xcodegen.zip" -d "${DIRECTORY}" &&
   "${DIRECTORY}/xcodegen/bin/xcodegen" --version; then
  exit 0
fi
echo "::warning::XcodeGen 官方檔不能用，改用 brew 安裝"
rm -rf "${DIRECTORY}"
brew install --quiet xcodegen

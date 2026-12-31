#!/usr/bin/env bash
# 印出一台可用的 iPhone 模擬器編號（iOS 26 以上，版本最新的）。
set -euo pipefail

UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys, re
data = json.load(sys.stdin)["devices"]
best = None
for runtime, devices in data.items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m:
        continue
    ver = (int(m.group(1)), int(m.group(2)))
    if ver < (26, 0):
        continue
    for d in devices:
        if d["name"].startswith("iPhone") and "Pro Max" not in d["name"]:
            if best is None or ver > best[0]:
                best = (ver, d["udid"], d["name"])
if best:
    print(best[1])
')
if [[ -z "${UDID}" ]]; then
  echo "::error::找不到 iOS 26 以上的 iPhone 模擬器" >&2
  xcrun simctl list devices available >&2
  exit 1
fi
echo "${UDID}"

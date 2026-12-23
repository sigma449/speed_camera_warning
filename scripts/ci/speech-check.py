"""在模擬器上跑 App 的 -speechProbe，確認插播的緊急語音有依序念完。

只看系統回報的念完／取消，不錄音，所以不能證明實機聽起來如何。
"""
import argparse
import re
import sys
import time
from collections import Counter
from datetime import datetime, timedelta
from pathlib import Path

PREDICATE = 'subsystem == "tw.speedcammap.app" AND category == "speech"'
# 每輪開始後幾秒插播，要和 SpeechProbe.swift 相同
WAITS = [1.0, 1.3, 1.6, 2.0, 2.5]
# App 最多等舊語音 1 秒，另外留 1 秒給模擬器的排程誤差
STOP_LIMIT = 2.0


def rounds(log):
    """每一輪插播回報了什麼，時間是插播後幾秒。kind 是 app（正式寫法）或 immediate（不等舊語音停下來的對照組）。"""
    result, seen = [], Counter()
    for line in log.splitlines():
        stamp = re.match(r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}", line)
        if not stamp:
            continue
        at = datetime.fromisoformat(stamp[0])
        if match := re.search(r"round (app|immediate) (\d+) (\d+) (\d+) (\d+)$", line):
            interrupted = at + timedelta(seconds=WAITS[seen[match[1]]])
            seen[match[1]] += 1
            result.append({"kind": match[1], "lengths": [int(n) for n in match.groups()[1:]], "events": []})
        elif result and (match := re.search(r" (finished|cancelled) (\d+)$", line)):
            result[-1]["events"].append((match[1], int(match[2]), round((at - interrupted).total_seconds(), 2)))
    return result


def problems(item):
    speaking, queued, critical, section = item["lengths"]
    finished = [count for event, count, _ in item["events"] if event == "finished"]
    # iOS 26 在字尾切斷也回報 finished，不能看名稱，要看插播後多久停下來
    stopped = next((after for _, count, after in item["events"] if count == speaking), None)
    found = []
    if [count for count in finished if count in (critical, section)] != [critical, section]:
        found.append("緊急語音沒有依序念完")
    if stopped is None or stopped > STOP_LIMIT:
        found.append("舊語音沒有及時停下來")
    elif stopped < 0:
        found.append("插播前就念完了，沒有測到插播")
    if queued in finished:
        found.append("排隊中的舊語音仍然念出來")
    return found


def main():
    from performance import Simulator, wait_until_quiet

    parser = argparse.ArgumentParser()
    parser.add_argument("--system", choices=["ios26", "ios15"], required=True)
    parser.add_argument("--app", required=True)
    parser.add_argument("--output", type=Path, required=True)
    options = parser.parse_args()
    device = Simulator(options.system, options.app)
    Path("screenshots").mkdir(exist_ok=True)
    Path("screenshots/simulator-udid.txt").write_text(device.udid, encoding="utf-8")
    wait_until_quiet(300)
    device.launch(["-autoStartCruise", "NO", "-speechProbe"])
    log = ""
    for _ in range(24):
        time.sleep(10)
        log = device.simctl("spawn", "log", "show", "--last", "6m", "--style", "compact", "--predicate", PREDICATE)
        if "probe done" in log:
            break
    options.output.write_text(log, encoding="utf-8")
    print(log)
    results = rounds(log)
    failed = "probe done" not in log or not any(item["kind"] == "app" for item in results)
    if failed:
        print("::error::插播測試沒有跑完")
    for item in results:
        found = problems(item)
        name = "正式寫法" if item["kind"] == "app" else "對照（不等就送）"
        print(f"{device.name}｜{name}：{'、'.join(found) or '緊急語音依序念完'}｜{item['events']}")
        if found and item["kind"] == "app":
            failed = True
            print(f"::error::{'、'.join(found)}")
    sys.exit(failed)


if __name__ == "__main__":
    main()

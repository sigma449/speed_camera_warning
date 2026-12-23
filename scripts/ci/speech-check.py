"""在模擬器上跑 App 的 -speechProbe，確認插播的緊急語音有依序念完。

只看系統回報的念完／取消，不錄音，所以不能證明實機聽起來如何。
"""
import argparse
import re
import sys
import time
from pathlib import Path

PREDICATE = 'subsystem == "tw.speedcammap.app" AND category == "speech"'


def rounds(log):
    """每一輪插播回報了什麼。kind 是 app（正式寫法）或 immediate（不等舊語音停下來的對照組）。"""
    result = []
    for line in log.splitlines():
        if match := re.search(r"round (app|immediate) (\d+) (\d+) (\d+) (\d+)$", line):
            result.append({"kind": match[1], "lengths": [int(n) for n in match.groups()[1:]], "events": []})
        elif result and (match := re.search(r" (finished|cancelled) (\d+)$", line)):
            result[-1]["events"].append((match[1], int(match[2])))
    return result


def problems(item):
    speaking, queued, critical, section = item["lengths"]
    finished = [count for event, count in item["events"] if event == "finished"]
    found = []
    if [count for count in finished if count in (critical, section)] != [critical, section]:
        found.append("緊急語音沒有依序念完")
    if speaking in finished or queued in finished:
        found.append("被插播的舊語音仍然念完")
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

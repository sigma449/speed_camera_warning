"""在模擬器上跑 App 的 -speechProbe，確認插播的緊急語音有依序念完。

只看系統回報的念完／取消，不錄音，所以不能證明實機聽起來如何。
"""
import argparse
import re
import sys
import time
from datetime import datetime
from pathlib import Path

PREDICATE = 'subsystem == "tw.speedcammap.app" AND category == "speech"'
# 情境名稱和 SpeechProbe.swift 相同；對照組只印結果，不影響通過與否
CHECKED = ("app", "cutoff", "restart")
CONTROLS = ("reuseWord", "reuseCut")
# 剛開 App 的第一次插播最容易出事，另外重開好幾次
COLD = ("cutoff", "app", "restart", "reuseCut") * 5
# App 最多等舊語音 1 秒，另外留 1 秒給模擬器的排程誤差
STOP_LIMIT = 2.0
# 等 1 秒再念完兩句約 5 秒，剛開機的模擬器第一次念要 6.5 秒；卡住的要等 App 在第 10 秒停掉才回報
FINISH_LIMIT = 9.0


def rounds(log):
    """每一輪插播回報了什麼，時間是插播後幾秒。"""
    result = []
    for line in log.splitlines():
        stamp = re.match(r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}", line)
        message = line.rsplit("speech] ", 1)[-1].strip()
        if not stamp:
            continue
        at = datetime.fromisoformat(stamp[0])
        if match := re.fullmatch(r"round (\w+) (\d+) (\d+) (\d+) (\d+)", message):
            result.append({"kind": match[1], "lengths": [int(n) for n in match.groups()[1:]], "start": None, "raw": []})
        elif result and message == "interrupt":
            result[-1]["start"] = at
        elif result and (match := re.fullmatch(r"(finished|cancelled) (\d+)", message)):
            result[-1]["raw"].append((match[1], int(match[2]), at))
        elif result and message == "session off" and result[-1]["start"]:
            # 插播前就關的不算（restart 會先停止）；常在同一毫秒，要看先後順序，不能比時間
            result[-1]["raw"].append((message, 0, at))
    for item in result:
        start, raw = item.pop("start"), item.pop("raw")
        item["events"] = [(name, count, round((at - start).total_seconds(), 2)) for name, count, at in raw] if start else []
    return result


def problems(item):
    speaking, queued, critical, section = item["lengths"]
    urgent = [(count, after) for name, count, after in item["events"] if name == "finished" and count in (critical, section)]
    # iOS 26 切斷的句子也回報 finished，不能看名稱，要看插播後多久停下來
    stopped = next((after for _, count, after in item["events"] if count == speaking), None)
    found = []
    if [count for count, _ in urgent] != [critical, section]:
        found.append("緊急語音沒有依序念完")
    elif urgent[-1][1] > FINISH_LIMIT:
        found.append("緊急語音太晚念完")
    if stopped is None or stopped > STOP_LIMIT:
        found.append("舊語音沒有及時停下來")
    elif stopped < 0:
        found.append("插播前就念完了，沒有測到插播")
    if any(name == "finished" and count == queued for name, count, _ in item["events"]):
        found.append("排隊中的舊語音仍然念出來")
    if urgent and any(name == "session off" and 0 <= after < urgent[-1][1] for name, _, after in item["events"]):
        found.append("還沒念完就關掉音訊")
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
    log, launches = "", ("all", *COLD)
    for done, scenario in enumerate(launches, 1):
        device.launch(["-autoStartCruise", "NO", "-speechProbe", scenario])
        deadline = time.monotonic() + (300 if scenario == "all" else 90)
        while log.count("probe done") < done and time.monotonic() < deadline:
            time.sleep(5)
            log = device.simctl("spawn", "log", "show", "--last", "30m", "--style", "compact", "--predicate", PREDICATE)
        if log.count("probe done") < done:
            break
    options.output.write_text(log, encoding="utf-8")
    failed = log.count("probe done") < len(launches)
    if failed:
        print("::error::插播測試沒有跑完")
    for item in rounds(log):
        found = problems(item)
        print(f"{device.name}｜{item['kind']}：{'、'.join(found) or '緊急語音依序念完'}｜{item['events']}")
        if found and item["kind"] in CHECKED:
            failed = True
            print(f"::error::{item['kind']}：{'、'.join(found)}")
    sys.exit(failed)


if __name__ == "__main__":
    main()

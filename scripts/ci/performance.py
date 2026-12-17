"""在模擬器上量 App 的 CPU 與記憶體。

模擬器的 App 是 Mac 上的一般程序，直接讀核心記錄的累計 CPU 時間與 footprint（和 Xcode 記憶體儀表同一個數字）。
CPU 百分比以一個核心為 100%，是 CI 機器的值，只能互相比較、找異常成長，不能換算成 iPhone 的耗電或發熱。
"""
import argparse
import ctypes
import json
import math
import os
import re
import subprocess
import sys
import time
from pathlib import Path

BUNDLE = "tw.speedcammap.app"
SPEED = 22  # 公尺／秒，約 79 km/h；走速限 80 以上的區間，不會超速
SETTLE = 25
STEP = 2
MB = 1024 * 1024

# 名稱、說明、啟動參數、是否移動、量幾秒、是否做洩漏檢查
SCENARIOS = [
    ("first-launch", "第一次啟動（含區間貼路）", [], True, 150, False),
    ("map-idle", "地圖，沒巡航、靜止", ["-autoStartCruise", "NO"], False, 60, False),
    ("map-cruise", "地圖巡航", [], True, 60, False),
    ("navigation", "導航", ["-previewTo", "{end},路線終點"], True, 60, False),
    ("speed-off", "測速頁，動畫關閉", ["-speedPage", "-speedMotion", "off"], True, 60, False),
    ("speed-road", "測速頁，路面標線", ["-speedPage", "-speedMotion", "road"], True, 60, False),
    ("speed-sides", "測速頁，兩側白點", ["-speedPage", "-speedMotion", "sides"], True, 60, False),
    ("speed-stars", "測速頁，星空", ["-speedPage", "-speedMotion", "stars"], True, 60, False),
    ("speed-parked", "測速頁，停車（路面標線）", ["-speedPage", "-speedMotion", "road"], False, 60, False),
    ("speed-background", "測速頁巡航中切到別的 App", ["-speedPage", "-speedMotion", "road"], True, 60, False),
    ("long-map", "地圖巡航 7 分鐘", [], True, 420, True),
    ("long-speed", "測速頁路面標線 7 分鐘", ["-speedPage", "-speedMotion", "road"], True, 420, True),
    ("long-switch", "每 5 秒切換測速頁／地圖", ["-switchPages", "5"], True, 420, True),
]

USAGE_FIELDS = """user system idle_wakeups interrupt_wakeups pageins wired resident footprint start exit
child_user child_system child_idle child_interrupt child_pageins child_elapsed disk_read disk_written
qos_default qos_maintenance qos_background qos_utility qos_legacy qos_initiated qos_interactive billed serviced
logical_writes footprint_peak instructions cycles billed_energy serviced_energy interval_peak runnable""".split()


class Usage(ctypes.Structure):
    """sys/resource.h 的 rusage_info_v4。"""
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in USAGE_FIELDS]


def usage(pid):
    info = Usage()
    library = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    if library.proc_pid_rusage(int(pid), 4, ctypes.byref(info)) != 0:
        raise RuntimeError(f"程序 {pid} 已結束或無法讀取：{os.strerror(ctypes.get_errno())}")
    return info


def seconds_per_tick():
    """CPU 時間的單位依機型不同；燒一小段 CPU，拿自己的 getrusage 對出來。"""
    import resource  # 只有 Mac／Linux 有；測試在 Windows 也要能載入本檔

    def mine():
        own = resource.getrusage(resource.RUSAGE_SELF)
        info = usage(os.getpid())
        return own.ru_utime + own.ru_stime, info.user + info.system
    before = mine()
    deadline = time.monotonic() + 1
    while time.monotonic() < deadline:
        math.sqrt(2)
    after = mine()
    return (after[0] - before[0]) / (after[1] - before[1])


def meters(a, b):
    return math.hypot((b[0] - a[0]) * 111_320, (b[1] - a[1]) * 111_320 * math.cos(math.radians(a[0])))


def driving_route(database):
    """最長的高速區間路形，前面加 1 公里直線：會經過預告、進入區間與倒數。"""
    paths = [s["path"] for s in database["sections"] if s.get("path") and s.get("speedLimit", 0) >= 80]
    if not paths:
        raise ValueError("資料裡沒有速限 80 以上且有路形的區間")
    path = max(paths, key=lambda p: sum(meters(a, b) for a, b in zip(p, p[1:])))
    ahead = next((p for p in path if meters(path[0], p) >= 300), path[-1])
    scale = 1_000 / meters(path[0], ahead)
    return [[path[0][i] - (ahead[i] - path[0][i]) * scale for i in (0, 1)]] + path


def summarize(samples):
    """samples：(秒, CPU 累計秒, footprint 位元組, 指令數, 喚醒次數, 畫面服務 CPU 累計秒)。"""
    first, last = samples[0], samples[-1]
    span = last[0] - first[0]
    windows = sorted((b[1] - a[1]) / (b[0] - a[0]) * 100 for a, b in zip(samples, samples[1:]))
    memory = [s[2] / MB for s in samples]
    third = max(1, len(samples) // 3)

    def slope(part):
        times = [s[0] / 60 for s in part]
        values = [s[2] / MB for s in part]
        middle_time, middle_value = sum(times) / len(times), sum(values) / len(values)
        spread = sum((t - middle_time) ** 2 for t in times)
        return sum((t - middle_time) * (v - middle_value) for t, v in zip(times, values)) / spread if spread else 0.0

    return {
        "seconds": round(span, 1),
        "cpuPercent": round((last[1] - first[1]) / span * 100, 1),
        "cpuPercentP95": round(windows[min(len(windows) - 1, int(len(windows) * 0.95))], 1),
        "renderPercent": round((last[5] - first[5]) / span * 100, 1),
        "instructionsPerSecondM": round((last[3] - first[3]) / span / 1e6, 1),
        "wakeupsPerSecond": round((last[4] - first[4]) / span, 1),
        "memoryStartMB": round(memory[0], 1),
        "memoryEndMB": round(memory[-1], 1),
        "memoryMaxMB": round(max(memory), 1),
        "memorySlopeMBPerMinute": round(slope(samples), 2),
        "memorySlopeLastThirdMBPerMinute": round(slope(samples[-third:]), 2),
    }


def run(*command, timeout=120):
    result = subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=timeout)
    if result.returncode != 0:
        raise RuntimeError(f"{' '.join(command[:5])} 失敗：{(result.stderr or result.stdout)[-600:]}")
    return result.stdout


class Simulator:
    def __init__(self, system, app):
        if system == "ios15":
            self.udid = run("xcrun", "simctl", "create", "iPhone 7 iOS 15",
                            "com.apple.CoreSimulator.SimDeviceType.iPhone-7",
                            "com.apple.CoreSimulator.SimRuntime.iOS-15-5").strip()
            self.name = "iPhone 7／iOS 15.5"
        else:
            devices = json.loads(run("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"]
            found = [(tuple(map(int, m.groups())), d["udid"], d["name"]) for runtime, items in devices.items()
                     if (m := re.search(r"iOS-(\d+)-(\d+)", runtime)) and int(m.group(1)) >= 26
                     for d in items if d["name"].startswith("iPhone") and "Pro Max" not in d["name"]]
            version, self.udid, name = max(found, key=lambda item: item[0])
            self.name = f"{name}／iOS {version[0]}.{version[1]}"
        self.simctl("boot")
        run("xcrun", "simctl", "bootstatus", self.udid, "-b", timeout=600)
        self.simctl("install", app, timeout=300)
        for permission in ("location", "location-always"):
            self.simctl("privacy", "grant", permission, BUNDLE)
        self.render_pid = next(line.split()[0] for line in self.simctl("spawn", "launchctl", "list").splitlines()
                               if "backboardd" in line)

    def simctl(self, command, *arguments, timeout=120):
        return run("xcrun", "simctl", command, self.udid, *arguments, timeout=timeout)

    def stop(self):
        # 巡航中被結束的 App 可能被系統叫回背景，所以結束兩次。
        for _ in range(2):
            subprocess.run(["xcrun", "simctl", "terminate", self.udid, BUNDLE], capture_output=True, timeout=60)
            time.sleep(1.5)

    def launch(self, arguments):
        output = run("xcrun", "simctl", "launch", "--terminate-running-process", self.udid, BUNDLE,
                     *arguments, "-mapStyle", "roads")
        return int(output.strip().rsplit(": ", 1)[1])


def tool(output, *command):
    """洩漏、記憶體分類與取樣只當佐證；工具不能用就記下原因。"""
    try:
        result = subprocess.run(["sudo", "-n", *command], capture_output=True, text=True, errors="replace", timeout=180)
        text = result.stdout + result.stderr
    except (OSError, subprocess.TimeoutExpired) as error:
        text = f"無法執行 {command[0]}：{error}"
    output.write_text(text, encoding="utf-8")
    return text


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--system", choices=["ios26", "ios15"], required=True)
    parser.add_argument("--app", required=True)
    parser.add_argument("--output", type=Path, required=True)
    options = parser.parse_args()
    options.output.mkdir(parents=True, exist_ok=True)
    route = driving_route(json.loads(Path("SpeedCam/Resources/cameras.json").read_text(encoding="utf-8")))
    points = [f"{lat:.6f},{lon:.6f}" for lat, lon in route]
    tick = seconds_per_tick()
    device = Simulator(options.system, options.app)
    Path("screenshots").mkdir(exist_ok=True)
    Path("screenshots/simulator-udid.txt").write_text(device.udid, encoding="utf-8")
    machine = run("sysctl", "-n", "machdep.cpu.brand_string", "hw.ncpu").split("\n")
    report = {"device": device.name, "machine": f"{machine[0]}，{machine[1]} 核心", "results": {}}
    failures = []

    for name, title, arguments, moving, seconds, deep in SCENARIOS:
        print(f"== {name}：{title}", flush=True)
        try:
            device.stop()
            device.simctl("location", "clear")
            if moving:
                device.simctl("location", "start", f"--speed={SPEED}", "--interval=1", *points)
            else:
                device.simctl("location", "set", points[1])
            pid = device.launch([a.replace("{end}", points[-1]) for a in arguments])
            time.sleep(SETTLE)
            if name == "speed-background":
                device.simctl("launch", "com.apple.Preferences")
                time.sleep(8)
            samples = []
            start = time.monotonic()
            while True:
                app, render = usage(pid), usage(device.render_pid)
                samples.append((time.monotonic() - start, (app.user + app.system) * tick, app.footprint,
                                app.instructions, app.idle_wakeups + app.interrupt_wakeups,
                                (render.user + render.system) * tick))
                if samples[-1][0] >= seconds:
                    break
                time.sleep(STEP)
            row = {"title": title, **summarize(samples)}
            device.simctl("io", "screenshot", str(options.output / f"{name}.png"))
            if deep:
                leaks = tool(options.output / f"{name}-leaks.txt", "leaks", str(pid))
                found = re.search(r"(\d+) leaks? for (\d+) total leaked bytes", leaks)
                row["leaks"] = {"count": int(found[1]), "bytes": int(found[2])} if found else None
                tool(options.output / f"{name}-vmmap.txt", "vmmap", "--summary", str(pid))
            if name in ("map-cruise", "navigation", "speed-off", "speed-road", "long-switch"):
                tool(options.output / f"{name}-sample.txt", "sample", str(pid), "5")
            report["results"][name] = row
            (options.output / f"{name}-samples.json").write_text(json.dumps(samples), encoding="utf-8")
            print(json.dumps(row, ensure_ascii=False), flush=True)
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            failures.append(name)
            print(f"::error::{name} 量測失敗：{error}", flush=True)
    device.stop()

    report["failures"] = failures
    (options.output / "performance.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    lines = [f"### {report['device']}（{report['machine']}）", "",
             "| 情境 | CPU 平均／P95 % | 畫面服務 % | 記憶體 起／迄／最高 MB | 成長 MB/分（全程／最後三分之一） | 洩漏 |",
             "|---|---|---|---|---|---|"]
    for row in report["results"].values():
        leak = row.get("leaks")
        lines.append(f"| {row['title']} | {row['cpuPercent']}／{row['cpuPercentP95']} | {row['renderPercent']} "
                     f"| {row['memoryStartMB']}／{row['memoryEndMB']}／{row['memoryMaxMB']} "
                     f"| {row['memorySlopeMBPerMinute']}／{row['memorySlopeLastThirdMBPerMinute']} "
                     f"| {str(leak['count']) + ' 個、' + str(leak['bytes']) + ' B' if leak else '—'} |")
    text = "\n".join(lines) + "\n"
    (options.output / "performance.md").write_text(text, encoding="utf-8")
    print(text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as file:
            file.write(text)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())

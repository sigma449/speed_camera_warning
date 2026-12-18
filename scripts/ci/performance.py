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
CRAWL = 1  # 公尺／秒，低於 4 km/h 算停車；完全不動時 iOS 15 模擬器不再送定位，App 會停在最後車速
SETTLE = 55  # 導航預覽要 13 秒，再留時間讓畫面與車速穩定
STEP = 2
MB = 1024 * 1024
SNAP_LIMIT = 12 * 60
SECTION = "auto-台61-148.1-156.4"  # 8.3 公里，Apple 一次就規劃得出同向路線

# 名稱、說明、啟動參數、車速（None 不動）、量幾秒、是否做洩漏檢查；最後一欄可指定地圖跟隨方式、反向行駛
ROAD = ["-speedPage", "-speedMotion", "road"]
SCENARIOS = [
    ("first-launch", "第一次啟動（區間貼路中）", [], SPEED, 300, False, {}),
    ("map-idle", "地圖，沒巡航、靜止", ["-autoStartCruise", "NO"], None, 40, False, {}),
    ("map-cruise", "地圖巡航", [], SPEED, 60, False, {}),
    ("navigation", "導航", ["-previewTo", "{end},路線終點"], SPEED, 60, False, {}),
    ("speed-off", "測速頁，動畫關閉", ["-speedPage", "-speedMotion", "off"], SPEED, 40, False, {}),
    ("speed-road", "測速頁，路面標線", ROAD, SPEED, 40, False, {}),
    ("speed-sides", "測速頁，兩側白點", ["-speedPage", "-speedMotion", "sides"], SPEED, 40, False, {}),
    ("speed-stars", "測速頁，星空", ["-speedPage", "-speedMotion", "stars"], SPEED, 40, False, {}),
    ("speed-parked", "測速頁，停車（路面標線）", ROAD, CRAWL, 40, False, {}),
    ("speed-background", "測速頁巡航中切到別的 App", ROAD, SPEED, 40, False, {}),
    ("long-map", "地圖巡航 5 分鐘", [], SPEED, 300, True, {}),
    ("long-speed", "測速頁路面標線 5 分鐘", ROAD, SPEED, 300, True, {}),
    ("long-switch", "每 5 秒切換測速頁／地圖", ["-switchPages", "5"], SPEED, 300, True, {}),
    ("navigation-again", "導航（再量一次）", ["-previewTo", "{end},路線終點"], SPEED, 60, False, {}),
]

# 只看地圖：iOS 26 的地圖巡航有時吃滿一個核心，分開比車頭朝上／北方朝上、有沒有區間倒數。都等貼路做完才量。
MAP_SCENARIOS = [
    ("map-heading", "地圖巡航，車頭朝上（區間倒數中）", [], SPEED, 60, False, {"mode": "headingUp"}),
    ("map-north", "地圖巡航，北方朝上（區間倒數中）", [], SPEED, 60, False, {"mode": "northUp"}),
    ("map-reverse", "地圖巡航，車頭朝上，反向（沒有區間）", [], SPEED, 60, False, {"reverse": True}),
    ("navigation", "導航（區間倒數中）", ["-previewTo", "{end},路線終點"], SPEED, 60, False, {}),
    ("map-heading-again", "地圖巡航，車頭朝上（再量一次）", [], SPEED, 60, False, {"mode": "headingUp"}),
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
    """量測用區間的中心線，前面加 1 公里直線。

    里程牌路形在左右兩側車道間來回跳（每 100 公尺側移約 20 公尺），取相鄰兩點的中點才是車子會走的線。
    """
    paths = {s["id"]: s["path"] for s in database["sections"] if s.get("path") and s.get("speedLimit", 0) >= 80}
    if not paths:
        raise ValueError("資料裡沒有速限 80 以上且有路形的區間")
    longest = max(paths, key=lambda i: sum(meters(a, b) for a, b in zip(paths[i], paths[i][1:])))
    section = SECTION if SECTION in paths else longest
    raw = paths[section]
    path = [raw[0]] + [[(a[0] + b[0]) / 2, (a[1] + b[1]) / 2] for a, b in zip(raw, raw[1:])] + [raw[-1]]
    ahead = next((p for p in path if meters(path[0], p) >= 300), path[-1])
    scale = 1_000 / meters(path[0], ahead)
    return section, [[path[0][i] - (ahead[i] - path[0][i]) * scale for i in (0, 1)]] + path


def summarize(samples):
    """samples：(秒, CPU 累計秒, footprint 位元組, 指令數, 喚醒次數, 畫面服務 CPU 累計秒, 整機忙碌, 整機總計)。"""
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
        "hostBusyPercent": round((last[6] - first[6]) / max(1, last[7] - first[7]) * 100),
        "instructionsPerSecondM": round((last[3] - first[3]) / span / 1e6, 1),
        "wakeupsPerSecond": round((last[4] - first[4]) / span, 1),
        "memoryStartMB": round(memory[0], 1),
        "memoryEndMB": round(memory[-1], 1),
        "memoryMaxMB": round(max(memory), 1),
        "memorySlopeMBPerMinute": round(slope(samples), 2),
        "memorySlopeLastThirdMBPerMinute": round(slope(samples[-third:]), 2),
    }


def host_ticks():
    """整台機器的（忙碌, 總計）CPU tick。機器滿載時其他程序會讓 App 的 CPU 時間一起變大，要一併記錄。"""
    library = ctypes.CDLL("/usr/lib/libSystem.dylib")
    ticks, count = (ctypes.c_uint32 * 4)(), ctypes.c_uint32(4)  # user、system、idle、nice
    if library.host_statistics(library.mach_host_self(), 3, ticks, ctypes.byref(count)) != 0:
        raise RuntimeError("讀不到整機 CPU 使用量")
    return sum(ticks) - ticks[2], sum(ticks)


def wait_until_quiet(limit):
    """模擬器剛開機的背景工作會佔滿 CI 機器；連續 15 秒低於 30% 才開始，最多等 limit 秒。"""
    start, quiet, busy = time.monotonic(), 0, 100
    while quiet < 3 and time.monotonic() - start < limit:
        before = host_ticks()
        time.sleep(5)
        after = host_ticks()
        busy = (after[0] - before[0]) / max(1, after[1] - before[1]) * 100
        quiet = quiet + 1 if busy < 30 else 0
    print(f"等了 {time.monotonic() - start:.0f} 秒，整機忙碌 {busy:.0f}%", flush=True)
    if busy >= 30:
        top = subprocess.run(["ps", "-Ao", "pcpu,comm", "-r"], capture_output=True, text=True).stdout.splitlines()
        print("  最忙的程序：" + "；".join(" ".join(line.split()[:1] + [line.split("/")[-1][:40]]) for line in top[1:7]),
              flush=True)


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
            # 映像檔內建的 iOS 26 模擬器每秒約 10 次「Failed to get a device identity」，整台機器一直很忙
            # （2026-12-17／18 三輪都有）；另建一台全新的，和 iOS 15 一樣。
            listing = json.loads(run("xcrun", "simctl", "list", "-j"))
            runtimes = [(tuple(map(int, m.groups())), r["identifier"]) for r in listing["runtimes"]
                        if r.get("isAvailable") and (m := re.search(r"iOS-(\d+)-(\d+)$", r["identifier"]))
                        and int(m.group(1)) >= 26]
            version, runtime = max(runtimes)
            kinds = [(int(m.group(1)), d["identifier"], d["name"]) for d in listing["devicetypes"]
                     if (m := re.fullmatch(r"iPhone (\d+) Pro", d["name"]))]
            _, kind, name = max(kinds)
            self.udid = run("xcrun", "simctl", "create", "Performance iPhone", kind, runtime).strip()
            self.name = f"{name}（全新）／iOS {version[0]}.{version[1]}"
        self.simctl("boot")
        run("xcrun", "simctl", "bootstatus", self.udid, "-b", timeout=600)
        self.simctl("install", app, timeout=300)
        for permission in ("location", "location-always"):
            self.simctl("privacy", "grant", permission, BUNDLE)
        self.render_pid = next(line.split()[0] for line in self.simctl("spawn", "launchctl", "list").splitlines()
                               if "backboardd" in line)

    def simctl(self, command, *arguments, timeout=120):
        return run("xcrun", "simctl", command, self.udid, *arguments, timeout=timeout)

    def snapped_paths(self):
        """App 已經算好的貼路路形（區間 id → 點列；規劃不出來的是空的）。"""
        try:
            container = run("xcrun", "simctl", "get_app_container", self.udid, BUNDLE, "data").strip()
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            print(f"暫時讀不到貼路結果：{error}", flush=True)
            return {}
        file = Path(container) / "Library/Application Support/snappedSectionPaths.v2.json"
        if not file.exists():
            return {}
        return {key: entry.get("path") or [] for key, entry in json.loads(file.read_text(encoding="utf-8")).items()}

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


def write_report(output, report, failures):
    report["failures"] = failures
    (output / "performance.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    lines = [f"### {report['device']}（{report['machine']}）", "",
             "| 情境 | CPU 平均／P95 % | 畫面服務 % | 整機忙碌 % | 記憶體 起／迄／最高 MB | 成長 MB/分（全程／最後三分之一） | 洩漏 |",
             "|---|---|---|---|---|---|---|"]
    for row in report["results"].values():
        if "cpuPercent" not in row:
            continue
        leak = row.get("leaks")
        lines.append(f"| {row['title']} | {row['cpuPercent']}／{row['cpuPercentP95']} | {row['renderPercent']} "
                     f"| {row['hostBusyPercent']} "
                     f"| {row['memoryStartMB']}／{row['memoryEndMB']}／{row['memoryMaxMB']} "
                     f"| {row['memorySlopeMBPerMinute']}／{row['memorySlopeLastThirdMBPerMinute']} "
                     f"| {str(leak['count']) + ' 個、' + str(leak['bytes']) + ' B' if leak else '—'} |")
    results = report["results"]
    if snapped := (results.get("first-launch") or results.get("warm-up") or {}).get("snapped"):
        lines += ["", f"區間貼路：啟動後 {snapped['seconds']} 秒時完成 {snapped['count']}／{snapped['sections']} 段。"]
    text = "\n".join(lines) + "\n"
    (output / "performance.md").write_text(text, encoding="utf-8")
    return text


def warm_up(device, route, section, sections, report):
    """先開一次 App 等區間貼路做完（不量），之後改走 Apple 貼齊的車道。"""
    device.stop()
    device.simctl("location", "start", f"--speed={SPEED}", "--interval=1", *[f"{a:.6f},{b:.6f}" for a, b in route])
    started = time.monotonic()
    device.launch([])
    while len(device.snapped_paths()) < sections and time.monotonic() - started < SNAP_LIMIT:
        time.sleep(5)
    snapped = device.snapped_paths()
    report["results"]["warm-up"] = {"title": "區間貼路（不量）", "snapped": {
        "count": len(snapped), "sections": sections, "seconds": round(time.monotonic() - started)}}
    print(f"貼路完成 {len(snapped)}／{sections} 段，{time.monotonic() - started:.0f} 秒", flush=True)
    return snapped.get(section) or route


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--system", choices=["ios26", "ios15"], required=True)
    parser.add_argument("--app", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--set", choices=["full", "map"], default="full")
    options = parser.parse_args()
    options.output.mkdir(parents=True, exist_ok=True)
    database = json.loads(Path("SpeedCam/Resources/cameras.json").read_text(encoding="utf-8"))
    section, route = driving_route(database)
    tick = seconds_per_tick()
    device = Simulator(options.system, options.app)
    Path("screenshots").mkdir(exist_ok=True)
    Path("screenshots/simulator-udid.txt").write_text(device.udid, encoding="utf-8")
    machine = run("sysctl", "-n", "machdep.cpu.brand_string", "hw.ncpu").split("\n")
    report = {"device": device.name, "machine": f"{machine[0]}，{machine[1]} 核心", "results": {}}
    failures = []

    wait_until_quiet(420)
    scenarios = SCENARIOS
    if options.set == "map":
        scenarios = MAP_SCENARIOS
        route = warm_up(device, route, section, len(database["sections"]), report)

    for name, title, arguments, speed, seconds, deep, extra in scenarios:
        print(f"== {name}：{title}", flush=True)
        try:
            device.stop()
            device.simctl("location", "clear")
            wait_until_quiet(30)
            points = [f"{lat:.6f},{lon:.6f}" for lat, lon in (route[::-1] if extra.get("reverse") else route)]
            device.simctl("spawn", "defaults", "write", BUNDLE, "mapFollowMode", "-string", extra.get("mode", "headingUp"))
            if speed:
                device.simctl("location", "start", f"--speed={speed}", "--interval=1", *points)
            else:
                device.simctl("location", "set", points[1])
            launched = time.monotonic()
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
                                (render.user + render.system) * tick, *host_ticks()))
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
            (options.output / f"{name}-top.txt").write_text(
                subprocess.run(["ps", "-Ao", "pcpu,pid,comm", "-r"], capture_output=True, text=True).stdout[:3000],
                encoding="utf-8")
            if options.set == "map" or name in ("map-cruise", "navigation", "speed-off", "speed-road", "long-switch",
                                                "navigation-again"):
                tool(options.output / f"{name}-sample.txt", "sample", str(pid), "10" if options.set == "map" else "5")
            if name == "first-launch":
                # 其餘情境要在貼路做完之後量，否則分不出是貼路還是平常的用量；之後改走 Apple 貼齊的車道。
                while len(device.snapped_paths()) < len(database["sections"]) and time.monotonic() - launched < SNAP_LIMIT:
                    time.sleep(5)
                snapped = device.snapped_paths()
                row["snapped"] = {"count": len(snapped), "sections": len(database["sections"]),
                                  "seconds": round(time.monotonic() - launched)}
                route = snapped.get(section) or route
                print(f"改走貼路後的 {section}：{len(route)} 點", flush=True)
            report["results"][name] = row
            (options.output / f"{name}-samples.json").write_text(json.dumps(samples), encoding="utf-8")
            print(json.dumps(row, ensure_ascii=False), flush=True)
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            failures.append(name)
            print(f"::error::{name} 量測失敗：{error}", flush=True)
        write_report(options.output, report, failures)  # 每個情境都存，逾時也留得住前面的結果
    device.stop()

    text = write_report(options.output, report, failures)
    print(text)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as file:
            file.write(text)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())

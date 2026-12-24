#!/usr/bin/env python3
"""等 App 有畫面才開始截圖；一直沒有畫面就留下當時卡在哪裡的證據。

模擬器剛開機時整台機器過載，App 可能十幾秒都還沒開始執行；只等固定秒數會拍到全白或主畫面，
程序卻在，存活檢查照樣通過（2026-12）。App 的第一個畫面送出後會寫記號檔 first-screen（見 SpeedCamApp.swift），
之後的等待都從那時起算，展示開車、導航預覽這種會一直往前走的畫面，每次才拍得到同一刻。
"""
import argparse
import csv
import os
from pathlib import Path
import shutil
import struct
import subprocess
import time
import zlib

BUNDLE = "tw.speedcammap.app"
NOT_READY = 3
LATE = 10  # 秒。2026-12-24 兩版 286 次啟動幾乎都在 3 秒內有畫面，機器過載時最慢 5.7 秒；更慢就重新啟動
STUCK = 60  # 秒。收集證據時最多等到啟動後多久，才知道是慢還是卡死


def blank(picture):
    """狀態列以下整片同一個顏色：App 還沒畫，只有空白的啟動畫面。

    PNG 濾波後，和旁邊或上面相同的像素是 0；每列第一個像素例外，不看。
    2026-12 下載過的 4,104 張截圖裡判成空白的 13 張，看過都真的是全白，沒有誤判。
    """
    data = picture.read_bytes()
    position, chunks = 8, []
    while position < len(data):
        size, kind = struct.unpack_from(">I4s", data, position)
        if kind == b"IHDR":
            width, height, depth, color = struct.unpack_from(">IIBB", data, position + 8)
        elif kind == b"IDAT":
            chunks.append(data[position + 8:position + 8 + size])
        position += 12 + size
    raw = zlib.decompress(b"".join(chunks))
    pixel = {2: 3, 6: 4}[color] * depth // 8
    stride = 1 + width * pixel
    for y in range(height // 12, height):
        row = raw[y * stride:(y + 1) * stride]
        rest = row[1 + pixel:]
        if rest != row[1:-pixel] if row[0] == 0 else rest.strip(b"\0"):
            return False
    return True


def first_screen(directory, pid, deadline):
    """這個程序的第一個畫面出現的時間；到期還沒有就回 None。"""
    marker = directory / "first-screen"
    while not (marker.exists() and marker.read_text(encoding="utf-8").strip() == str(pid)):
        if time.time() >= deadline:
            return None
        time.sleep(0.1)
    return marker.stat().st_mtime


def save(path, *commands):
    """證據收不到只記原因，不影響重新啟動。"""
    parts = []
    for command in commands:
        parts.append("$ " + " ".join(command))
        tool = command[2] if command[0] == "sudo" else command[0]
        try:
            if not shutil.which(tool):
                raise OSError(f"找不到 {tool}")
            result = subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=90)
            parts.append(result.stdout + result.stderr)
        except (OSError, subprocess.TimeoutExpired) as error:
            parts.append(f"無法執行：{error}")
    path.write_text("\n".join(parts), encoding="utf-8")


def investigate(directory, pid, udid, launched, stop):
    """App 還卡著時取樣（看得到停在哪個函式）並記下整機忙碌，再等它有畫面。"""
    for number in range(1, 4):
        save(directory / f"{pid}-busy-{number}.txt", ["uptime"],
             ["ps", "-o", "pid,state,pcpu,etime,time,majflt", "-p", str(pid)],
             ["ps", "-Ao", "pcpu,pid,state,etime,time,comm", "-r"])
        save(directory / f"{pid}-sample-{number}.txt", ["sudo", "-n", "sample", str(pid), "2"])
        seen = first_screen(directory, pid, min(stop, time.time() + 10) if number < 3 else stop)
        if seen or time.time() >= stop:
            break
    since = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(launched - 5))
    save(directory / f"{pid}-system.log", [
        "xcrun", "simctl", "spawn", udid, "log", "show", "--start", since, "--info", "--style", "compact", "--predicate",
        f'processID == {pid} OR ((process == "SpringBoard" OR process == "runningboardd") AND eventMessage CONTAINS "{BUNDLE}")'])
    return seen


def wait(directory, pid, udid, arguments, scale=1.0):
    """等到有畫面；太慢就留證據並回報要重新啟動。每次啟動都在 times.csv 記一列。"""
    launched = time.time()
    seen = first_screen(directory, pid, launched + LATE * scale)
    late = seen is None
    if late:
        seen = investigate(directory, pid, udid, launched, launched + STUCK * scale)
    record = directory / "times.csv"
    header = not record.exists()
    with record.open("a", encoding="utf-8", newline="") as file:
        writer = csv.writer(file)
        if header:
            writer.writerow(["程序", "幾秒後有畫面", "結果", "啟動參數"])
        writer.writerow([pid, "" if seen is None else f"{seen - launched:.2f}", "太慢" if late else "正常", arguments])
    if late:
        how = "一直沒有畫面" if seen is None else f" {seen - launched:.1f} 秒才有畫面"
        print(f"::warning::App 啟動後{how}（{arguments}）；取樣、整機忙碌與系統紀錄在 {directory.as_posix()}/{pid}-*")
    return NOT_READY if late else 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    action = actions.add_parser("wait", help="等 App 有畫面")
    action.add_argument("directory", type=Path)
    action.add_argument("pid", type=int)
    action.add_argument("udid")
    action.add_argument("--arguments", default="")
    action = actions.add_parser("remaining", help="離有畫面後第幾秒還差幾秒")
    action.add_argument("directory", type=Path)
    action.add_argument("second", type=float)
    action = actions.add_parser("picture", help="截圖不能整片空白")
    action.add_argument("picture", type=Path)
    options = parser.parse_args(argv)
    if options.action == "wait":
        return wait(options.directory, options.pid, options.udid, options.arguments,
                    float(os.environ.get("LAUNCH_WAIT_SCALE", 1)))
    if options.action == "remaining":
        print(f"{max(0, (options.directory / 'first-screen').stat().st_mtime + options.second - time.time()):.2f}")
        return 0
    return NOT_READY if blank(options.picture) else 0


if __name__ == "__main__":
    raise SystemExit(main())

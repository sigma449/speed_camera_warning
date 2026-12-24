#!/usr/bin/env python3
"""確認截圖是在 App 有畫面之後拍的；不是的話，留下當時卡在哪裡的證據。

模擬器剛開機時很忙，App 可能十幾秒都還沒開始執行；程序在、存活檢查會過，拍到的卻是全白或主畫面（2026-12-24）。
時間都看檔案的修改時間：launched＝啟動指令回來、first-screen＝App 的第一個畫面（SpeedCamApp.swift 寫的）、
asked＝輪到這張、shot＝查完存活真的開拍。每次啟動只查第一張，結果記在 times.csv。
"""
import argparse
import csv
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import time
import zlib

BUNDLE = "tw.speedcammap.app"
NOT_READY = 3
LATE = 5  # 秒。五輪驗收的 iOS 26 正常啟動最慢 2.3 秒就寫下第一行紀錄，遲到的都在 10 秒以上
SETTLE = 1  # 秒。有畫面後至少隔這麼久才拍，避開打開 App 的動畫


def blank(picture):
    """狀態列以下整片同一個顏色：App 還沒畫，只有空白的啟動畫面。

    PNG 濾波後，和旁邊或上面相同的像素是 0；每列第一個像素例外，不看。
    2026-12 的 1,109 張截圖裡，3 張全白都沒有不同的位元組，其他最少也有 30,132 個。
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


def verify(directory, pid, picture):
    """回傳（重拍要等的秒數, 問題）；沒有問題時是空字串。"""
    launched, asked, shot = ((directory / name).stat().st_mtime for name in ("launched", "asked", "shot"))
    marker = directory / "first-screen"
    seen = marker.stat().st_mtime if marker.exists() else None
    if seen is None or seen > shot:
        problem = f"啟動後 {shot - launched:.1f} 秒拍的時候，App 還沒有畫面"
    elif (owner := marker.read_text(encoding="utf-8").strip()) != str(pid):
        problem = f"第一個畫面是程序 {owner} 的，不是本次的 {pid}"
    elif seen - launched > LATE:
        problem = f"App 啟動後 {seen - launched:.1f} 秒才有畫面"
    elif shot - seen < SETTLE:
        problem = f"App 有畫面後 {shot - seen:.1f} 秒就拍"
    elif blank(picture):
        problem = "狀態列以下整片同一個顏色"
    else:
        problem = ""
    record = directory / "times.csv"
    header = not record.exists()
    with record.open("a", encoding="utf-8", newline="") as file:
        writer = csv.writer(file)
        if header:
            writer.writerow(["截圖", "程序", "幾秒後有畫面", "幾秒後拍", "問題"])
        writer.writerow([picture.stem, pid, "" if seen is None else f"{seen - launched:.2f}", f"{shot - launched:.2f}", problem])
    return max(0, asked - launched), problem


def save(path, *commands):
    """證據收不到只記原因，不影響重拍。"""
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


def investigate(directory, name, pid, udid, limit):
    """App 還卡著時取樣（看得到停在哪個函式）並記下整機忙碌，再等它有畫面，才知道是慢還是卡死。"""
    launched = (directory / "launched").stat().st_mtime
    marker = directory / "first-screen"
    stop = time.time() + limit
    for number in range(1, 4):
        save(directory / f"{name}-busy-{number}.txt", ["uptime"],
             ["ps", "-o", "pid,state,pcpu,etime,time,majflt", "-p", str(pid)],
             ["ps", "-Ao", "pcpu,pid,state,etime,time,comm", "-r"])
        save(directory / f"{name}-sample-{number}.txt", ["sudo", "-n", "sample", str(pid), "2"])
        pause = min(stop, time.time() + 10) if number < 3 else stop
        while not marker.exists() and time.time() < pause:
            time.sleep(0.5)
        if marker.exists() or time.time() >= stop:
            break
    since = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(launched - 5))
    save(directory / f"{name}-system.log", [
        "xcrun", "simctl", "spawn", udid, "log", "show", "--start", since, "--info", "--style", "compact", "--predicate",
        f'processID == {pid} OR ((process == "SpringBoard" OR process == "runningboardd") AND eventMessage CONTAINS "{BUNDLE}")'])
    if marker.exists():
        return f"啟動後 {marker.stat().st_mtime - launched:.1f} 秒才有畫面"
    return f"啟動後 {time.time() - launched:.0f} 秒還是沒有畫面"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["verify", "investigate"])
    parser.add_argument("directory", type=Path)
    parser.add_argument("pid", type=int)
    parser.add_argument("picture", type=Path)
    parser.add_argument("--udid", default="")
    options = parser.parse_args(argv)
    if options.action == "verify":
        waited, problem = verify(options.directory, options.pid, options.picture)
        print(f"{waited:.1f}")  # 標準輸出只有秒數，重新啟動後照同樣的時間等
        if problem:
            print(f"::warning::「{options.picture.stem}」{problem}", file=sys.stderr)
        return NOT_READY if problem else 0
    result = investigate(options.directory, options.picture.stem, options.pid, options.udid,
                         float(os.environ.get("LAUNCH_WAIT_SECONDS", 60)))
    print(f"「{options.picture.stem}」{result}；當時的取樣、整機忙碌與系統紀錄在 {options.directory.as_posix()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

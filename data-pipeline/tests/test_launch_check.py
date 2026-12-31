import csv
import json
import os
import re
import struct
import subprocess
import zlib

import pytest

from ci_contract_helpers import ROOT, bash, fake_simulator, shell_workspace
from test_workflow_contract import script

check = script("launch-check.py")


def png(path, rows, kind=0, width=4):
    """rows 是每列的像素位元組（RGB）；kind 是 PNG 的濾波方式 0～4。"""
    def predict(left, up, corner):
        base = left + up - corner
        return min((left, up, corner), key=lambda value: abs(base - value))

    raw, above = b"", bytes(width * 3)
    for row in rows:
        left = bytes(3) + row[:-3]
        corner = bytes(3) + above[:-3]
        guess = {0: bytes(len(row)), 1: left, 2: above,
                 3: bytes((a + b) // 2 for a, b in zip(left, above)),
                 4: bytes(map(predict, left, above, corner))}[kind]
        raw += bytes([kind]) + bytes((a - b) % 256 for a, b in zip(row, guess))
        above = row
    chunks = ((b"IHDR", struct.pack(">IIBBBBB", width, len(rows), 8, 2, 0, 0, 0)),
              (b"IDAT", zlib.compress(raw)), (b"IEND", b""))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + b"".join(
        struct.pack(">I", len(data)) + name + data + bytes(4) for name, data in chunks))
    return path


WHITE = [b"\xff" * 12] * 24
STATUS_BAR = [bytes(range(12))] + WHITE[1:]
SCREEN = WHITE[:20] + [b"\xff" * 6 + b"\x20" * 6] * 4


@pytest.mark.parametrize("kind", range(5))
def test_only_a_picture_without_anything_below_the_status_bar_is_blank(tmp_path, kind):
    assert check.blank(png(tmp_path / "white.png", WHITE, kind))
    assert check.blank(png(tmp_path / "status.png", STATUS_BAR, kind)), "全白的啟動畫面上面仍有狀態列"
    assert not check.blank(png(tmp_path / "screen.png", SCREEN, kind))


def screen(directory, pid, at):
    (directory / "first-screen").write_text(str(pid), encoding="utf-8")
    os.utime(directory / "first-screen", (at,) * 2)


def rows(directory):
    return list(csv.reader((directory / "times.csv").open(encoding="utf-8")))[1:]


@pytest.fixture
def clock(monkeypatch):
    """sleep 只把時間往前撥；events 是（時間, 動作），撥過去就執行。"""
    class Clock:
        now, events = 1_800_000_000.0, []

    def sleep(seconds):
        Clock.now += seconds
        for event in [event for event in Clock.events if event[0] <= Clock.now]:
            Clock.events.remove(event)
            event[1]()

    Clock.events = []
    monkeypatch.setattr(check.time, "time", lambda: Clock.now)
    monkeypatch.setattr(check.time, "sleep", sleep)
    return Clock


@pytest.mark.parametrize("delay", [-0.3, 0.8, 5.7])
def test_waiting_ends_when_this_launch_has_shown_its_screen(tmp_path, clock, delay):
    start = clock.now
    if delay < 0:
        screen(tmp_path, 7, start + delay)
    else:
        clock.events.append((start + delay, lambda: screen(tmp_path, 7, start + delay)))
    assert check.wait(tmp_path, 7, "device", "-gallery -galleryMiddle") == 0
    assert max(0, delay) <= clock.now - start < max(0, delay) + 0.3, "有畫面就要馬上回來，之後的等待才準"
    assert rows(tmp_path) == [["7", f"{delay:.2f}", "正常", "-gallery -galleryMiddle"]]


@pytest.mark.parametrize("name", ["screenshots.sh", "ios15-run.sh"])
def test_screens_that_move_on_stand_still_for_their_picture(name):
    """拍照指令自己可能晚十幾秒，算好第幾秒去拍一定會有拍錯的時候：每張各自啟動、停在要拍的那一刻。"""
    text = (ROOT / "scripts" / "ci" / name).read_text(encoding="utf-8")
    launches = [launch for launch in re.split(r"(?m)^ *launch_app\b", text)[1:]
                if re.search(r"-demo\b|-previewTo\b", launch.split("\n")[0])]
    pictures = [re.findall(r'(?m)^ *shot "([^"]+)"', launch) for launch in launches]
    assert [len(shots) for shots in pictures] == [1] * len(launches)
    moving = [shots[0] for launch, shots in zip(launches, pictures)
              if not re.search(r"-demoStop \d+|-previewHold (place|route)\b", launch.split("\n")[0])]
    assert [re.sub(r"^(ios15-)?\d+-", "", shot) for shot in moving] in (
        ["demo-section-countdown", "navigation-started"], ["demo-section", "navigation"]), "只有這兩種畫面會停留很久"


def test_app_can_stand_still_for_a_picture():
    assert 'forKey: "demoStop"' in (ROOT / "SpeedCam" / "Data" / "CameraStore.swift").read_text(encoding="utf-8")
    assert 'forKey: "previewHold"' in (ROOT / "SpeedCam" / "Map" / "RootView.swift").read_text(encoding="utf-8")


def test_slow_launch_leaves_evidence_of_where_it_was_stuck(tmp_path, clock, capsys, monkeypatch):
    start, commands = clock.now, []

    def run(command, **_):
        commands.append(command)
        if command[0] == "ps":
            raise subprocess.TimeoutExpired(command, 90)
        return subprocess.CompletedProcess(command, 0, "Call graph\n", "")

    monkeypatch.setattr(check.subprocess, "run", run)
    monkeypatch.setattr(check.shutil, "which", lambda name: name)
    screen(tmp_path, 6, start)  # 前一個程序留下的不算
    clock.events.append((start + 22, lambda: screen(tmp_path, 7, start + 22)))
    assert check.wait(tmp_path, 7, "device", "-gallery") == check.NOT_READY, "太慢就要重新啟動"
    assert rows(tmp_path) == [["7", "22.00", "太慢", "-gallery"]]
    assert "::warning::App 啟動後 22.0 秒才有畫面（-gallery）" in capsys.readouterr().out
    assert [command for command in commands if "sample" in command] == [["sudo", "-n", "sample", "7", "2"]] * 2
    assert "Call graph" in (tmp_path / "7-sample-2.txt").read_text(encoding="utf-8")
    assert "無法執行" in (tmp_path / "7-busy-1.txt").read_text(encoding="utf-8"), "證據收不到要寫原因"
    assert commands[-1][:7] == ["xcrun", "simctl", "spawn", "device", "log", "show", "--start"]
    assert "processID == 7" in commands[-1][-1]


def test_launch_that_never_shows_a_screen_stops_waiting(tmp_path, clock, capsys, monkeypatch):
    start = clock.now
    monkeypatch.setattr(check.shutil, "which", lambda _: None)
    assert check.wait(tmp_path, 7, "device", "-gallery") == check.NOT_READY
    assert clock.now - start == pytest.approx(check.STUCK, abs=0.3)
    assert rows(tmp_path) == [["7", "", "太慢", "-gallery"]]
    assert "一直沒有畫面" in capsys.readouterr().out
    assert "找不到 sample" in (tmp_path / "7-sample-3.txt").read_text(encoding="utf-8")


def smoke(tmp_path, scenario):
    env = dict(fake_simulator(tmp_path, scenario), LAUNCH_WAIT_SCALE="0")
    result = bash("scripts/ci/ios15-run.sh", "Fake.app", "smoke", cwd=tmp_path, env=env)
    launches = json.loads((tmp_path / "sim-state.json").read_text())["launches"]
    return result, launches, {path.name for path in (tmp_path / "screenshots").glob("*.png")}


def test_slow_launch_is_repeated_with_the_same_arguments_before_any_picture(tmp_path):
    result, launches, pictures = smoke(tmp_path, "late-once")
    assert result.returncode == 0, result.stdout + result.stderr
    assert "::warning::App 啟動後一直沒有畫面" in result.stdout
    assert pictures == {"ios15-01-cruise.png", "ios15-05-settings.png"}
    assert len(launches) == 3 and launches[0] == launches[1] and "-settings" in launches[2]
    assert [row[2] for row in rows(tmp_path / "screenshots" / "launch")] == ["太慢", "正常", "正常"]
    assert result.stdout.index("::warning::") < result.stdout.index("已截圖")


@pytest.mark.parametrize("scenario,launched,reason", [
    ("never-ready", 3, "啟動三次都沒有及時出現畫面"),
    ("dies-at-shot", 1, "已停止或被替換"),
    ("blank-once", 1, "整片空白"),
    ("broken-picture", 1, "整片空白，或無法判定")])
def test_run_fails_without_a_confirmed_picture(tmp_path, scenario, launched, reason):
    result, launches, pictures = smoke(tmp_path, scenario)
    assert result.returncode != 0, result.stdout
    assert reason in result.stdout and "已截圖" not in result.stdout
    assert len(launches) == launched
    assert bool(pictures) == (scenario != "never-ready"), "沒有畫面就不能拍"


def test_only_pages_that_never_cruise_are_replaced_without_ending_the_app_twice(tmp_path):
    """巡航中的 App 結束後會被背景叫起來，要結束兩次；前一次是不巡航的預覽頁，或正常啟動過，才可以直接換。"""
    _, environment = shell_workspace(tmp_path)
    result = bash("-c", '''
OUT=screenshots UDID=device BUNDLE_ID=app READY=yes
source scripts/ci/simulator-capture.sh
xcrun() { echo "$2 ${*:5}" >> calls; if [[ "$2" == launch ]]; then echo "app: 7"; fi; }
sleep() { echo sleep >> calls; }
python3() { [[ "${READY}" == yes ]]; }
launch_app -demo
launch_app -autoStartCruise NO -gallery -galleryRide list
launch_app -autoStartCruise NO -gallery -galleryRide empty
launch_app -autoStartCruise NO -settings
launch_app -gallery
READY=no
launch_app -autoStartCruise NO -gallery -galleryRide list || echo 三次都沒有畫面
''', cwd=tmp_path, env=environment)
    assert "三次都沒有畫面" in result.stdout, result.stdout + result.stderr
    ended, launches = 0, []
    for line in (tmp_path / "calls").read_text(encoding="utf-8").splitlines():
        if line.startswith("launch "):
            launches.append((line.removeprefix("launch ").split(" -mapStyle")[0].split("app ", 1)[1], ended))
            ended = 0
        else:
            ended += line.startswith("terminate")
    assert launches == [("-demo", 2), ("-autoStartCruise NO -gallery -galleryRide list", 2),
                        ("-autoStartCruise NO -gallery -galleryRide empty", 0), ("-autoStartCruise NO -settings", 0),
                        ("-gallery", 2), *[("-autoStartCruise NO -gallery -galleryRide list", 2)] * 3]


def test_first_screen_marker_exists_only_in_simulator_builds():
    app = (ROOT / "SpeedCam" / "App" / "SpeedCamApp.swift").read_text(encoding="utf-8")
    capture = (ROOT / "scripts" / "ci" / "simulator-capture.sh").read_text(encoding="utf-8")
    assert "SIMCTL_CHILD_SPEEDCAM_FIRST_SCREEN=" in capture
    simulator = "".join(part.split("#endif")[0] for part in app.split("#if targetEnvironment(simulator)")[1:])
    for name in ("SPEEDCAM_FIRST_SCREEN", "markFirstScreen()"):
        assert name in simulator and app.count(name) == simulator.count(name)

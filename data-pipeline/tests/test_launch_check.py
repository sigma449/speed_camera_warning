import csv
import json
import os
import struct
import subprocess
import zlib

import pytest

from ci_contract_helpers import ROOT, bash, fake_simulator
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


@pytest.mark.parametrize("first,shot,owner,rows,problem", [
    (0.8, 8.4, 7, SCREEN, ""),
    (-0.3, 2.6, 7, SCREEN, ""),
    (None, 8.4, 7, SCREEN, "App 還沒有畫面"),
    (8.5, 8.4, 7, SCREEN, "App 還沒有畫面"),
    (18.9, 19.6, 7, SCREEN, "18.9 秒才有畫面"),
    (2.0, 2.6, 7, SCREEN, "0.6 秒就拍"),
    (0.8, 8.4, 6, SCREEN, "不是本次的 7"),
    (0.8, 8.4, 7, STATUS_BAR, "同一個顏色"),
])
def test_shot_counts_only_after_this_launch_has_shown_its_screen(tmp_path, first, shot, owner, rows, problem):
    times = {"launched": 0, "asked": shot - 0.2, "shot": shot, "first-screen": first}
    for name, at in times.items():
        if at is not None:
            (tmp_path / name).write_text(str(owner), encoding="utf-8")
            os.utime(tmp_path / name, (1_800_000_000 + at,) * 2)
    waited, found = check.verify(tmp_path, 7, png(tmp_path / "01-page.png", rows))
    assert waited == pytest.approx(shot - 0.2, abs=0.01), "重新啟動後要等同樣久"
    assert problem in found and bool(problem) == bool(found)
    header, row = csv.reader((tmp_path / "times.csv").open(encoding="utf-8"))
    assert row == ["01-page", "7", "" if first is None else f"{first:.2f}", f"{shot:.2f}", found]


def test_evidence_shows_where_the_app_was_stuck_and_how_long_it_took(tmp_path, monkeypatch):
    commands = []

    def run(command, **_):
        commands.append(command)
        if command[0] == "ps":
            raise subprocess.TimeoutExpired(command, 90)
        return subprocess.CompletedProcess(command, 0, "Call graph\n", "")

    def sleep(_):
        if len(commands) >= 8:  # 第二次取樣之後才有畫面
            (tmp_path / "first-screen").write_text("7", encoding="utf-8")
            os.utime(tmp_path / "first-screen", (now[0],) * 2)
        now[0] += 5

    now = [1_800_000_012.0]
    monkeypatch.setattr(check.subprocess, "run", run)
    monkeypatch.setattr(check.shutil, "which", lambda name: name)
    monkeypatch.setattr(check.time, "time", lambda: now[0])
    monkeypatch.setattr(check.time, "sleep", sleep)
    (tmp_path / "launched").touch()
    os.utime(tmp_path / "launched", (1_800_000_000,) * 2)
    assert check.investigate(tmp_path, "01b-1", 7, "device", 60) == "啟動後 22.0 秒才有畫面"
    samples = [command for command in commands if "sample" in command]
    assert samples == [["sudo", "-n", "sample", "7", "2"]] * 2
    assert "Call graph" in (tmp_path / "01b-1-sample-2.txt").read_text(encoding="utf-8")
    assert "無法執行" in (tmp_path / "01b-1-busy-1.txt").read_text(encoding="utf-8"), "證據收不到要寫原因"
    assert commands[-1][:7] == ["xcrun", "simctl", "spawn", "device", "log", "show", "--start"]
    assert "processID == 7" in commands[-1][-1]


def test_evidence_says_when_the_app_never_showed_a_screen(tmp_path, monkeypatch):
    monkeypatch.setattr(check.shutil, "which", lambda _: None)
    (tmp_path / "launched").touch()
    assert "還是沒有畫面" in check.investigate(tmp_path, "01b-1", 7, "device", 0)
    assert "找不到 sample" in (tmp_path / "01b-1-sample-1.txt").read_text(encoding="utf-8")


@pytest.mark.parametrize("scenario,reason", [("late-once", "App 還沒有畫面"), ("blank-once", "同一個顏色")])
def test_early_shot_is_replaced_after_relaunching_with_the_same_arguments(tmp_path, scenario, reason):
    env = dict(fake_simulator(tmp_path, scenario), LAUNCH_WAIT_SECONDS="0")
    result = bash("scripts/ci/ios15-run.sh", "Fake.app", "smoke", cwd=tmp_path, env=env)
    assert result.returncode == 0, result.stdout + result.stderr
    assert reason in result.stderr
    pictures = tmp_path / "screenshots"
    assert {path.name for path in pictures.glob("*.png")} == {"ios15-01-cruise.png", "ios15-05-settings.png"}
    assert [path.name for path in (pictures / "launch").glob("*.png")] == ["ios15-01-cruise-1.png"]
    first, again, settings = json.loads((tmp_path / "sim-state.json").read_text())["launches"]
    assert first == again and "-settings" in settings
    rows = list(csv.reader((pictures / "launch" / "times.csv").open(encoding="utf-8")))[1:]
    assert [(row[0], bool(row[4])) for row in rows] == [
        ("ios15-01-cruise", True), ("ios15-01-cruise", False), ("ios15-05-settings", False)]


@pytest.mark.parametrize("scenario,launches,reason", [
    ("never-ready", 3, "啟動三次"), ("broken-picture", 1, "無法判定")])
def test_picture_without_a_confirmed_screen_never_passes(tmp_path, scenario, launches, reason):
    env = dict(fake_simulator(tmp_path, scenario), LAUNCH_WAIT_SECONDS="0")
    result = bash("scripts/ci/ios15-run.sh", "Fake.app", "smoke", cwd=tmp_path, env=env)
    assert result.returncode != 0, result.stdout
    assert reason in result.stdout and "已截圖" not in result.stdout
    assert len(json.loads((tmp_path / "sim-state.json").read_text())["launches"]) == launches


def test_first_screen_marker_exists_only_in_simulator_builds():
    app = (ROOT / "SpeedCam" / "App" / "SpeedCamApp.swift").read_text(encoding="utf-8")
    capture = (ROOT / "scripts" / "ci" / "simulator-capture.sh").read_text(encoding="utf-8")
    assert "SIMCTL_CHILD_SPEEDCAM_FIRST_SCREEN=" in capture
    simulator = "".join(part.split("#endif")[0] for part in app.split("#if targetEnvironment(simulator)")[1:])
    for name in ("SPEEDCAM_FIRST_SCREEN", "markFirstScreen()"):
        assert name in simulator and app.count(name) == simulator.count(name)

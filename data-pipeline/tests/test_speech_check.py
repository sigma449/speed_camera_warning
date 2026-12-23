import re

from test_workflow_contract import ROOT, script, workflow

speech = script("speech-check.py")
STOPPED, CRITICAL, SECTION = (0.4, "finished 40"), (2, "finished 8"), (4.4, "finished 11")


def check(*events):
    """events 是（插播後幾秒, 訊息）；舊語音 40 字、排隊 18 字，緊急語音 8、11 字。"""
    lines = sorted([(-2, "round app 40 18 8 11"), (0, "interrupt"), *events], key=lambda line: line[0])
    item, = speech.rounds("".join(
        f"2026-12-23 12:00:{10 + at:06.3f} Df SpeedCam[1:2] [tw.speedcammap.app:speech] {text}\n" for at, text in lines))
    return speech.problems(item)


def test_urgent_speech_must_finish_in_order_after_the_interrupted_one():
    assert check(STOPPED, CRITICAL, SECTION) == []
    assert check(STOPPED, (2, "cancelled 8"), SECTION) == ["緊急語音沒有依序念完"]
    assert check(STOPPED, (2, "finished 11"), (4, "finished 8")) == ["緊急語音沒有依序念完"]
    # 卡住：被結束時才回報第一句，第二句不見了
    assert check(STOPPED, (10, "finished 8")) == ["緊急語音沒有依序念完"]
    assert check(STOPPED, CRITICAL, (10, "finished 11")) == ["緊急語音太晚念完"]
    assert check((1.6, "finished 40"), (4, "finished 8"), (6.5, "finished 11")) == [], "剛開機第一次念比較慢"
    assert check(STOPPED, CRITICAL, SECTION, (8, "finished 18")) == ["排隊中的舊語音仍然念出來"]


def test_interrupted_speech_is_judged_by_when_it_stops_not_by_the_event_name():
    for name in ("finished", "cancelled"):
        assert check((0.4, f"{name} 40"), CRITICAL, SECTION) == []
        assert check((2.1, f"{name} 40"), (3, "finished 8"), SECTION) == ["舊語音沒有及時停下來"]
        assert check((-0.5, f"{name} 40"), CRITICAL, SECTION) == ["插播前就念完了，沒有測到插播"]
    assert check(CRITICAL, SECTION) == ["舊語音沒有及時停下來"]


def test_audio_must_stay_on_until_urgent_speech_ends():
    assert check(STOPPED, (1, "session off"), CRITICAL, SECTION) == ["還沒念完就關掉音訊"]
    assert check(STOPPED, CRITICAL, SECTION, (5, "session off")) == []


def test_audio_turned_off_just_before_the_interrupt_is_ignored():
    log = "".join(f"2026-12-23 12:00:{at} Df SpeedCam[1:2] [tw.speedcammap.app:speech] {text}\n" for at, text in (
        ("10.000", "round restart 40 18 8 11"), ("12.000", "session off"), ("12.000", "interrupt"),
        ("12.050", "finished 40"), ("13.700", "finished 8"), ("16.200", "finished 11"), ("16.600", "session off")))
    item, = speech.rounds(log)
    assert speech.problems(item) == []
    assert [name for name, *_ in item["events"]].count("session off") == 1


def test_time_limit_is_shorter_than_the_probe_waits_for_a_stuck_sentence():
    source = (ROOT / "SpeedCam/Alerts/SpeechProbe.swift").read_text(encoding="utf-8")
    wait = re.search(r"speaker\.interrupt\(\)\n(?: *//.*\n)* *await pause\((\d+)\)\n *speaker\.stop\(\)", source)
    assert speech.FINISH_LIMIT < int(wait[1])


def test_scenario_names_match_the_app_probe():
    source = (ROOT / "SpeedCam/Alerts/SpeechProbe.swift").read_text(encoding="utf-8")
    names = re.findall(r"^        case (\w+)$", source.split("private struct Speaker")[0], re.M)
    assert names == [*speech.CHECKED, *speech.CONTROLS]
    assert set(speech.COLD) <= set(names) and set(speech.CHECKED) <= set(speech.COLD)


def test_speech_check_runs_on_both_systems_only_when_asked():
    document = workflow("search-stress.yml")
    job = document["jobs"]["speech"]
    assert job["if"] == "inputs.test == 'speech'" and "needs" not in job
    assert job["strategy"]["matrix"]["system"] == ["ios26", "ios15"]
    steps = workflow("_macos.yml")["jobs"]["run"]["steps"]
    downloads = [step["if"] for step in steps if "download-artifact" in step.get("uses", "")]
    assert downloads and all("!startsWith(inputs.task, 'speech')" in condition for condition in downloads)

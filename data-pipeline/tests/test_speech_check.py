import re

from test_workflow_contract import ROOT, script, workflow

speech = script("speech-check.py")

LOG = """2026-12-23 12:00:00.000 Df SpeedCam[1:2] [tw.speedcammap.app:speech] round {kind} 40 18 8 11
2026-12-23 12:00:{stopped} Df SpeedCam[1:2] [tw.speedcammap.app:speech] {old} 40
2026-12-23 12:00:04.000 Df SpeedCam[1:2] [tw.speedcammap.app:speech] {first} 8
2026-12-23 12:00:07.000 Df SpeedCam[1:2] [tw.speedcammap.app:speech] finished 11
"""


def sample(kind="app", first="finished", old="cancelled", stopped="01.400"):
    return LOG.format(kind=kind, first=first, old=old, stopped=stopped)


def test_urgent_speech_must_finish_in_order_after_the_interrupted_one():
    good, lost = speech.rounds(sample() + sample(kind="immediate", first="cancelled"))
    assert (good["kind"], lost["kind"]) == ("app", "immediate")
    assert good["events"] == [("cancelled", 40, 0.4), ("finished", 8, 3.0), ("finished", 11, 6.0)]
    assert speech.problems(good) == []
    assert speech.problems(lost) == ["緊急語音沒有依序念完"]
    stopped, critical, section = good["events"]
    good["events"] = [stopped, critical, section, ("finished", 18, 9.0)]
    assert speech.problems(good) == ["排隊中的舊語音仍然念出來"]
    good["events"] = [stopped, section, critical]
    assert speech.problems(good) == ["緊急語音沒有依序念完"]


def test_interrupted_speech_is_judged_by_when_it_stops_not_by_the_event_name():
    # iOS 26 在字尾切斷也回報 finished
    assert speech.problems(speech.rounds(sample(old="finished"))[0]) == []
    for old in ("finished", "cancelled"):
        late, early = (speech.rounds(sample(old=old, stopped=at))[0] for at in ("03.100", "00.500"))
        assert speech.problems(late) == ["舊語音沒有及時停下來"]
        assert speech.problems(early) == ["插播前就念完了，沒有測到插播"]
    silent = speech.rounds(sample())[0]
    silent["events"] = silent["events"][1:]
    assert speech.problems(silent) == ["舊語音沒有及時停下來"]


def test_interrupt_times_match_the_app_probe():
    source = (ROOT / "SpeedCam/Alerts/SpeechProbe.swift").read_text(encoding="utf-8")
    listed = re.search(r"for wait in \[([\d., ]+)\]", source)[1]
    assert [float(value) for value in listed.split(",")] == speech.WAITS


def test_speech_check_runs_on_both_systems_only_when_asked():
    document = workflow("search-stress.yml")
    job = document["jobs"]["speech"]
    assert job["if"] == "inputs.test == 'speech'" and "needs" not in job
    assert job["strategy"]["matrix"]["system"] == ["ios26", "ios15"]
    steps = workflow("_macos.yml")["jobs"]["run"]["steps"]
    downloads = [step["if"] for step in steps if "download-artifact" in step.get("uses", "")]
    assert downloads and all("!startsWith(inputs.task, 'speech')" in condition for condition in downloads)

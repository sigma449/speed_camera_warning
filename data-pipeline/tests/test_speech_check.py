from test_workflow_contract import script, workflow

speech = script("speech-check.py")

LOG = """2026-12-23 12:00:00.000 Df SpeedCam[1:2] [tw.speedcammap.app:speech] round {kind} 40 18 8 11
2026-12-23 12:00:01.400 Df SpeedCam[1:2] [tw.speedcammap.app:speech] cancelled 40
2026-12-23 12:00:04.000 Df SpeedCam[1:2] [tw.speedcammap.app:speech] {first} 8
2026-12-23 12:00:07.000 Df SpeedCam[1:2] [tw.speedcammap.app:speech] finished 11
"""


def test_urgent_speech_must_finish_in_order_after_the_interrupted_one():
    good, lost = speech.rounds(LOG.format(kind="app", first="finished") + LOG.format(kind="immediate", first="cancelled"))
    assert (good["kind"], lost["kind"]) == ("app", "immediate")
    assert speech.problems(good) == []
    assert speech.problems(lost) == ["緊急語音沒有依序念完"]
    good["events"].append(("finished", 18))
    assert speech.problems(good) == ["被插播的舊語音仍然念完"]
    good["events"] = [("finished", 11), ("finished", 8)]
    assert speech.problems(good) == ["緊急語音沒有依序念完"]


def test_speech_check_runs_on_both_systems_only_when_asked():
    document = workflow("search-stress.yml")
    job = document["jobs"]["speech"]
    assert job["if"] == "inputs.test == 'speech'" and "needs" not in job
    assert job["strategy"]["matrix"]["system"] == ["ios26", "ios15"]
    steps = workflow("_macos.yml")["jobs"]["run"]["steps"]
    downloads = [step["if"] for step in steps if "download-artifact" in step.get("uses", "")]
    assert downloads and all("!startsWith(inputs.task, 'speech')" in condition for condition in downloads)

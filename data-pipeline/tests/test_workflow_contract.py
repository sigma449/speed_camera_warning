import importlib.util
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

import pytest
import yaml

from ci_contract_helpers import ROOT

WORKFLOWS = ROOT / ".github" / "workflows"


def workflow(name):
    path = WORKFLOWS / name
    assert path.exists(), f"缺少共用 workflow：{name}"
    return yaml.safe_load(path.read_text(encoding="utf-8"))


def events(document):
    return document.get("on", document.get(True, {}))


def script(name):
    path = ROOT / "scripts" / "ci" / name
    assert path.exists(), f"缺少正式 CI 入口：{name}"
    spec = importlib.util.spec_from_file_location(name.removesuffix(".py").replace("-", "_"), path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.mark.parametrize("paths,expected", [
    (["README.md", "docs/SETUP.md", "CLAUDE.md"], False),
    (["docs/ci.md", "SpeedCam/Resources/cameras.json"], True),
    (["scripts/ci/note.md"], True),
    (["project.yml"], True),
    (["Packages/SpeedCamCore/Sources/SpeedCamCore/Models.swift"], True),
    (["data-pipeline/speedcam_data/sources.py"], True),
    (["Shared/SpeedCamActivityView.swift"], True),
    ([".github/workflows/ci.yml"], True),
    (["new-unknown-file"], True),
    ([], True),
])
def test_cross_layer_changes_cannot_skip_ios(paths, expected):
    assert script("classify-changes.py").needs_full_ci(paths) is expected


@pytest.mark.parametrize("path,profile", [
    ("Shared/SpeedCamActivityView.swift", "full"),
    ("SpeedCam/Resources/cameras.json", "full"),
    ("Packages/SpeedCamCore/Tests/SpeedCamCoreTests/ModelsTests.swift", "smoke"),
])
def test_ui_or_resource_changes_expand_capture_profile(path, profile):
    assert script("classify-changes.py").capture_profile([path]) == profile
    caller = workflow("ci.yml")["jobs"]["ios-build"]["with"]["screenshots"]
    assert "needs.changes.outputs.screenshots" in caller

def test_manual_full_override_and_classifier_output(tmp_path):
    module = script("classify-changes.py")
    paths = tmp_path / "paths.json"
    paths.write_text(json.dumps(["docs/SETUP.md"]), encoding="utf-8")
    output = tmp_path / "output.txt"
    environment = dict(os.environ, GITHUB_OUTPUT=str(output), PYTHONUTF8="1")
    for override in ([], ["--full"]):
        output.write_text("", encoding="utf-8")
        result = subprocess.run([sys.executable, module.__file__, "--paths-json", str(paths), *override],
                                capture_output=True, encoding="utf-8", env=environment)
        assert result.returncode == 0, result.stdout + result.stderr
        assert f"full={'true' if override else 'false'}" in output.read_text(encoding="utf-8")


def test_all_workflow_yaml_and_local_call_inputs_are_valid():
    documents = {path.name: workflow(path.name) for path in WORKFLOWS.glob("*.yml")}
    for name, document in documents.items():
        assert document.get("jobs"), name
        for job in document["jobs"].values():
            used = job.get("uses", "")
            if not used.startswith("./.github/workflows/"):
                continue
            child = documents[Path(used).name]
            declared = events(child)["workflow_call"].get("inputs", {})
            supplied = job.get("with", {})
            assert supplied.keys() <= declared.keys(), (name, supplied.keys() - declared.keys())
            assert {key for key, value in declared.items() if value.get("required")} <= supplied.keys(), name
            assert set(job.get("needs", [])) <= document["jobs"].keys(), name


def test_registered_ipa_entry_can_start_branch_acceptance():
    document = workflow("build-ipa.yml")
    assert events(document)["workflow_dispatch"]["inputs"]["acceptance"]["type"] == "boolean"
    acceptance = document["jobs"]["acceptance"]
    assert acceptance["uses"] == "./.github/workflows/_acceptance.yml"
    assert "inputs.acceptance" in acceptance["if"]


def test_only_one_linux_data_bundle_is_used_by_macos_and_tests():
    prepare = workflow("_prepare-data.yml")
    assert prepare["jobs"]["prepare"]["runs-on"] == "ubuntu-latest"
    assert "manifest-sha" in events(prepare)["workflow_call"]["outputs"]
    for name in ("_macos.yml", "_tests.yml"):
        document = workflow(name)
        for job in document["jobs"].values():
            steps = job["steps"]
            assert any(step.get("uses", "").startswith("actions/download-artifact@") for step in steps)
            runs = "\n".join(step.get("run", "") for step in steps)
            assert "data-bundle.py verify" in runs
            assert "build_cameras.py" not in runs
            assert any(step.get("with", {}).get("ref") == "${{ github.sha }}" for step in steps)


def test_a_rerun_cannot_pick_up_the_package_of_a_failed_attempt():
    """同名的有兩份時 GitHub 挑編號最大的，不一定最新；2026-12-31 就因此拿到前一次只有 log 的空包。"""
    steps = workflow("_prepare-data.yml")["jobs"]["prepare"]["steps"]
    upload = next(step for step in steps if step.get("uses", "").startswith("actions/upload-artifact@"))
    assert upload["if"] == "always()"
    assert upload["with"]["name"] == (
        "${{ steps.bundle.outcome == 'success' && 'ci-data' || format('ci-data-failed-{0}', github.run_attempt) }}")
    assert next(step for step in steps if "data-bundle.py prepare" in step.get("run", ""))["id"] == "bundle"


def test_ios_waits_for_both_linux_test_jobs():
    document = workflow("ci.yml")
    assert "tests" in document["jobs"]["ios-build"]["needs"]
    tests = workflow("_tests.yml")["jobs"]
    assert {"core-tests", "pipeline-tests"} <= tests.keys()
    assert "SPEEDCAM_CURRENT_DATABASE_REQUIRED" in json.dumps(tests["core-tests"])
    assert "probe-deadline.swift" in json.dumps(tests["core-tests"])
    assert "changes" in document["jobs"]["data"]["needs"]


def test_ci_python_job_overrides_local_fast_selection():
    steps = workflow("_tests.yml")["jobs"]["pipeline-tests"]["steps"]
    command = next(step["run"] for step in steps if "python -m pytest" in step.get("run", ""))
    arguments = shlex.split(command)
    assert arguments[arguments.index("-m", arguments.index("pytest")) + 1] == "slow or not slow"
    assert "data-pipeline" in arguments


@pytest.mark.parametrize("name,mac,times,last", [
    ("_acceptance.yml", "ios26", 8, None), ("ci.yml", "ios-build", 8, None),
    ("_acceptance.yml", "replay-ios15", 8, "macos-26-intel")])
def test_a_mac_that_never_came_is_asked_for_again_in_the_same_run(name, mac, times, last):
    jobs = workflow(name)["jobs"]
    first, before = jobs[mac], mac
    assert "if" not in first and {"data", "tests"} <= set(first["needs"])
    for number in range(2, times + 1):
        again = jobs[f"{mac}-{number}"]
        assert again["if"] == f"always() && needs.{before}.result == 'abandoned'", "真的失敗不能自動重試到綠"
        assert again["needs"] == [*first["needs"], before]
        # 最後一次改要不缺機器的 Intel，其他都一樣；iOS 26 模擬器在 Intel 上會卡死，不能用
        machine = {"machine": last} if last and number == times else {}
        assert (again["uses"], again["with"]) == (first["uses"], {**first["with"], **machine})
        before = f"{mac}-{number}"
        assert before in jobs["summary"]["needs"]
    assert mac in jobs["summary"]["needs"] and f"{mac}-{times + 1}" not in jobs
    assert last or not any("machine" in job.get("with", {}) for key, job in jobs.items() if key.startswith(mac))


def test_a_single_ipa_build_switches_to_the_machine_that_is_never_short():
    jobs = workflow("build-ipa.yml")["jobs"]
    first, second = jobs["ipa"], jobs["ipa-2"]
    assert second["if"] == "always() && needs.ipa.result == 'abandoned'" and second["needs"] == ["data", "ipa"]
    assert (second["uses"], second["with"]) == (first["uses"], {**first["with"], "machine": "macos-26-intel"})


def test_the_slower_machine_gets_more_time_and_does_not_cancel_the_usual_one():
    mac = workflow("_macos.yml")["jobs"]["run"]
    [step] = [step for step in mac["steps"] if "macos-job.sh" in step.get("run", "")]
    whole, main = (re.fullmatch(r"\$\{\{ inputs\.machine == 'macos-26-intel' && (\d+) \|\| (\d+) \}\}", item["timeout-minutes"]).groups()
                   for item in (mac, step))
    assert all(int(a) >= int(b) + 15 for a, b in zip(whole, main)), "主步驟逾時後還要留時間收證據"
    build = workflow("build-ipa.yml")
    assert "inputs.machine" in build["concurrency"]["group"]
    assert build["jobs"]["acceptance"]["with"]["machine"] == "${{ inputs.machine }}"


def test_acceptance_publishes_the_ipa_only_after_every_independent_gate():
    jobs = workflow("_acceptance.yml")["jobs"]
    module = script("ci-results.py")
    parts = [part for name in ("ios26", "replay-ios15")
             for part in jobs[name]["with"].get("parts", jobs[name]["with"]["label"]).split()]
    assert sorted(["core-tests", "pipeline-tests", *parts]) == sorted(module.FULL_RECORDS)
    assert all(jobs[name]["with"]["acceptance"] is True for name in ("ios26", "replay-ios15"))
    for part in parts:
        assert not part.startswith("replay-") or (ROOT / "scripts" / "ci" / f"route-{part}.json").exists()
    assert "always()" in jobs["summary"]["if"]
    assert set(module.FULL_JOBS) <= set(jobs["summary"]["needs"])

    def uploads(steps, name):
        return [index for index, step in enumerate(steps) if step.get("with", {}).get("name") == name
                and step.get("uses", "").startswith("actions/upload-artifact@")]

    steps = jobs["summary"]["steps"]
    gate = next(index for index, step in enumerate(steps) if "ci-results.py summary" in step.get("run", ""))
    [data], [ipa] = uploads(steps, "SpeedCam-data"), uploads(steps, "SpeedCam-ipa")
    assert gate < data < ipa
    assert not any(steps[index].get("if") or steps[index].get("continue-on-error") for index in (gate, *range(gate + 2, len(steps))))
    mac = workflow("_macos.yml")["jobs"]["run"]["steps"]
    assert len(uploads(mac, "ipa-candidate")) == 1
    for name in ("SpeedCam-data", "SpeedCam-ipa"):
        [index] = uploads(mac, name)
        assert mac[index]["if"] == "inputs.task == 'ipa' && success()", "完整驗收在 Mac 上只能先留候選檔"


def test_manual_workflows_have_non_colliding_concurrency():
    for name in ("build-ipa.yml", "route-probe.yml", "ios15-test.yml", "search-stress.yml", "data.yml"):
        document = workflow(name)
        assert "github.ref" in document["concurrency"]["group"], name
    group = workflow("route-probe.yml")["concurrency"]["group"]
    assert "inputs.cases" in group and "inputs.mode" in group
    assert "tag" in str(workflow("build-ipa.yml")["concurrency"]["cancel-in-progress"])
    assert "concurrency" not in workflow("_macos.yml"), "子 workflow 不可與 caller 互相取消"


def test_exploratory_plans_do_not_wait_for_camera_downloads():
    jobs = workflow("route-probe.yml")["jobs"]
    assert jobs["data"]["if"] == "inputs.mode == 'replay'"
    assert "inputs.mode != 'replay'" in jobs["probe"]["if"]
    assert "needs.data.result == 'success'" in jobs["probe"]["if"]
    steps = workflow("_macos.yml")["jobs"]["run"]["steps"]
    download = next(step for step in steps if step.get("uses", "").startswith("actions/download-artifact@"))
    assert "inputs.mode == 'replay'" in download["if"]


def test_artifacts_survive_failure_and_base64_is_opt_in():
    document = workflow("_macos.yml")
    assert events(document)["workflow_call"]["inputs"]["print-screenshots"]["default"] is False
    steps = document["jobs"]["run"]["steps"]
    evidence = next(step for step in steps if step.get("with", {}).get("name") == "${{ inputs.label }}-evidence")
    assert "always()" in evidence["if"]
    print_step = next(step for step in steps if "print-screenshots.sh" in step.get("run", ""))
    assert "inputs.print-screenshots" in print_step["if"]
    assert any("ci-results.py record" in step.get("run", "") and "always()" in step.get("if", "") for step in steps)


def test_weekly_pr_uses_current_multisource_report():
    steps = workflow("data.yml")["jobs"]["refresh"]["steps"]
    pr = next(step for step in steps if step.get("uses", "").startswith("peter-evans/create-pull-request@"))
    assert pr["with"].get("body-path") == "build/data-pr-body.md"
    assert any("data-pr-body.py" in step.get("run", "") for step in steps)
    # 平常用核對過的門牌快照；每週這次一定要重抓官方原檔比對
    assert "--release --recheck-addresses" in next(step for step in steps if step.get("id") == "bundle")["run"]

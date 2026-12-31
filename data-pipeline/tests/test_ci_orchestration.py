import hashlib
import json
import re
import shlex
import shutil
import subprocess
import zipfile

import pytest

from ci_contract_helpers import ROOT, bash, shell_workspace, tool
from test_additional_sources import douliu_milepost_index
from test_data_release_contract import production_input, real_build, load_bundle
from test_workflow_contract import script, workflow


@pytest.fixture
def acceptance_evidence(production_input, monkeypatch, tmp_path):
    directory = tmp_path / "summary"
    bundle = load_bundle()
    real_build(directory / "ci-data", production_input)
    with (directory / "ci-data" / "data-build.log").open("a", encoding="utf-8") as log:
        log.write("[警告] 合成回退案例：13940 改用 repo 官方快照（非即時）\n")
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    manifest = bundle.create_manifest(directory / "ci-data", commit)
    sha = bundle.sha256(directory / "ci-data" / "manifest.json")
    module = script("ci-results.py")
    needs = {job: {"result": "success"} for job in module.FULL_JOBS}
    needs |= {f"{job}-{number}": {"result": "skipped"} for job in ("ios26", "replay-ios15") for number in (2, 3, 4)}
    for job in module.FULL_RECORDS:
        destination = directory / "evidence" / job
        destination.mkdir(parents=True)
        (destination / "job-result.json").write_text(json.dumps({
            "job": job, "status": "success", "commit": commit, "manifestSHA256": sha,
            "screenshots": "full", "acceptance": True,
        }), encoding="utf-8")
    for suite in ("1108", "1107", "tunnels"):
        (directory / "evidence" / f"replay-{suite}" / "checker-result.json").write_text(json.dumps({
            "suite": suite, "conclusion": "success", "producerExit": 0, "errors": [],
        }), encoding="utf-8")
    ipa = directory / "ipa" / "SpeedCam.ipa"
    ipa.parent.mkdir()
    with zipfile.ZipFile(ipa, "w") as archive:
        archive.write(directory / "ci-data" / "cameras.json", "Payload/SpeedCam.app/cameras.json")
    (directory / "evidence" / "ipa" / "ipa-manifest.json").write_text(json.dumps({
        "commit": commit, "manifestSHA256": sha, "dataSHA256": manifest["hashes"]["cameras.json"],
        "ipaSHA256": bundle.sha256(ipa),
    }), encoding="utf-8")
    monkeypatch.setenv("COMMIT", commit)
    monkeypatch.setenv("MANIFEST_SHA", sha)
    monkeypatch.setenv("GITHUB_STEP_SUMMARY", str(tmp_path / "step-summary.md"))
    monkeypatch.setenv("PYTHONUTF8", "1")
    return module, directory, needs


@pytest.mark.parametrize("fault", ["none", "second-mac", "no-mac", "failed-then-green", "skipped", "missing-part",
                                   "checker", "missing-checker", "duplicate-checker", "commit", "bundle",
                                   "ipa-metadata", "other-ipa", "missing-ipa", "standalone"])
def test_summary_never_promotes_missing_or_failed_gates(acceptance_evidence, monkeypatch, fault):
    module, directory, needs = acceptance_evidence
    if fault == "second-mac":  # 第一次沒分到 Mac，第二次分到並通過
        needs["ios26"]["result"], needs["ios26-2"]["result"] = "abandoned", "success"
    if fault == "no-mac":
        for name in ("replay-ios15", "replay-ios15-2", "replay-ios15-3", "replay-ios15-4"):
            needs[name]["result"] = "abandoned"
    if fault == "failed-then-green":
        needs["ios26"]["result"], needs["ios26-2"]["result"] = "failure", "success"
    if fault == "skipped":
        needs["replay-ios15"]["result"] = "skipped"
    if fault == "missing-part":
        (directory / "evidence" / "ios15" / "job-result.json").unlink()
    if fault == "other-ipa":  # 內嵌資料相同，但不是 Mac 上核對過的那一份
        with zipfile.ZipFile(directory / "ipa" / "SpeedCam.ipa", "a") as archive:
            archive.writestr("Payload/SpeedCam.app/other", "changed")
    if fault == "missing-ipa":
        (directory / "ipa" / "SpeedCam.ipa").unlink()
    if fault in ("checker", "missing-checker", "duplicate-checker"):
        path = directory / "evidence" / "replay-1108" / "checker-result.json"
        report = json.loads(path.read_text(encoding="utf-8"))
        if fault == "checker":
            report["conclusion"] = "failure"
            report["errors"] = ["導航 99/100"]
            path.write_text(json.dumps(report), encoding="utf-8")
        elif fault == "missing-checker":
            path.unlink()
        else:
            copy = directory / "extra"
            copy.mkdir()
            (copy / path.name).write_text(json.dumps(report), encoding="utf-8")
    if fault == "commit":
        path = directory / "evidence" / "core-tests" / "job-result.json"
        row = json.loads(path.read_text(encoding="utf-8"))
        row["commit"] = "0" * 40
        path.write_text(json.dumps(row), encoding="utf-8")
    if fault == "standalone":
        path = directory / "evidence" / "ipa" / "job-result.json"
        row = json.loads(path.read_text(encoding="utf-8"))
        row["acceptance"] = False
        path.write_text(json.dumps(row), encoding="utf-8")
    if fault == "bundle":
        with (directory / "ci-data" / "cameras.json").open("ab") as output:
            output.write(b"changed")
    if fault == "ipa-metadata":
        path = directory / "evidence" / "ipa" / "ipa-manifest.json"
        row = json.loads(path.read_text(encoding="utf-8"))
        row["dataSHA256"] = "0" * 64
        path.write_text(json.dumps(row), encoding="utf-8")
    monkeypatch.setenv("NEEDS_JSON", json.dumps(needs))
    passed = fault in ("none", "second-mac")
    assert module.main(["summary", "--scope", "acceptance", "--directory", str(directory)]) == (0 if passed else 1)
    report = json.loads((directory / "acceptance-result.json").read_text(encoding="utf-8"))
    assert report["conclusion"] == ("success" if passed else "failure")
    assert report["ipaArtifact"] == ("SpeedCam-ipa" if passed else None)


def test_docs_only_summary_does_not_claim_build_or_replay(monkeypatch, tmp_path, capsys):
    module = script("ci-results.py")
    monkeypatch.setenv("COMMIT", "a" * 40)
    monkeypatch.setenv("NEEDS_JSON", json.dumps({
        "changes": {"result": "success", "outputs": {"full": "false"}},
        "data": {"result": "skipped"}, "tests": {"result": "skipped"}, "ios-build": {"result": "skipped"},
    }))
    assert module.main(["summary", "--scope", "ci", "--directory", str(tmp_path)]) == 0
    assert "只有文件變更" in capsys.readouterr().out


def test_weekly_pr_body_preserves_multisource_license_counts_and_fallback(acceptance_evidence, monkeypatch):
    _, directory, _ = acceptance_evidence
    monkeypatch.setenv("PYTHONIOENCODING", "utf-8")
    manifest = directory / "ci-data" / "manifest.json"
    output = directory / "body.md"
    module = script("data-pr-body.py")
    commit = json.loads(manifest.read_text(encoding="utf-8"))["commit"]
    assert module.main(["--directory", str(manifest.parent), "--output", str(output),
                        "--commit", commit, "--manifest-sha", hashlib.sha256(manifest.read_bytes()).hexdigest()]) == 0
    body = output.read_text(encoding="utf-8")
    assert "ODbL" in body and "地方公告" in body and "斗六" in body
    assert "| douliu-mobile |" in body and "13940 改用 repo 官方快照" in body
    assert "509 點／72" in body and "不是只有警政署" in body


@pytest.mark.parametrize("changed", ["none", "camera", "source"])
def test_weekly_step_does_not_open_date_only_prs(acceptance_evidence, tmp_path, changed):
    _, directory, _ = acceptance_evidence
    _, environment = shell_workspace(tmp_path)
    shutil.copytree(directory / "ci-data", tmp_path / "build" / "ci-data")
    target = tmp_path / "SpeedCam" / "Resources" / "cameras.json"
    target.parent.mkdir(parents=True)
    old = json.loads((directory / "ci-data" / "cameras.json").read_text(encoding="utf-8"))
    old["generatedAt"] = "2000-01-01T00:00:00Z"
    if changed == "camera":
        old["cameras"][0]["speedLimit"] = 10
    if changed == "source":
        old["sources"].append("舊來源")
    target.write_text(json.dumps(old, ensure_ascii=False), encoding="utf-8")
    previous = target.read_bytes()
    steps = workflow("data.yml")["jobs"]["refresh"]["steps"]
    body = next(step["run"] for step in steps if "data-pr-body.py" in step.get("run", ""))
    data_directory = shlex.quote(str(tmp_path / "build" / "ci-data"))
    body = body.replace("scripts/ci/data-bundle.py verify",
                        shlex.quote(str(ROOT / "scripts" / "ci" / "data-bundle.py")) + " verify --directory " + data_directory)
    body = body.replace("scripts/ci/data-pr-body.py",
                        shlex.quote(str(ROOT / "scripts" / "ci" / "data-pr-body.py")) + " --directory " + data_directory)
    runner = tmp_path / "weekly-step.sh"
    runner.write_text("set -euo pipefail\n" + body, encoding="utf-8", newline="\n")
    result = bash(str(runner), cwd=tmp_path, env=environment)
    assert result.returncode == 0, result.stdout + result.stderr
    assert target.read_bytes() == (previous if changed == "none" else (directory / "ci-data" / "cameras.json").read_bytes())


def test_failed_xcode_producer_is_nonzero_and_keeps_complete_log(tmp_path):
    tools, environment = shell_workspace(tmp_path)
    for name in ("brew", "xcodegen"):
        tool(tools, name, "exit 0")
    tool(tools, "xcodebuild", "printf 'FULL-FIRST\\nwarning: middle\\nerror: expected\\nFULL-LAST\\n'; exit 42")
    environment.update(CI_TASK="ios26", CI_LABEL="build-contract", CAPTURE_SCENARIOS="none")
    result = bash("scripts/ci/macos-job.sh", cwd=tmp_path, env=environment)
    assert result.returncode == 42, result.stdout + result.stderr
    log = (tmp_path / "build" / "evidence" / "build-contract" / "build.log").read_text(encoding="utf-8")
    assert log.startswith("FULL-FIRST\n") and log.endswith("FULL-LAST\n") and "error: expected" in log


@pytest.mark.parametrize("task,screenshots,booted", [("ios26", "full", True), ("ios26", "none", False), ("ios15", "full", False)])
def test_simulator_boots_while_the_app_is_still_building(tmp_path, task, screenshots, booted):
    """iOS 26 模擬器開機和建置同時進行，不是建置完才開；不拍照或用不到就不開。"""
    tools, environment = shell_workspace(tmp_path)
    # 工具要先裝好：和開機同時進行時，平常 7 秒的 brew 變成 200 秒
    for name in ("brew", "xcodegen"):
        tool(tools, name, "command -p sleep 0.5; [[ ! -f simulator-calls ]] || exit 44")
    tool(tools, "xcrun", '''if [[ "$2" == list ]]; then
  echo '{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": [{"name": "iPhone 17", "udid": "test-device"}]}}'
else
  echo "$*" >> simulator-calls
fi''')
    # 建置要等到模擬器已經開始開機才結束；改回先建置再開機，這裡就等不到
    tool(tools, "xcodebuild", '''for attempt in {1..100}; do
  if [[ -f simulator-calls || "${EXPECT_BOOT}" == no ]]; then exit 42; fi
  command -p sleep 0.1
done
exit 43''')
    environment.update(CI_TASK=task, CI_LABEL="boot-contract", CAPTURE_SCENARIOS=screenshots,
                       EXPECT_BOOT="yes" if booted else "no")
    result = bash("scripts/ci/macos-job.sh", cwd=tmp_path, env=environment)
    assert result.returncode == 42, result.stdout + result.stderr
    calls = tmp_path / "simulator-calls"
    assert (calls.read_text(encoding="utf-8") if calls.exists() else "") == ("simctl boot test-device\n" if booted else "")


@pytest.mark.parametrize("problem", [None, "curl", "shasum"])
def test_prebuilt_xcodegen_is_used_only_when_it_matches_the_recorded_checksum(tmp_path, problem):
    tools, environment = shell_workspace(tmp_path)
    tool(tools, "curl", "exit 22" if problem == "curl" else 'while [[ "$1" != -o ]]; do shift; done; echo zip > "$2"')
    tool(tools, "shasum", "cat >> checksum; exit " + ("1" if problem == "shasum" else "0"))
    tool(tools, "unzip", '''mkdir -p "$4/xcodegen/bin"
printf '#!/usr/bin/env bash\\necho Version: test\\n' > "$4/xcodegen/bin/xcodegen"
chmod +x "$4/xcodegen/bin/xcodegen"''')
    tool(tools, "brew", 'echo "$*" >> brew-calls')
    for _ in range(2):
        result = bash("scripts/ci/install-xcodegen.sh", "build/tools", cwd=tmp_path, env=environment)
        assert result.returncode == 0, result.stdout + result.stderr
    brew = tmp_path / "brew-calls"
    assert brew.exists() == bool(problem) and (tmp_path / "build/tools/xcodegen/bin/xcodegen").exists() == (not problem)
    if problem != "curl":
        checks = (tmp_path / "checksum").read_text(encoding="utf-8").splitlines()
        assert len(checks) == (2 if problem else 1), "已經有了就不重抓"
        assert re.fullmatch(r"[0-9a-f]{64}  build/tools/xcodegen\.zip", checks[0])


@pytest.mark.parametrize("installed", [True, False])
def test_ios15_simulator_is_installed_during_the_build_and_awaited_before_use(tmp_path, installed):
    tools, environment = shell_workspace(tmp_path)
    for name in ("brew", "xcodegen"):
        tool(tools, name, "exit 0")
    scripts = tmp_path / "scripts" / "ci"
    (scripts / "install-ios15-runtime.sh").write_text(
        "echo 開始 >> order\nwhile [[ ! -f built ]]; do command -p sleep 0.1; done\ncommand -p sleep 0.5\n"
        f"echo 裝好 >> order; echo 安裝紀錄; exit {0 if installed else 9}\n", encoding="utf-8", newline="\n")
    (scripts / "check-min-os.sh").write_text("exit 0\n", encoding="utf-8", newline="\n")
    (scripts / "ios15-run.sh").write_text("echo 執行 >> order\n", encoding="utf-8", newline="\n")
    # 建置要看到安裝已經開始才結束；改回建置完才安裝，這裡就等不到
    tool(tools, "xcodebuild", '''for attempt in {1..100}; do
  if [[ -f order ]]; then echo 建置完 >> order; touch built; exit 0; fi
  command -p sleep 0.1
done
exit 43''')
    environment.update(CI_TASK="ios15", CI_LABEL="runtime-contract", CAPTURE_SCENARIOS="full")
    result = bash("scripts/ci/macos-job.sh", cwd=tmp_path, env=environment)
    assert result.returncode == (0 if installed else 9), result.stdout + result.stderr
    assert "安裝紀錄" in result.stdout
    assert (tmp_path / "order").read_text(encoding="utf-8").split() == ["開始", "建置完", "裝好", *(["執行"] if installed else [])]


def test_a_simulator_that_is_not_ready_yet_does_not_stop_the_build(tmp_path):
    tools, environment = shell_workspace(tmp_path)
    for name in ("brew", "xcodegen"):
        tool(tools, name, "exit 0")
    tool(tools, "xcrun", "echo CoreSimulator 還沒好 >&2; exit 3")
    tool(tools, "xcodebuild", "echo 有開始建置; exit 42")
    environment.update(CI_TASK="ios26", CI_LABEL="boot-contract", CAPTURE_SCENARIOS="full")
    result = bash("scripts/ci/macos-job.sh", cwd=tmp_path, env=environment)
    assert result.returncode == 42 and "有開始建置" in result.stdout, result.stdout + result.stderr
    assert "等建置完再開機" in result.stdout


def test_one_mac_does_every_part_and_still_fails_when_one_part_failed(tmp_path):
    tools, environment = shell_workspace(tmp_path)
    (tmp_path / "scripts" / "ci" / "route-probe.sh").write_text(
        "set -euo pipefail\nmkdir -p build/route-probe\necho \"回放 $1 $2\"\n"
        "printf '%s' \"${CI_LABEL}\" > build/route-probe/checker-result.json\n"
        "[[ \"${CI_LABEL}\" != replay-1107 ]]\n", encoding="utf-8", newline="\n")
    for name in ("brew", "xcodegen"):
        tool(tools, name, "exit 0")
    tool(tools, "xcodebuild", "echo 建置失敗; exit 42")
    environment.update(CI_TASK="parts", CI_LABEL="second-mac", CI_PARTS="replay-1107 replay-tunnels ipa",
                       COMMIT="a" * 40, MANIFEST_SHA="b" * 64, ACCEPTANCE="true", CAPTURE_SCENARIOS="full")
    result = bash("scripts/ci/macos-job.sh", cwd=tmp_path, env=environment)
    assert result.returncode == 1, result.stdout + result.stderr
    evidence = tmp_path / "build" / "evidence"
    reports = {part: json.loads((evidence / part / "job-result.json").read_text(encoding="utf-8"))
               for part in ("replay-1107", "replay-tunnels", "ipa")}
    assert {part: report["status"] for part, report in reports.items()} == {
        "replay-1107": "failure", "replay-tunnels": "success", "ipa": "failure"}
    assert all(report["job"] == part and report["acceptance"] is True for part, report in reports.items())
    for part in ("replay-1107", "replay-tunnels"):
        assert (evidence / part / "route-probe" / "checker-result.json").read_text(encoding="utf-8") == part
        assert (evidence / part / "run.log").read_text(encoding="utf-8") == f"回放 replay scripts/ci/route-{part}.json\n"
    assert "建置失敗" in (evidence / "ipa" / "run.log").read_text(encoding="utf-8")
    assert not (tmp_path / "build" / "route-probe").exists()


def test_diagnostic_timeout_keeps_partial_output(monkeypatch, tmp_path):
    module = script("collect-diagnostics.py")
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(module.Path, "home", staticmethod(lambda: tmp_path))
    monkeypatch.setattr(module.platform, "platform", lambda: "fixture")
    (tmp_path / "screenshots").mkdir()
    (tmp_path / "screenshots" / "simulator-udid.txt").write_text("fixture-udid", encoding="utf-8")
    commands = []

    def run(command, **kwargs):
        commands.append(command)
        if command[0] == "xcodebuild":
            raise subprocess.TimeoutExpired(command, 90, output=b"PARTIAL-FIRST\nPARTIAL-LAST\n")
        return subprocess.CompletedProcess(command, 0, stdout=b"complete\n")

    monkeypatch.setattr(module.subprocess, "run", run)
    assert module.main(["--label", "timeout-contract"]) == 0
    directory = tmp_path / "build" / "evidence" / "timeout-contract"
    log = (directory / "xcode-version.log").read_text(encoding="utf-8")
    assert log.startswith("PARTIAL-FIRST\nPARTIAL-LAST\n") and "timed out" in log
    statuses = json.loads((directory / "diagnostic-status.json").read_text(encoding="utf-8"))
    assert "timed out" in statuses["xcode-version"] and statuses["simulator-list"] == 0
    app_query = next(command for command in commands if "show" in command)
    assert app_query[3] == "fixture-udid" and "--info" in app_query and "--debug" in app_query
    assert (directory / "app-log.log").read_bytes() == b"complete\n"

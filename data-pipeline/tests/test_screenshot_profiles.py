import json

import pytest

from ci_contract_helpers import ROOT, bash, fake_simulator, shell_workspace


@pytest.mark.parametrize("profile,entry", [
    pytest.param("smoke", "screenshots.sh", marks=pytest.mark.slow),
    ("smoke", "ios15-run.sh"),
    pytest.param("full", "screenshots.sh", marks=pytest.mark.slow),
    pytest.param("full", "ios15-run.sh", marks=pytest.mark.slow),
    ("none", "screenshots.sh"), ("none", "ios15-run.sh"),
    ("invalid", "screenshots.sh"), ("invalid", "ios15-run.sh"),
])
def test_real_screenshot_entry_honors_selected_profile(tmp_path, entry, profile):
    environment = fake_simulator(tmp_path, "good")
    result = bash(f"scripts/ci/{entry}", "Fake.app", profile, cwd=tmp_path, env=environment,
                  timeout=300 if profile == "full" else 60)
    images = list((tmp_path / "screenshots").glob("*.png"))
    assert result.returncode == (64 if profile == "invalid" else 0), result.stdout + result.stderr
    assert "未取得畫面狀態" not in result.stdout, result.stdout
    ios15 = entry == "ios15-run.sh"
    speed_prefix = "ios15-23" if ios15 else "54"
    demo_speed = "ios15-02b-demo-speed-page.png" if ios15 else "02b-demo-speed-page.png"
    if profile == "smoke":
        assert 1 <= len(images) <= 5, "日常 smoke 不能仍拍全套"
        assert not any("-route-" in path.name or "3d" in path.name for path in images)
        assert not any(path.name == demo_speed or path.name.startswith(f"{speed_prefix}-") for path in images)
    elif profile == "full":
        # 2026-12-28：最大傾角 9 張、設定主畫面的行車紀錄開關 2 張；2026-12-29：走國道3甲的預覽 1 張；
        # 2026-12-30：路線回放 8 張
        assert len(images) == (161 if ios15 else 206)
        assert (tmp_path / "screenshots" / ("ios15-12b-preview-freeway-3a.png" if ios15 else "19b-preview-freeway-3a.png")).exists()
        checked = (tmp_path / "screenshots" / "launch" / "times.csv").read_text(encoding="utf-8").splitlines()[1:]
        launches = json.loads((tmp_path / "sim-state.json").read_text())["launches"]
        if not ios15:  # iOS 26 的搜尋壓測自己啟動 App，另有完成檢查
            launches = [arguments for arguments in launches if "-typeSearch" not in arguments]
        assert len(checked) == len(launches), "每次啟動都要等 App 有畫面"
        assert all(line.split(",")[2] == "正常" for line in checked), "正常啟動不能重來"
        assert (tmp_path / "screenshots" / demo_speed).exists()
        assert not any(path.name.startswith(("35-", "36-", "37-", "38-", "ios15-14-", "ios15-16-")) for path in images)
        prefix = "ios15-17-user-camera" if entry == "ios15-run.sh" else "47-user-camera"
        scenarios = ("place", "fixed", "fixed-current", "redLight", "redLight-current", "both",
                     "official", "added", "modified", "settings", "empty",
                     "quick-button", "quick-confirmation", "quick-navigation", "quick-camera",
                     "quick-section", "unset", "unset-edit")
        for scenario in scenarios:
            for text in ("normal", "large-text"):
                assert (tmp_path / "screenshots" / f"{prefix}-{scenario}-{text}-375.png").exists()
        for text in ("normal", "large-text"):
            for section in ("modified", "hidden"):
                assert (tmp_path / "screenshots" / f"{prefix}-settings-{section}-{text}-375.png").exists()
        for scenario in ("fixed", "fixed-current", "redLight", "redLight-current", "both", "modified", "unset-edit"):
            assert (tmp_path / "screenshots" / f"{prefix}-{scenario}-bottom-large-text-375.png").exists()
        if entry == "screenshots.sh":
            # 照相超速橫幅要有「超速！」字樣，一般與放大文字都要拍到
            for name in ("49-banners-navigation-overspeed-375", "50-banners-navigation-overspeed-large-text-375"):
                assert (tmp_path / "screenshots" / f"{name}.png").exists()
        beep_prefix = "ios15-18-beep-interval" if entry == "ios15-run.sh" else "48-beep-interval"
        places_prefix = "ios15-19-saved-places" if entry == "ios15-run.sh" else "51-saved-places"
        for scenario in ("search", "assign", "card", "card-menu", "settings", "rename", "banner-style"):
            for text in ("normal", "large-text"):
                assert (tmp_path / "screenshots" / f"{places_prefix}-{scenario}-{text}-375.png").exists()
        trip_prefix = "ios15-20-trip-log" if entry == "ios15-run.sh" else "52-trip-log"
        for scenario in ("list", "empty", "recording", "settings"):
            for text in ("normal", "large-text"):
                assert (tmp_path / "screenshots" / f"{trip_prefix}-{scenario}-{text}-375.png").exists()
        ride_prefix = "ios15-22-ride" if entry == "ios15-run.sh" else "53-ride"
        for scenario in ("recording", "summary", "list", "empty", "settings"):
            for text in ("normal", "large-text"):
                assert (tmp_path / "screenshots" / f"{ride_prefix}-{scenario}-{text}-375.png").exists()
        assert {path.name for path in images if path.name.startswith(f"{ride_prefix}-lean")} == {
            *(f"{ride_prefix}-lean{state}-middle-normal-375.png"
              for state in ("", "-selected", "-pocket", "-mixed", "-one-side", "-none", "-computing")),
            *(f"{ride_prefix}-lean{state}-middle-large-text-375.png" for state in ("-pocket", "-mixed")),
        }
        assert {path.name for path in images if path.name.startswith(f"{ride_prefix}-replay")} == {
            *(f"{ride_prefix}-replay{state}-normal-375.png"
              for state in ("", "-fast", "-right", "-pocket", "-car", "-tunnel", "-dark")),
            f"{ride_prefix}-replay-pocket-large-text-375.png",
        }
        assert not any(path.name.startswith(f"{ride_prefix}-button-") for path in images)
        normal_speed = ("cruise", "parked", "camera", "overspeed", "section", "section-fast", "zero", "approach", "tech", "stopped",
                        "motion-settings")
        large_speed = ("camera", "section-fast", "stopped", "motion-settings")
        assert {path.name for path in images if path.name.startswith(f"{speed_prefix}-")} == {
            *(f"{speed_prefix}-speed-{scenario}-normal-375.png" for scenario in normal_speed),
            *(f"{speed_prefix}-speed-{scenario}-large-text-375.png" for scenario in large_speed),
            *(f"{speed_prefix}-controls-{page}-{text}-375.png"
              for page in ("idle", "more") for text in ("normal", "large-text")),
            *(f"{speed_prefix}-motion-{motion}{later}-normal-375.png"
              for motion in ("road", "sides", "stars", "off") for later in ("", "-later")),
        }
        if entry == "screenshots.sh":
            for name in ("29b-banners-navigation-camera-badge-375", "49b-banners-navigation-overspeed-badge-375",
                         "33b-banners-navigation-camera-badge-large-text-375",
                         "50b-banners-navigation-overspeed-badge-large-text-375"):
                assert (tmp_path / "screenshots" / f"{name}.png").exists()
        for scenario in ("min", "default", "max", "distances"):
            for text in ("normal", "large-text"):
                assert (tmp_path / "screenshots" / f"{beep_prefix}-{scenario}-{text}-375.png").exists()
    else:
        assert not images


@pytest.mark.parametrize("profile,styles", [("full", False), ("all", True), ("styles", True), ("gallery", False)])
def test_profiles_include_internal_styles_only_when_explicit(tmp_path, profile, styles):
    tools, environment = shell_workspace(tmp_path)
    script = ROOT / "scripts" / "ci" / "capture-groups.sh"
    assert script.exists(), "尚未拆出正式情境選擇器"
    result = bash("-c", 'source scripts/ci/capture-groups.sh; configure_capture "$1"; selected styles',
                  "profiles", profile, cwd=tmp_path, env=environment)
    assert result.returncode == (0 if styles else 1), result.stdout + result.stderr


@pytest.mark.parametrize("failed_size", ["large", "accessibility-large"])
def test_user_camera_capture_does_not_claim_large_text_if_setting_the_size_fails(tmp_path, failed_size):
    _, environment = shell_workspace(tmp_path)
    environment["FAILED_SIZE"] = failed_size
    result = bash("-c", '''
set -euo pipefail
source scripts/ci/user-camera-screenshots.sh
UDID=test-device
launch_app() { :; }
sleep() { :; }
shot() { printf '%s\\n' "$1"; }
xcrun() { [[ "${!#}" != "${FAILED_SIZE}" ]]; }
capture_user_camera_edits probe
''', cwd=tmp_path, env=environment)
    assert result.returncode != 0, result.stdout + result.stderr
    assert "無法設定我的照相點截圖的文字大小" in result.stdout
    assert "-large-text-375" not in result.stdout


@pytest.mark.parametrize("failed_size", ["large", "accessibility-large"])
def test_beep_capture_does_not_claim_large_text_if_setting_the_size_fails(tmp_path, failed_size):
    _, environment = shell_workspace(tmp_path)
    environment["FAILED_SIZE"] = failed_size
    result = bash("-c", '''
set -euo pipefail
source scripts/ci/beep-settings-screenshots.sh
UDID=test-device
launch_app() { :; }
sleep() { :; }
shot() { printf '%s\\n' "$1"; }
xcrun() { [[ "${!#}" != "${FAILED_SIZE}" ]]; }
capture_beep_settings probe
''', cwd=tmp_path, env=environment)
    assert result.returncode != 0, result.stdout + result.stderr
    assert "無法設定嗶聲滑桿截圖的文字大小" in result.stdout
    assert "-large-text-375" not in result.stdout


@pytest.mark.parametrize("failed_size", ["large", "accessibility-large"])
def test_saved_places_capture_does_not_claim_large_text_if_setting_the_size_fails(tmp_path, failed_size):
    _, environment = shell_workspace(tmp_path)
    environment["FAILED_SIZE"] = failed_size
    result = bash("-c", '''
set -euo pipefail
source scripts/ci/saved-places-screenshots.sh
UDID=test-device
launch_app() { :; }
sleep() { :; }
shot() { printf '%s\\n' "$1"; }
xcrun() { [[ "${!#}" != "${FAILED_SIZE}" ]]; }
capture_saved_places probe
''', cwd=tmp_path, env=environment)
    assert result.returncode != 0, result.stdout + result.stderr
    assert "無法設定常用地點截圖的文字大小" in result.stdout
    assert "-large-text-375" not in result.stdout


@pytest.mark.parametrize("script,function,label", [("trip-log", "capture_trip_log", "行車紀錄"),
                                                   ("ride", "capture_rides", "路線記錄"),
                                                   ("speed-page", "capture_speed_page", "測速頁")])
@pytest.mark.parametrize("failed_size", ["large", "accessibility-large"])
def test_captures_do_not_claim_large_text_if_setting_the_size_fails(tmp_path, failed_size, script, function, label):
    _, environment = shell_workspace(tmp_path)
    environment["FAILED_SIZE"] = failed_size
    result = bash("-c", f"source scripts/ci/{script}-screenshots.sh; CAPTURE={function}" + '''
set -euo pipefail
UDID=test-device
launch_app() { :; }
sleep() { :; }
shot() { printf '%s\\n' "$1"; }
xcrun() { [[ "${!#}" != "${FAILED_SIZE}" ]]; }
"${CAPTURE}" probe
''', cwd=tmp_path, env=environment)
    assert result.returncode != 0, result.stdout + result.stderr
    assert f"無法設定{label}截圖的文字大小" in result.stdout
    assert "-large-text-375" not in result.stdout


def test_speed_page_capture_restores_text_size_after_screenshot_failure(tmp_path):
    _, environment = shell_workspace(tmp_path)
    result = bash("-c", '''
set -euo pipefail
source scripts/ci/speed-page-screenshots.sh
UDID=test-device
launch_app() { :; }
sleep() { :; }
shot() { [[ "$1" != "probe-speed-camera-large-text-375" ]]; }
xcrun() { printf '%s\\n' "${!#}"; }
capture_speed_page probe
''', cwd=tmp_path, env=environment)
    assert result.returncode != 0, result.stdout + result.stderr
    assert result.stdout.splitlines() == ["large", "accessibility-large", "large"]

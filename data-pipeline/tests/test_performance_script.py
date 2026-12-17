import pytest

from test_workflow_contract import events, script, workflow

performance = script("performance.py")


def test_summary_separates_cpu_level_from_memory_growth():
    # 每 2 秒用 0.5 秒 CPU、畫面服務 0.2 秒；記憶體先升後平。
    samples = [(2 * i, 10 + 0.5 * i, (100 + min(i, 20)) * performance.MB, i * 4_000_000, i * 20, 0.2 * i, 3 * i, 10 * i)
               for i in range(61)]
    result = performance.summarize(samples)
    assert result["cpuPercent"] == result["cpuPercentP95"] == 25
    assert result["renderPercent"] == 10 and result["hostBusyPercent"] == 30
    assert result["instructionsPerSecondM"] == 2 and result["wakeupsPerSecond"] == 10
    assert (result["memoryStartMB"], result["memoryEndMB"], result["memoryMaxMB"]) == (100, 120, 120)
    assert result["memorySlopeMBPerMinute"] > 1
    assert result["memorySlopeLastThirdMBPerMinute"] == 0


def test_steady_leak_is_visible_in_the_last_third():
    samples = [(2 * i, i, (100 + i / 10) * performance.MB, 0, 0, 0, 0, i) for i in range(61)]
    assert performance.summarize(samples)["memorySlopeLastThirdMBPerMinute"] == pytest.approx(3)


def test_route_follows_the_centre_line_of_zigzag_mileposts():
    def zigzag(length, side=0.0001, count=40):
        return [[24 + length / 111_320 * i / count, 120.5 + side * (i % 2)] for i in range(count + 1)]
    fast = [{"id": "a", "path": zigzag(3_000), "speedLimit": 90}, {"id": "b", "path": zigzag(8_000), "speedLimit": 90},
            {"id": "c", "path": zigzag(20_000), "speedLimit": 40}, {"id": "d", "speedLimit": 100}]
    section, route = performance.driving_route({"sections": fast})
    assert section == "b", "只看速限 80 以上"
    assert {round(lon, 7) for _, lon in route[2:-1]} == {120.50005}, "不能沿著左右跳的里程牌開"
    assert performance.meters(route[0], route[1]) == pytest.approx(1_000, rel=0.01)
    assert route[0][0] < route[1][0], "要從區間前面開過來"
    preferred = {"id": performance.SECTION, "path": zigzag(2_000), "speedLimit": 90}
    assert performance.driving_route({"sections": fast + [preferred]})[0] == performance.SECTION
    with pytest.raises(ValueError):
        performance.driving_route({"sections": []})


def test_performance_run_uses_the_same_verified_data_on_both_systems():
    document = workflow("search-stress.yml")
    assert events(document)["workflow_dispatch"]["inputs"]["test"]["default"] == "search"
    job = document["jobs"]["performance"]
    assert job["needs"] == ["data"] and job["strategy"]["matrix"]["system"] == ["ios26", "ios15"]
    assert "manifest-sha" in job["with"]
    assert "performance" in document["jobs"]["data"]["if"] and "search" in document["jobs"]["stress"]["if"]

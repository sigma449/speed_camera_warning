"""方向核對：官方只寫東西南北，App 要的是道路實際走向（差 45 度以上就不會提醒）。"""
import csv
import math
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))

import build_cameras  # noqa: E402
from speedcam_data import additional_sources as extra, camera_directions as cd, camera_roads as cr  # noqa: E402
from speedcam_data.normalize import Camera  # noqa: E402
from speedcam_data.source_merge import SourceReport, merge_sources  # noqa: E402

ORIGIN = (24.98, 121.30)


def at(east: float, north: float) -> tuple[float, float]:
    return (ORIGIN[0] + north / 110_574, ORIGIN[1] + east / (111_320 * math.cos(math.radians(ORIGIN[0]))))


def straight(bearing: float, before: float = 800, after: float = 800) -> list[tuple[float, float]]:
    """經過原點、朝 bearing 走的直路。"""
    x, y = math.sin(math.radians(bearing)), math.cos(math.radians(bearing))
    return [at(-x * before, -y * before), at(x * after, y * after)]


def cam(name="c", heading=None, axis=None, address="中正路100號前", kind="fixed", limit=50, point=ORIGIN, source=None):
    return Camera(id=name, type=kind, lat=point[0], lon=point[1], heading=heading, axis=axis, speedLimit=limit,
                  address=address, city="桃園市", district="桃園區", source=source)


def aligned(cameras, roads):
    encoded = {key: [cr.encode(line) for line in lines] for key, lines in roads.items()}
    return cd.align(cameras, encoded, log=lambda *_: None)


def off(a, b):
    return abs((a - b + 180) % 360 - 180)


# MARK: - 來源的方向欄

@pytest.mark.parametrize("text,heading,axis", [
    ("往北", 0, None), ("往南方向", 180, None), ("往 東", 90, None), ("北上車道", 0, None), ("南下車道", 180, None),
    ("北向南、南向北", None, 0), ("東向西、西向東", None, 90), ("西向東、東向西", None, 90),
])
def test_source_direction_reads_wordings_that_used_to_be_dropped(text, heading, axis):
    direction, note = extra._source_direction(text, SourceReport(), "s", "k")
    assert note == ""
    assert extra.parse_direction(direction) == heading
    assert (extra.parse_axis(direction) if heading is None else None) == axis


@pytest.mark.parametrize("text", ["雙向", "往楊梅方向", "往迴龍(北)", "東側", "西往北", "北向東、東向北", "北向南、東向西",
                                  "往桃園市區方向"])
def test_source_direction_does_not_guess(text):
    direction, note = extra._source_direction(text, SourceReport(), "s", "k")
    assert (direction, note != "") == ("", True)


# MARK: - 同一支設備的兩份公告

def test_same_spot_with_unreadable_direction_becomes_one_camera_for_both_directions():
    base = cam("7320", address="春日路與民光東路口")
    new = cam("178168", heading=0, kind="tech", address="春日路與民光東路口（北側）", source="178168")
    new.enforcementItems = "超速、闖紅燈"
    merged = merge_sources([base], [new], SourceReport())
    assert [c.id for c in merged] == ["7320"]
    assert (merged[0].heading, merged[0].axis) == (None, None)
    assert merged[0].enforces_speed and "闖紅燈" in merged[0].enforcementItems


@pytest.mark.parametrize("change", ["far", "limit", "no-limit", "red-light", "other-way", "mobile"])
def test_same_spot_rule_keeps_devices_that_may_be_different(change):
    base, new = cam("7320"), cam("178168", heading=0, address="別的地址", source="178168")
    if change == "far":
        new.lat += 40 / 110_574
    elif change == "limit":
        new.speedLimit = 60
    elif change == "no-limit":
        base.speedLimit = new.speedLimit = None
    elif change == "red-light":
        new.type = "redLight"
    elif change == "other-way":
        base.heading = 180
    else:
        new.type, new.enforcementItems, base.type = "mobile", "移動測速公告熱點", "redLight"
    assert len(merge_sources([base], [new], SourceReport())) == 2


# MARK: - 用道路走向更正

def test_one_way_keeps_the_official_side_and_uses_the_road_bearing():
    camera = cam(heading=0)
    assert len(aligned([camera], {"c": [straight(230)]})) == 1
    assert off(camera.heading, 50) < 1.5 and camera.axis is None


def test_both_ways_uses_the_road_axis():
    camera = cam(axis=90)
    aligned([camera], {"c": [straight(222)]})
    assert camera.heading is None and abs(camera.axis - 42) < 1.5


def test_small_difference_measured_angles_and_unverified_roads_stay():
    cameras = [cam("small", heading=0), cam("measured", heading=148.7), cam("unknown"), cam("no-road", heading=0),
               cam("hotspot", heading=0, kind="mobile"), cam("noise", heading=0, kind="noise")]
    roads = {name: [straight(28 if name == "small" else 90)] for name in ("small", "measured", "unknown", "hotspot", "noise")}
    before = [(c.heading, c.axis) for c in cameras]
    assert aligned(cameras, roads) == []
    assert [(c.heading, c.axis) for c in cameras] == before


def test_perpendicular_road_falls_back_to_both_ways():
    camera = cam(heading=0)
    aligned([camera], {"c": [straight(80)]})
    assert camera.heading is None and abs(camera.axis - 80) < 1.5


def test_junction_drops_the_direction_only_when_it_would_never_alert():
    camera = cam(heading=0)
    aligned([camera], {"c": [straight(50), straight(300)]})
    assert (camera.heading, camera.axis) == (None, None)
    camera = cam(heading=0)
    assert aligned([camera], {"c": [straight(38), straight(318)]}) == []
    assert camera.heading == 0


def test_road_that_starts_at_the_camera_is_not_used_for_one_way():
    camera = cam(heading=0)
    aligned([camera], {"c": [straight(50, before=20)]})
    assert (camera.heading, camera.axis) == (None, None)


def test_bend_before_the_camera_stays_inside_the_app_tolerance():
    # 往北開 300 m，再右彎到 70 度，過彎 60 m 就是照相點
    x, y = math.sin(math.radians(70)), math.cos(math.radians(70))
    line = [at(-60 * x, -60 * y - 300), at(-60 * x, -60 * y), at(700 * x, 700 * y)]
    camera = cam(heading=0)
    aligned([camera], {"c": [line]})
    assert off(camera.heading, 70) <= 45 and off(camera.heading, 0) <= 45


@pytest.mark.parametrize("word,heading,expected", [("南向", 180, 260), ("北向", 0, 80)])
def test_freeway_side_comes_from_kilometres_not_from_the_compass(word, heading, expected):
    # 國道一號在這裡往西南西，南向里程往西遞增；照字面 180 度和 260 度差 80 度，分不出哪一邊
    line = straight(260)
    cameras = [cam("c", heading=heading, address=f"國道一號{word}30公里", limit=100)]
    for km in (-4, -2, 3):
        x, y = math.sin(math.radians(260)) * km * 1000, math.cos(math.radians(260)) * km * 1000
        cameras.append(cam(f"n{km}", heading=180, address=f"國道一號南向{30 + km}公里", point=at(x, y)))
    aligned(cameras, {"c": [line]})
    assert off(cameras[0].heading, expected) < 1.5


def test_freeway_without_neighbours_is_both_ways():
    camera = cam(heading=180, address="國道一號南向30公里", limit=100)
    aligned([camera], {"c": [straight(260)]})
    assert camera.heading is None and abs(camera.axis - 80) < 1.5


# MARK: - 逐支核對表

ROW = {"照相點ID": "c", "地址": "中正路", "緯度": f"{ORIGIN[0]}", "經度": f"{ORIGIN[1]}", "官方方向": "180°", "官方軸向": "",
       "核對後方向": "雙向42.3°", "依據": "OSM way 1"}


def table(tmp_path, *rows):
    path = tmp_path / "t.csv"
    with open(path, "w", encoding="utf-8-sig", newline="") as f:
        writer = csv.DictWriter(f, list(ROW))
        writer.writeheader()
        writer.writerows(rows)
    return str(path)


@pytest.mark.parametrize("value,expected", [("120.0°", (120.0, None)), ("雙向42.3°", (None, 42.3)), ("不設", (None, None))])
def test_checked_direction_is_applied(tmp_path, value, expected):
    camera = cam(heading=180.0)
    assert cd.apply_checked([camera], cd.load_checked(table(tmp_path, dict(ROW, 核對後方向=value))), log=lambda *_: None) == {"c"}
    assert (camera.heading, camera.axis) == expected


@pytest.mark.parametrize("camera", [cam("gone", heading=180.0), cam(heading=0.0), cam(axis=0.0),
                                    cam(heading=180.0, point=at(50, 0))])
def test_checked_direction_is_reported_not_applied_when_the_camera_changed(tmp_path, camera):
    before, lines = (camera.heading, camera.axis), []
    assert cd.apply_checked([camera], cd.load_checked(table(tmp_path, ROW)), log=lines.append) == set()
    assert (camera.heading, camera.axis) == before
    assert any("[待查]" in line for line in lines)


@pytest.mark.parametrize("rows", [[dict(ROW, 核對後方向="北")], [dict(ROW, 核對後方向="雙向200°")],
                                  [dict(ROW, 核對後方向="360°")], [dict(ROW, 依據="")], [ROW, ROW]])
def test_bad_table_stops_the_build(tmp_path, rows):
    with pytest.raises(ValueError):
        cd.load_checked(table(tmp_path, *rows))


def test_repository_table_is_valid():
    assert len(cd.load_checked(build_cameras.DEFAULT_CAMERA_DIRECTIONS)) >= 100


def test_road_correction_does_not_touch_a_checked_direction():
    camera = cam(heading=225.0)
    assert cd.align([camera], {"c": [cr.encode(straight(90))]}, {"c"}, log=lambda *_: None) == []
    assert camera.heading == 225.0


# MARK: - 整份資料

def test_build_applies_both_and_reports_the_changes():
    # 7320 的格式；ID 由地址和座標算出來，先建一次取得
    raw = {"CityName": "桃園市", "RegionName": "桃園區", "Address": "中正路100號前", "DeptNm": "", "BranchNm": "",
           "Longitude": str(ORIGIN[1]), "Latitude": str(ORIGIN[0]), "direct": "往北", "limit": "50"}
    db, _ = build_cameras.build([raw], [], log=lambda *_: None)
    original = db["cameras"][0]
    assert original["heading"] == 0
    db, _ = build_cameras.build([raw], [], log=lambda *_: None,
                                camera_roads={original["id"]: [cr.encode(straight(230))]})
    assert db["cameras"][0]["id"] == original["id"]
    assert off(db["cameras"][0]["heading"], 50) < 1.5

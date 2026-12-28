import json
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

from speedcam_data import camera_roads as cr  # noqa: E402

# 約 0.0001 度＝11 m（東西向約 10 m）
LAT, LON = 25.0, 121.5


def p(north, east):
    return LAT + north * 0.0001, LON + east * 0.0001


def camera(cid, north, east, address, **extra):
    lat, lon = p(north, east)
    return {"id": cid, "lat": lat, "lon": lon, "address": address, "source": "7320", **extra}


def build(cameras, ways, nodes):
    roads = cr.Roads(ways, nodes, [(c["lat"], c["lon"]) for c in cameras])
    return cr.build(cameras, roads)


def decode(flat):
    points = [(flat[0], flat[1])]
    for i in range(2, len(flat), 2):
        points.append((points[-1][0] + flat[i], points[-1][1] + flat[i + 1]))
    return [(round(a / 10 - LAT * 1e4), round(b / 10 - LON * 1e4)) for a, b in points]


# 北宜路往北，在節點 3 轉彎後改叫中興路；測試街在節點 2 垂直穿過；國道在東邊
NODES = {1: p(-200, 0), 2: p(0, 0), 3: p(30, 0), 4: p(60, 20), 5: p(200, 113),
         6: p(0, -100), 7: p(0, 100), 8: p(-200, 40), 9: p(200, 40)}
WAYS = [("primary", "北宜路一段", "9", [1, 2, 3]), ("primary", "中興路二段", "9", [3, 4, 5]),
        ("secondary", "測試街", "", [6, 2, 7]), ("motorway", "蔣渭水高速公路", "5", [8, 9])]


def test_roads_in_address():
    assert cr.roads_in("新店區北宜路1段246號", "新北市", "新店區") == ([("北宜路", "一")], False)
    assert cr.roads_in("板橋區中山路與文化路口", None, "板橋區")[1]
    assert cr.roads_in("臺9線23.7K(往宜蘭)")[0] == [("ref", "台9")]
    assert cr.roads_in("大業路65號(近中央北路)")[0] == [("大業路", None)]
    assert cr.freeway_ref("國道一號北向14.5公里") == "1"
    assert cr.freeway_ref("國道三甲西向3.4公里") == "3甲"
    # 平面路口只是提到國道
    assert cr.freeway_ref("新店區中興路2段(左轉上國道3號)") is None


def test_path_follows_the_same_road_through_name_change_and_curve():
    result = build([camera("a", 5, 1, "北宜路一段1號")], WAYS, NODES)["roads"]["a"]
    assert len(result) == 1
    path = decode(result[0])
    # 往南約 800 m；往北過轉彎接到中興路，不會轉進垂直的測試街
    assert path[0][0] == pytest.approx(-67, abs=2) and path[0][1] == 0
    assert (30, 0) in path and path[-1][0] > 60 and path[-1][1] > 20


def test_wrong_or_unknown_positions_are_left_out():
    cameras = [
        camera("far", 5, 30, "北宜路一段1號"),        # 離自己的路 300 m
        camera("section", 5, 1, "北宜路三段1號"),     # 段不同
        camera("nowhere", 5, 1, "某某加油站前"),
        camera("junction", 1, 1, "北宜路一段與測試街口"),
        camera("wrong-junction", 28, 1, "測試街與北宜路口"),  # 只在其中一條路上
        camera("osm", 5, 1, "測速照相", source="osm"),
        camera("osm-off-road", 60, -60, "測速照相", source="osm"),
        camera("same-1", 5, 1, "北宜路一段9號"), camera("same-2", -20, 1, "北宜路一段9號"),  # 同地址差 280 m
    ]
    roads = build(cameras, WAYS, NODES)["roads"]
    assert set(roads) == {"junction", "osm"}
    assert len(roads["junction"]) == 2


def test_freeways_exclude_3a_and_surface_roads():
    cameras = [
        camera("official", 0, 40, "國道五號北向25.3公里"),
        camera("3a", 0, 40, "國道三甲西向3.4公里"),
        camera("surface", 5, 1, "北宜路一段(左轉上國道5號)"),
        camera("osm-freeway", 50, 40, "測速照相", source="osm"),
        camera("osm-junction", 1, 39, "測速照相", source="osm"),   # 平面道路從底下穿過，分不出來
    ]
    assert build(cameras, WAYS, NODES)["freeways"] == ["official", "osm-freeway"]


def test_bundled_file():
    path = os.path.join(HERE, "..", "..", "SpeedCam", "Resources", "camera_roads.json")
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    assert data["attribution"] == cr.ATTRIBUTION
    assert len(data["roads"]) > 2_800 and len(data["freeways"]) > 150
    assert "9c2986c07681" not in data["freeways"]   # 國道3甲開放大型重機
    for paths in data["roads"].values():
        for flat in paths:
            assert len(flat) >= 4 and len(flat) % 2 == 0
            assert 2_100_000 < flat[0] < 2_700_000 and 11_800_000 < flat[1] < 12_300_000

import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

from speedcam_data import expressway_network as net  # noqa: E402

# 約 0.0001 度＝11 m
LAT, LON = 25.0, 121.5


def p(dy, dx):
    return (LAT + dy * 0.0001, LON + dx * 0.0001)


def test_classification():
    assert net.is_expressway({"highway": "motorway"})
    assert net.is_expressway({"highway": "trunk_link"})
    assert net.is_expressway({"highway": "trunk", "name": "水源快速道路"})
    # 平面的 trunk（2026-12-21 使用者核對新店環河路）
    assert not net.is_expressway({"highway": "trunk", "name": "環河路", "ref": "北100"})
    assert not net.is_expressway({"highway": "trunk", "name": "堤頂大道一段"})
    # 不是 trunk 的高架道路
    assert net.is_expressway({"highway": "primary", "name": "安朔高架橋"})
    assert not net.is_expressway({"highway": "cycleway", "name": "鐵路高架橋下自行車道"})
    assert not net.is_expressway({"highway": "primary", "name": "羅斯福路"})
    assert not net.is_drivable({"highway": "footway"})
    assert not net.is_drivable({"highway": "construction"})
    assert net.is_drivable({"highway": "service"})


def test_flags_and_labels():
    f = net.flags({"highway": "motorway", "ref": "1", "bridge": "viaduct"}, True)
    assert f & net.FLAG_X and f & net.FLAG_FREEWAY and f & net.FLAG_ELEVATED and f & net.FLAG_ONEWAY
    # 高雄港聯外高架是 motorway 但不是國道：算快速道路・高架
    f = net.flags({"highway": "motorway", "name": "高雄港聯外高架道路"}, True)
    assert not f & net.FLAG_FREEWAY
    assert net.flags({"highway": "motorway_link"}, True) & net.FLAG_FREEWAY
    assert not net.flags({"highway": "trunk", "layer": "-1"}, True) & net.FLAG_ELEVATED
    assert net.flags({"highway": "residential", "oneway": "-1"}, False) == net.FLAG_ONEWAY_REVERSE
    assert net.label({"highway": "trunk_link"}, True) == "trunk_link"
    assert net.label({"highway": "residential"}, False) == ""
    assert net.label({"highway": "primary", "ref": "3"}, False) == ""
    assert net.label({"highway": "primary", "ref": "3", "name": "羅斯福路"}, False) == "羅斯福路"
    assert net.label({"highway": "motorway", "ref": "1", "name": "中山高速公路"}, True) == "國道1號"
    assert net.label({"highway": "motorway", "ref": "3甲"}, True) == "國道3甲"
    assert net.label({"highway": "trunk", "ref": "64"}, True) == "64"


def network():
    """一般道路 S（東西向）在節點 3 接上匝道 R（單行、往北），匝道在節點 6 接上高架主線 M。"""
    coords = {
        1: p(0, -20), 2: p(0, -10), 3: p(0, 0), 4: p(0, 10), 5: p(0, 20),
        6: p(10, 0), 7: p(20, 0), 8: p(30, 0),
        9: p(0, 400),  # 範圍外：切掉
    }
    x_ways = [
        (100, {"highway": "trunk_link", "oneway": "yes", "name": "測試入口匝道"}, [3, 6]),
        (101, {"highway": "trunk", "name": "測試快速道路", "bridge": "yes", "oneway": "yes"}, [6, 7, 8]),
    ]
    s_ways = [(200, {"highway": "primary", "name": "測試路"}, [1, 2, 3, 4, 5, 9])]
    del coords[9]
    return x_ways, s_ways, coords


def test_build_junction_kind_and_elevated_ramp():
    x_ways, s_ways, coords = network()
    data = net.build(x_ways, s_ways, coords, [p(0, 5)], "2026-12-22", "test.osm.pbf")
    assert data["version"] == net.FORMAT_VERSION
    labels = data["labels"]
    names = [labels[w[0]] for w in data["ways"]]
    assert names == ["測試入口匝道", "測試快速道路", "測試路"]
    # 一般道路超出範圍的節點 9 被切掉，剩 5 點；直線簡化後保留端點和切換點（節點 3）
    s_pts = net.decode(data["ways"][2][2])
    assert s_pts[0] == coords[1] and s_pts[-1] == coords[5]
    assert coords[3] in s_pts
    assert data["junctions"] == [[round(coords[3][0] * net.SCALE), round(coords[3][1] * net.SCALE), 0, net.KIND_ON, 1]]
    assert net.decode(data["signals"]) == [p(0, 5)]


def test_exit_ramp_and_at_grade_junction():
    coords = {1: p(0, -10), 2: p(0, 0), 3: p(0, 10), 4: p(10, 0)}
    # 平面的快速道路，匝道往一般道路下（單行從主線到一般道路）
    x_ways = [(1, {"highway": "motorway_link", "name": "出口"}, [4, 2])]
    s_ways = [(2, {"highway": "secondary", "name": "平面路"}, [1, 2, 3])]
    data = net.build(x_ways, s_ways, coords, [], "d", "s")
    assert [j[3:] for j in data["junctions"]] == [[net.KIND_OFF, 0]]


def test_simplify_keeps_required_points():
    pts = [p(0, i) for i in range(10)]
    assert net.simplify(pts, set()) == [0, 9]
    assert net.simplify(pts, {4}) == [0, 4, 9]
    bent = [p(0, 0), p(0, 5), p(3, 10)]
    assert net.simplify(bent, set()) == [0, 1, 2]


def test_dumps_round_trip():
    x_ways, s_ways, coords = network()
    data = net.build(x_ways, s_ways, coords, [], "2026-12-22", "test.osm.pbf")
    assert json.loads(net.dumps(data)) == data

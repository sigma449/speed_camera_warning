"""路線記錄「快速道路・高架」用的路網：國道、快速道路、高架道路與匝道，加上它們附近的一般道路與紅綠燈。

App 在騎完之後拿這份路網判斷哪幾段走在國道／快速道路／高架上（見 SpeedCamCore 的 `ExpresswayDetector`）。
判斷只需要快速道路附近的一般道路（找切換點、比較 GPS 離哪邊近），所以一般道路只留快速道路周圍約 100～200 m 內的部分。
資料來源與授權：© OpenStreetMap 貢獻者，ODbL。
"""
from __future__ import annotations

import json
import math
import re
from collections import defaultdict

from .road_lines import is_freeway

ATTRIBUTION = "快速道路與匝道路網：© OpenStreetMap 貢獻者（ODbL，openstreetmap.org/copyright）"
FORMAT_VERSION = 1

# 不是給汽機車走的路，或還沒通車
SKIP_HIGHWAYS = frozenset({
    "footway", "path", "cycleway", "steps", "pedestrian", "bridleway", "corridor", "elevator", "platform",
    "construction", "proposed", "abandoned", "razed", "track", "bus_stop", "via_ferrata", "services",
    "rest_area", "raceway", "busway", "escape", "emergency_bay",
})
# 名稱含「高架」也算快速道路・高架的一般道路等級（排除步道、自行車道、服務道路）
ELEVATED_NAME_HIGHWAYS = frozenset({"primary", "secondary", "tertiary", "unclassified", "residential"})
# OSM 標成 trunk、實際是平面道路（2026-12-21 使用者核對：新店環河路是平面）
SURFACE_TRUNK = re.compile(r"^環河路$|堤頂大道")
SIMPLIFY_M = 2.0
# 1e-5 度約 1 公尺
SCALE = 100_000

FLAG_X = 1
FLAG_LINK = 2
FLAG_ELEVATED = 4
FLAG_ONEWAY = 8
FLAG_ONEWAY_REVERSE = 16
FLAG_FREEWAY = 32

KIND_ON, KIND_OFF, KIND_BOTH = 0, 1, 2
_R = 6_371_000.0


def is_drivable(tags: dict) -> bool:
    hw = tags.get("highway")
    return bool(hw) and hw not in SKIP_HIGHWAYS and tags.get("area") != "yes"


def is_expressway(tags: dict) -> bool:
    """國道、快速道路、高架道路與它們的匝道（下文稱 X）。"""
    hw = tags.get("highway", "")
    if hw in ("motorway", "motorway_link"):
        return True
    if hw in ("trunk", "trunk_link"):
        return not SURFACE_TRUNK.search(tags.get("name", ""))
    return hw in ELEVATED_NAME_HIGHWAYS and "高架" in tags.get("name", "")


def is_link(tags: dict) -> bool:
    return tags.get("highway", "").endswith("_link")


def layer(tags: dict) -> int:
    try:
        return int(float(tags.get("layer", "0").split(";")[0]))
    except ValueError:
        return 0


def is_elevated(tags: dict) -> bool:
    return tags.get("bridge") not in (None, "no") or layer(tags) >= 1


def oneway(tags: dict) -> int:
    o = tags.get("oneway")
    if o in ("yes", "true", "1"):
        return 1
    if o == "-1":
        return -1
    if o == "no":
        return 0
    if tags.get("highway") in ("motorway", "motorway_link") or tags.get("junction") == "roundabout":
        return 1
    return 0


def label(tags: dict, expressway: bool) -> str:
    """畫面上的路名。國道用「國道1號」；其他快速道路用名稱或 ref，都沒有時用等級
    （App 用來比對「是不是同一條匝道」）。一般道路只用名稱（ref 只是數字，看不懂），沒名稱就留空。"""
    if expressway and is_freeway(tags):
        ref = tags["ref"].strip()
        return f"國道{ref}號" if ref.isdigit() else f"國道{ref}"
    if not expressway:
        return tags.get("name", "")
    return tags.get("name") or tags.get("ref") or tags.get("highway", "")


def flags(tags: dict, expressway: bool) -> int:
    f = 0
    if expressway:
        f |= FLAG_X
        if is_link(tags):
            f |= FLAG_LINK
        if tags.get("highway", "").startswith("motorway") and (is_freeway(tags) or is_link(tags)):
            f |= FLAG_FREEWAY
    if is_elevated(tags):
        f |= FLAG_ELEVATED
    ow = oneway(tags)
    if ow == 1:
        f |= FLAG_ONEWAY
    elif ow == -1:
        f |= FLAG_ONEWAY_REVERSE
    return f


# ---------- 幾何 ----------

def _xy(p: tuple[float, float], lat0: float) -> tuple[float, float]:
    return (math.radians(p[1]) * math.cos(lat0) * _R, math.radians(p[0]) * _R)


def _seg_dist(p, a, b) -> float:
    dx, dy = b[0] - a[0], b[1] - a[1]
    length = dx * dx + dy * dy
    if length == 0:
        return math.hypot(p[0] - a[0], p[1] - a[1])
    t = max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / length))
    return math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy)


def length_m(points: list[tuple[float, float]]) -> float:
    if len(points) < 2:
        return 0.0
    lat0 = math.radians(points[0][0])
    xy = [_xy(p, lat0) for p in points]
    return sum(math.dist(a, b) for a, b in zip(xy, xy[1:]))


def simplify(points: list[tuple[float, float]], keep: set[int], tolerance_m: float = SIMPLIFY_M) -> list[int]:
    """Douglas–Peucker，回傳保留的索引；keep 裡的點（切換點）一定保留。"""
    n = len(points)
    if n <= 2:
        return list(range(n))
    lat0 = math.radians(points[0][0])
    xy = [_xy(p, lat0) for p in points]
    kept = [False] * n
    kept[0] = kept[-1] = True
    for k in keep:
        kept[k] = True
    anchors = [i for i in range(n) if kept[i]]
    stack = list(zip(anchors, anchors[1:]))
    while stack:
        i, j = stack.pop()
        best, idx = 0.0, None
        for k in range(i + 1, j):
            d = _seg_dist(xy[k], xy[i], xy[j])
            if d > best:
                best, idx = d, k
        if idx is not None and best > tolerance_m:
            kept[idx] = True
            stack += [(i, idx), (idx, j)]
    return [i for i in range(n) if kept[i]]


# ---------- 組路網 ----------

def build(x_ways: list[tuple[int, dict, list[int]]], s_ways: list[tuple[int, dict, list[int]]],
          coords: dict[int, tuple[float, float]], signals: list[tuple[float, float]], generated_at: str,
          source: str) -> dict:
    """x_ways／s_ways：(way id, 標籤, 節點 id)；一般道路的節點只會有快速道路附近那些（coords 裡沒有的已切掉）。"""
    ways: list[dict] = []
    for wid, tags, refs in x_ways:
        nodes = [n for n in refs if n in coords]
        if len(nodes) >= 2:
            ways.append({"tags": tags, "x": True, "nodes": nodes, "length": length_m([coords[n] for n in nodes])})
    x_nodes = {n for w in ways for n in w["nodes"]}
    for wid, tags, refs in s_ways:
        # 切成連續、都在範圍內的片段
        run: list[int] = []
        for n in refs + [None]:
            if n is not None and n in coords:
                run.append(n)
                continue
            if len(run) >= 2:
                ways.append({"tags": tags, "x": False, "nodes": run})
            run = []
    node_ways: dict[int, list[tuple[int, int]]] = defaultdict(list)
    for wi, w in enumerate(ways):
        for k, n in enumerate(w["nodes"]):
            if n in x_nodes:
                node_ways[n].append((wi, k))

    junctions = []
    junction_nodes: dict[int, set[int]] = defaultdict(set)
    for n, lst in node_ways.items():
        xs = [(wi, k) for wi, k in lst if ways[wi]["x"]]
        if not xs or not any(not ways[wi]["x"] for wi, _ in lst):
            continue
        for wi, k in xs:
            kind = _direction(ways[wi], k)
            leads = _leads_to_elevated(ways, wi, node_ways)
            junctions.append((n, wi, kind, leads))
        for wi, k in lst:
            junction_nodes[wi].add(k)

    labels: list[str] = []
    label_index: dict[str, int] = {}
    out_ways = []
    for wi, w in enumerate(ways):
        pts = [coords[n] for n in w["nodes"]]
        keep = simplify(pts, junction_nodes.get(wi, set()))
        name = label(w["tags"], w["x"])
        if name not in label_index:
            label_index[name] = len(labels)
            labels.append(name)
        out_ways.append([label_index[name], flags(w["tags"], w["x"]), _encode([pts[i] for i in keep])])
    out_junctions = []
    for n, wi, kind, leads in sorted(junctions, key=lambda j: (coords[j[0]], j[1])):
        lat, lon = coords[n]
        out_junctions.append([round(lat * SCALE), round(lon * SCALE), wi, kind, 1 if leads else 0])
    return {
        "version": FORMAT_VERSION,
        "generatedAt": generated_at,
        "source": source,
        "attribution": ATTRIBUTION,
        "labels": labels,
        "ways": out_ways,
        "junctions": out_junctions,
        "signals": _encode(sorted(signals)),
    }


def _direction(way: dict, k: int) -> int:
    """這個相接點對快速道路是入口（一般道路→快速道路）、出口，或兩者皆可。"""
    ow = oneway(way["tags"])
    last = len(way["nodes"]) - 1
    if ow == 0 or 0 < k < last:
        return KIND_BOTH
    starts_here = (k == 0 and ow == 1) or (k == last and ow == -1)
    return KIND_ON if starts_here else KIND_OFF


def _leads_to_elevated(ways: list[dict], wi: int, node_ways: dict) -> bool:
    """沿匝道最多走 1.5 km，碰到的快速道路主線（或匝道本身）是不是高架：上下這種匝道會有明顯的高度變化。"""
    seen = {wi}
    stack = [wi]
    total = 0.0
    while stack:
        cur = ways[stack.pop()]
        if is_elevated(cur["tags"]):
            return True
        if not is_link(cur["tags"]):
            continue
        total += cur["length"]
        if total > 1500:
            break
        for n in (cur["nodes"][0], cur["nodes"][-1]):
            for wj, _ in node_ways.get(n, ()):
                if wj not in seen and ways[wj]["x"]:
                    seen.add(wj)
                    stack.append(wj)
    return False


def _encode(points: list[tuple[float, float]]) -> list[int]:
    """[lat0, lon0, dlat, dlon, ...]，單位 1e-5 度，第一點之後存差值。"""
    out: list[int] = []
    plat = plon = 0
    for lat, lon in points:
        ilat, ilon = round(lat * SCALE), round(lon * SCALE)
        out += [ilat - plat, ilon - plon]
        plat, plon = ilat, ilon
    return out


def decode(values: list[int]) -> list[tuple[float, float]]:
    pts = []
    lat = lon = 0
    for i in range(0, len(values), 2):
        lat += values[i]
        lon += values[i + 1]
        pts.append((lat / SCALE, lon / SCALE))
    return pts


def dumps(data: dict) -> str:
    """每條路一行，diff 看得懂。"""
    head = {k: v for k, v in data.items() if k not in ("labels", "ways", "junctions", "signals")}
    lines = ["{"]
    for k, v in head.items():
        lines.append(f"{json.dumps(k)}: {json.dumps(v, ensure_ascii=False)},")
    lines.append('"labels": ' + json.dumps(data["labels"], ensure_ascii=False) + ",")
    lines.append('"ways": [')
    lines.append(",\n".join(json.dumps(w, separators=(",", ":")) for w in data["ways"]))
    lines.append("],")
    lines.append('"junctions": [')
    lines.append(",\n".join(json.dumps(j, separators=(",", ":")) for j in data["junctions"]))
    lines.append("],")
    lines.append('"signals": ' + json.dumps(data["signals"], separators=(",", ":")))
    lines.append("}")
    return "\n".join(lines) + "\n"


# ---------- 從 PBF 擷取 ----------

def extract(pbf_path: str, log=print) -> tuple[list, list, dict, list]:
    """掃三趟：①找快速道路與所有車行道路的節點 ②取快速道路座標、劃出周圍範圍 ③取範圍內節點、紅綠燈與一般道路。"""
    from . import osm_pbf

    x_ways: list[tuple[int, dict, list[int]]] = []
    road_nodes: set[int] = set()

    def first(wid, tags, refs):
        if not is_drivable(tags):
            return
        if is_expressway(tags):
            x_ways.append((wid, tags, refs))
        road_nodes.update(refs)

    osm_pbf.scan(pbf_path, on_way=first)
    log(f"快速道路 {len(x_ways)} 條，車行道路節點 {len(road_nodes)} 個")

    x_ids = {n for _, _, refs in x_ways for n in refs}
    x_coords: dict[int, tuple[float, float]] = {}

    def second(nid, lat, lon, tags):
        if nid in x_ids:
            x_coords[nid] = (lat, lon)

    osm_pbf.scan(pbf_path, on_node=second)
    cells = _buffer_cells(x_ways, x_coords)
    log(f"快速道路節點 {len(x_coords)} 個，範圍格子 {len(cells)} 個")

    coords: dict[int, tuple[float, float]] = {}
    signals: list[tuple[float, float]] = []
    s_ways: list[tuple[int, dict, list[int]]] = []

    def third_node(nid, lat, lon, tags):
        if nid in x_coords:
            coords[nid] = x_coords[nid]
            return
        if _cell(lat, lon) not in cells:
            return
        if tags.get("highway") == "traffic_signals":
            signals.append((round(lat, 6), round(lon, 6)))
        if nid in road_nodes:
            coords[nid] = (lat, lon)

    def third_way(wid, tags, refs):
        if is_drivable(tags) and not is_expressway(tags) and any(n in coords for n in refs):
            s_ways.append((wid, tags, refs))

    osm_pbf.scan(pbf_path, on_node=third_node, on_way=third_way, node_tag_keys=frozenset({"highway"}))
    log(f"範圍內節點 {len(coords)} 個、一般道路 {len(s_ways)} 條、紅綠燈 {len(signals)} 個")
    return x_ways, s_ways, coords, signals


_CELL_DEG = 0.001  # 約 100 m


def _cell(lat: float, lon: float) -> tuple[int, int]:
    return (int(math.floor(lat / _CELL_DEG)), int(math.floor(lon / _CELL_DEG)))


def _buffer_cells(x_ways, x_coords) -> set[tuple[int, int]]:
    """快速道路經過的格子再往外擴一格（約 100～200 m）。"""
    cells: set[tuple[int, int]] = set()
    for _, _, refs in x_ways:
        pts = [x_coords[n] for n in refs if n in x_coords]
        for a, b in zip(pts, pts[1:]):
            steps = max(1, int(max(abs(b[0] - a[0]), abs(b[1] - a[1])) / (_CELL_DEG / 2)))
            for s in range(steps + 1):
                lat = a[0] + (b[0] - a[0]) * s / steps
                lon = a[1] + (b[1] - a[1]) * s / steps
                cy, cx = _cell(lat, lon)
                for dy in (-1, 0, 1):
                    for dx in (-1, 0, 1):
                        cells.add((cy + dy, cx + dx))
    return cells

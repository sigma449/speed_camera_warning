"""找出每支照相點所在的那條路（往前後各 800 m），順便核對座標、找出國道上的照相點。

App 導航時只略過「確定不在目前走的路上」的照相點（SpeedCamCore 的 `RouteCameraFilter`）：照相點那條路和導航路線
完全沒有重疊才算。官方座標有少數偏離自己的路一百公尺到兩公里，不能拿來判斷；所以座標對不上地址、看不懂地址、
之後才新增的照相點都不列在結果裡，App 照常提醒。

要用全台道路，只在本機手動重跑 `build_camera_roads.py`，結果放在 SpeedCam/Resources/camera_roads.json。
道路資料：© OpenStreetMap 貢獻者，ODbL。
"""
from __future__ import annotations

import math
import re
import unicodedata
from collections import defaultdict
from typing import Callable, Iterable, NamedTuple

ATTRIBUTION = "照相點所在道路：© OpenStreetMap 貢獻者（ODbL，openstreetmap.org/copyright）"

# 自己那條路要在這麼近以內才算核對過；路口的每一條路、國道主線放寬到 60 m（路寬、分隔島）
OWN_ROAD_M = 50.0
CROSS_ROAD_M = 60.0
# OSM 的點是照著地圖上的路畫的，一定在路邊
MAPPED_POINT_M = 30.0
# 同一個地址的兩個座標最多差這麼多
SAME_ADDRESS_M = 130.0
# 沿著路往前後各找多遠；最遠的預告是 600 m
FOLLOW_M = 800.0
# 路形簡化的誤差
SIMPLIFY_M = 6.0
# 地址寫的路在這個範圍內都找不到，就當作對不上
SEARCH_CELLS = 2
CELL = 0.005

ROAD_CLASSES = frozenset(
    base + suffix
    for base in ("motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "living_street")
    for suffix in ("", "_link"))
FREEWAY_REFS = frozenset({"1", "2", "2甲", "3", "4", "5", "6", "8", "10"})   # 國道3甲開放大型重機，不算

Point = tuple[float, float]


class Label(NamedTuple):
    highway: str
    name: str
    section: str | None
    refs: tuple[str, ...]


class Hit(NamedTuple):
    distance: float
    way: int
    segment: int


_NUMERALS = dict(zip("0123456789", "〇一二三四五六七八九"))
_FREEWAY = re.compile(r"^國道([一二三四五六七八九十]|\d+)(?:號)?(甲)?")
_FREEWAY_NUMBERS = {"一": "1", "二": "2", "三": "3", "四": "4", "五": "5", "六": "6", "七": "7", "八": "8", "九": "9", "十": "10"}
_REF = re.compile(r"台(\d+[甲乙丙丁戊己庚辛]?)線|([北基桃竹苗中彰投雲嘉南高屏宜花東澎金]\d+(?:-\d+)?)線"
                  r"|(?:縣道|市道)?(\d{2,3}[甲乙丙丁]?)(?:號)?線")
_NAME = re.compile(r"[\u4e00-\u9fff]+?(?:大道|大橋|[路街橋])(?:([一二三四五六七八九十]+)段)?")
_SECTION = re.compile(r"([一二三四五六七八九十]+)段$")
# 只是道路種類，不是路名
_GENERIC = re.compile(r"^(?:快速|高速|平面|聯絡|高架|外環|外環快速)?(?:道路|公路)$|^(?:高架|天|人行|涵洞|路)橋$")
_DIRECTION_BEFORE = re.compile(r"(?:往|朝|至|到|接|近|距|離|上|下)$")


def normalize(text: str) -> str:
    text = re.sub(r"\s+", "", unicodedata.normalize("NFKC", text)).replace("臺", "台")
    text = re.sub(r"(\d)段", lambda m: _NUMERALS[m[1]] + "段", text)
    return re.sub(r"\([^)]*\)?", "", text)


def freeway_ref(address: str) -> str | None:
    """地址以國道開頭才算；「（左轉上國道3號）」這種平面路口不算。"""
    match = _FREEWAY.match(normalize(address))
    return _FREEWAY_NUMBERS.get(match[1], match[1]) + (match[2] or "") if match else None


def roads_in(address: str, city: str | None = None,
             district: str | None = None) -> tuple[list[tuple[str, str | None]], bool]:
    """地址裡寫到的路（依順序）和是不是路口。路是 ("ref", "台9") 或 ("路名", 段)。"""
    text = normalize(address)
    for place in (city, district):
        text = text.removeprefix(normalize(place or ""))
    found: list[tuple[int, tuple[str, str | None]]] = []

    def take_ref(match: re.Match) -> str:
        ref = "台" + match[1] if match[1] else match[2] or match[3]
        found.append((match.start(), ("ref", ref)))
        return "|" * (match.end() - match.start())

    rest = _REF.sub(take_ref, text)
    for match in _NAME.finditer(rest):
        name = _SECTION.sub("", match[0])
        if _GENERIC.search(name):
            continue
        # 第二條以後：「○○路12巷口」只是巷子，「往○○路」「近○○路」只是方向
        if found and (re.match(r"\d+(?:巷|弄|號)", rest[match.end():])
                      or _DIRECTION_BEFORE.search(rest[:match.start()])
                      or re.match(r"往|朝|至|到|近", match[0])):
            continue
        found.append((match.start(), (name, match[1])))
    roads = [road for _, road in sorted(found, key=lambda item: item[0])]
    return roads, len(roads) > 1 and bool(re.search(r"口|與|及|、|/|\\", rest))


class Roads:
    """全台道路。只把照相點附近的線段依格子和路名分組，其他的只用來接續道路。"""

    def __init__(self, ways: list[tuple[str, str, str, list[int]]], nodes: dict[int, Point],
                 near: Iterable[Point]) -> None:
        wanted = {(x + i, y + j) for x, y in map(self._cell, near)
                  for i in range(-SEARCH_CELLS, SEARCH_CELLS + 1) for j in range(-SEARCH_CELLS, SEARCH_CELLS + 1)}
        self.lines = [[nodes[n] for n in way[3]] for way in ways]
        self.node_ids = [way[3] for way in ways]
        self.labels = [self._label(*way[:3]) for way in ways]
        self._cells: dict = defaultdict(lambda: defaultdict(list))
        for index, line in enumerate(self.lines):
            for segment, (a, b) in enumerate(zip(line, line[1:])):
                steps = 1 + int(max(abs(b[0] - a[0]), abs(b[1] - a[1])) / CELL * 2)
                cells = {self._cell((a[0] + (b[0] - a[0]) * i / steps, a[1] + (b[1] - a[1]) * i / steps))
                         for i in range(steps + 1)}
                for cell in cells & wanted:
                    self._cells[cell][self.labels[index]].append((index, segment))
        ends = {ids[i] for ids in self.node_ids if ids for i in (0, -1)}
        self._touching: dict[int, list[tuple[int, int]]] = defaultdict(list)
        for index, ids in enumerate(self.node_ids):
            for position, node in enumerate(ids):
                if node in ends:
                    self._touching[node].append((index, position))

    @staticmethod
    def _label(highway: str, name: str, ref: str) -> Label:
        name = normalize(name)
        section = _SECTION.search(name)
        return Label(highway, _SECTION.sub("", name), section[1] if section else None, tuple(
            part.strip().replace("臺", "台") for part in re.split(r"[;,]", ref) if part.strip()))

    @staticmethod
    def _cell(point: Point) -> tuple[int, int]:
        return int(point[0] // CELL), int(point[1] // CELL)

    def nearest(self, point: Point, match: Callable[[Label], bool], cells: int = SEARCH_CELLS) -> dict[Label, Hit]:
        """每一條符合的路最近的線段。"""
        x, y = self._cell(point)
        best: dict[Label, Hit] = {}
        for i in range(-cells, cells + 1):
            for j in range(-cells, cells + 1):
                for label, segments in self._cells.get((x + i, y + j), {}).items():
                    if not match(label):
                        continue
                    hit = min(Hit(_distance(point, self.lines[w][s], self.lines[w][s + 1]), w, s) for w, s in segments)
                    best[label] = min(best.get(label, hit), hit)
        return best

    def path(self, point: Point, hit: Hit) -> list[Point]:
        """照相點所在的那條路，往前後各 `FOLLOW_M`。"""
        line = self.lines[hit.way]
        foot = _foot(point, line[hit.segment], line[hit.segment + 1])
        back = self._follow(foot, hit.way, hit.segment, -1)
        ahead = self._follow(foot, hit.way, hit.segment + 1, 1)
        return simplify(back[::-1] + [foot] + ahead)

    def _follow(self, foot: Point, way: int, position: int, step: int) -> list[Point]:
        """沿著路走；一條 way 走完就接路口最直的那條，同名的優先，都要大轉彎就停。"""
        points: list[Point] = []
        last, walked = foot, 0.0
        used = {way}
        while True:
            point = self.lines[way][position]
            length = _distance(last, point, point)
            if length > 0:
                if walked + length >= FOLLOW_M:
                    ratio = (FOLLOW_M - walked) / length
                    points.append((last[0] + (point[0] - last[0]) * ratio, last[1] + (point[1] - last[1]) * ratio))
                    return points
                before, last = last, point
                walked += length
                points.append(point)
            else:
                before = points[-2] if len(points) > 1 else foot
            if 0 <= position + step < len(self.lines[way]):
                position += step
                continue
            choice = self._continuation(way, position, _bearing(before, last), used)
            if choice is None:
                return points
            way, position, step = choice
            used.add(way)

    def _continuation(self, way: int, position: int, course: float, used: set[int]) -> tuple[int, int, int] | None:
        own = self.labels[way]
        best = None
        for other, at in self._touching[self.node_ids[way][position]]:
            if other in used:
                continue
            label = self.labels[other]
            same = bool(own.name and own.name == label.name or set(own.refs) & set(label.refs))
            for step in (-1, 1):
                if not 0 <= at + step < len(self.lines[other]):
                    continue
                turn = abs((_bearing(self.lines[other][at], self.lines[other][at + step]) - course + 180) % 360 - 180)
                if turn <= (75 if same else 45) and (best is None or turn - 40 * same < best[0]):
                    best = (turn - 40 * same, (other, at + step, step))
        return best[1] if best else None


def simplify(points: list[Point]) -> list[Point]:
    """Douglas–Peucker。"""
    if len(points) < 3:
        return points
    index = max(range(1, len(points) - 1), key=lambda i: _distance(points[i], points[0], points[-1]))
    if _distance(points[index], points[0], points[-1]) <= SIMPLIFY_M:
        return [points[0], points[-1]]
    return simplify(points[:index + 1])[:-1] + simplify(points[index:])


def encode(points: list[Point]) -> list[int]:
    """[緯度, 經度, 緯度差, 經度差, …]，單位 0.00001 度（約 1 m）。"""
    flat = [round(value * 1e5) for point in points for value in point]
    return flat[:2] + [value - before for value, before in zip(flat[2:], flat)]


def _bearing(a: Point, b: Point) -> float:
    return math.degrees(math.atan2((b[1] - a[1]) * math.cos(math.radians(a[0])), b[0] - a[0])) % 360


def _foot(p: Point, a: Point, b: Point) -> Point:
    kx = math.cos(math.radians(p[0]))
    dx, dy = (b[1] - a[1]) * kx, b[0] - a[0]
    length = dx * dx + dy * dy
    t = 0.0 if length == 0 else max(0.0, min(1.0, ((p[1] - a[1]) * kx * dx + (p[0] - a[0]) * dy) / length))
    return a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t


def _distance(p: Point, a: Point, b: Point) -> float:
    kx = 111_320 * math.cos(math.radians(p[0]))
    ax, ay = (a[1] - p[1]) * kx, (a[0] - p[0]) * 110_574
    dx, dy = (b[1] - a[1]) * kx, (b[0] - a[0]) * 110_574
    length = dx * dx + dy * dy
    t = 0.0 if length == 0 else max(0.0, min(1.0, -(ax * dx + ay * dy) / length))
    return math.hypot(ax + t * dx, ay + t * dy)


def _matcher(road: tuple[str, str | None]) -> Callable[[Label], bool]:
    name, section = road
    if name == "ref":
        # OSM 省道的 ref 只寫數字，和縣道同號時用道路等級分開（省道 trunk／primary、縣道 secondary）
        provincial = section.startswith("台")
        ref = section.removeprefix("台")
        classes = ("trunk", "primary", "motorway") if provincial else ("secondary", "tertiary", "unclassified", "primary")
        return lambda label: ref in label.refs and label.highway.startswith(classes)
    # 地址的路名前面可能還有區名、里名；段不同就不是同一段路，OSM 沒寫段的算同一條
    return lambda label: (len(label.name) >= 2 and name.endswith(label.name)
                          and (section is None or label.section is None or label.section == section))


def own_roads(camera: dict, roads: Roads) -> list[Hit]:
    """照相點在哪幾條路上（路口有好幾條）；座標對不上地址寫的路就是空的。"""
    point = (camera["lat"], camera["lon"])
    if camera.get("source") in ("osm", "manual"):
        # 沒有地址可以對，附近的路都算
        return [hit for hit in roads.nearest(point, lambda label: True, cells=1).values() if hit.distance <= MAPPED_POINT_M]

    def closest(match: Callable[[Label], bool]) -> Hit | None:
        return min(roads.nearest(point, match).values(), default=None)

    ref = freeway_ref(camera["address"])
    if ref is not None:
        hit = closest(lambda label: label.highway.startswith("motorway") and ref in label.refs)
        return [hit] if hit and hit.distance <= CROSS_ROAD_M else []
    names, junction = roads_in(camera["address"], camera.get("city"), camera.get("district"))
    found: list[Hit] = []
    for name in names:
        hit = closest(_matcher(name))
        if hit and hit.distance <= (CROSS_ROAD_M if found else OWN_ROAD_M):
            found.append(hit)
        elif not found or junction or hit:
            return []
        # 不是路口時，後面的可能只是路段名稱（「學人路段」），附近沒有這條路就不管
    return found


def build(cameras: list[dict], roads: Roads) -> dict:
    """{"roads": {照相點 id: [路形, …]}, "freeways": [在機車不能上的國道上的 id]}"""
    same_address: dict[str, list[dict]] = defaultdict(list)
    for camera in cameras:
        if camera.get("source") != "osm":
            same_address[normalize(camera["address"])].append(camera)
    # 不同來源寫同一個地址、座標卻差很多：至少有一個是錯的，都不算核對過
    conflicting = {
        camera["id"] for group in same_address.values() for camera in group
        if any(_distance((camera["lat"], camera["lon"]), (o["lat"], o["lon"]), (o["lat"], o["lon"])) > SAME_ADDRESS_M
               for o in group)}
    result: dict[str, list[list[int]]] = {}
    for camera in sorted(cameras, key=lambda c: c["id"]):
        if camera["id"] in conflicting:
            continue
        paths = [encode(roads.path((camera["lat"], camera["lon"]), hit)) for hit in own_roads(camera, roads)]
        if paths:
            result[camera["id"]] = [path for i, path in enumerate(paths) if path not in paths[:i]]
    return {"roads": result, "freeways": sorted(c["id"] for c in cameras if is_on_freeway(c, roads))}


def is_on_freeway(camera: dict, roads: Roads) -> bool:
    """機車不能上的國道。官方看地址；OSM 的點沒有地址，要緊貼國道主線、而且附近沒有別的路才算。"""
    if camera.get("source") != "osm":
        return freeway_ref(camera["address"]) in FREEWAY_REFS
    near = {label: hit.distance for label, hit in
            roads.nearest((camera["lat"], camera["lon"]), lambda label: True, cells=1).items()}
    freeway = min((d for label, d in near.items()
                   if label.highway == "motorway" and FREEWAY_REFS & set(label.refs)), default=math.inf)
    other = min((d for label, d in near.items() if not label.highway.startswith("motorway")), default=math.inf)
    return freeway <= MAPPED_POINT_M / 2 and other > MAPPED_POINT_M

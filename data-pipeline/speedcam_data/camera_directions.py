"""用照相點所在道路的實際走向，核對官方只寫「南向」「往北」「東西雙向」的方向。

App 只在車頭和取締方向差 45 度以內時提醒。官方方向只有東西南北，說的是整條路的方向；國道 1 號在桃園、
汐止幾乎是東西走向，「南向」照字面當 180 度，車頭就差了八十幾度，經過也不會提醒。這裡保留官方說的是哪一邊，
角度改用道路實際走向。

- 雙向：軸向換成道路走向，兩邊本來就都提醒。
- 單向：道路兩個走向裡選和官方方向一致的那個。國道和里程有關（南向、東向里程遞增），用同一條國道
  其他照相點的里程判斷，不看東西南北。
- 分不出是哪一邊：退回沿路雙向；路口分不出是哪條路就不設方向。寧可多提醒，不漏掉。

道路來自 `camera_roads.json`（座標和地址核對過的才有）。其他的看 `manual/camera_directions.csv`：逐支核對過的方向
和依據，照相點搬了位置或官方改了方向就不套用。兩邊都沒有的照相點維持原值。
"""
from __future__ import annotations

import csv
import math
import re
from collections import defaultdict

from .camera_roads import Point, _distance, freeway_ref, normalize
from .normalize import Camera

# 差這麼多以內就不動：車頭有誤差，App 的容許值是 45 度
KEEP_DEGREES = 30.0
# 官方方向和道路走向差超過這個角度就分不出是哪一邊（90 度是正好垂直）
SIDE_DEGREES = 60.0
# 路口有好幾條路時，最接近的那條要比第二條近這麼多才算分得出來
ROAD_MARGIN_DEGREES = 15.0
# 量照相點旁邊走向時，前後各取多長
LOCAL_M = 30.0
# 彎道：來車方向這麼長的路和照相點旁邊走向不同時，取中間值，最多偏這麼多，照相點旁邊仍在容許值內
CURVE_M = 200.0
# 速限 80 以上提早到 600 m 預告，彎道要看遠一點
FAST_CURVE_M = 500.0
FAST_LIMIT = 80
# 來車方向的路比這短，表示車是從別條路轉進來的，不能用這條路判斷單向
MIN_APPROACH_M = 100.0
CURVE_DEGREES = 30.0
# 國道里程：只和這個範圍內的照相點比，太遠的路形可能整個轉向
FREEWAY_KM = 6.0
# 這麼近的兩支照相點，座標誤差就足以讓方向相反
FREEWAY_MIN_KM = 0.3
# 核對表的座標和現在的座標最多差這麼多，再遠就不是同一個位置了
SAME_PLACE_M = 30.0


def _difference(a: float, b: float) -> float:
    return abs((a - b + 180) % 360 - 180)


def _axis_difference(a: float, b: float) -> float:
    d = _difference(a, b)
    return min(d, 180 - d)


def _bearing(a: Point, b: Point) -> float:
    return math.degrees(math.atan2((b[1] - a[1]) * math.cos(math.radians(a[0])), b[0] - a[0])) % 360


def decode(flat: list[int]) -> list[Point]:
    """`camera_roads.encode` 的反向。"""
    points, lat, lon = [], 0, 0
    for i in range(0, len(flat), 2):
        lat += flat[i]
        lon += flat[i + 1]
        points.append((lat / 1e5, lon / 1e5))
    return points


def _dense(line: list[Point], step: float = 5.0) -> list[Point]:
    points: list[Point] = []
    for a, b in zip(line, line[1:]):
        n = max(1, int(_distance(a, b, b) // step))
        points += [(a[0] + (b[0] - a[0]) * i / n, a[1] + (b[1] - a[1]) * i / n) for i in range(n)]
    return points + line[-1:]


def local_bearing(point: Point, line: list[Point]) -> tuple[float, float]:
    """（照相點旁邊的走向，整段 ±800 m 的走向），都照折線的順序，0–360。"""
    points = _dense(line)
    k = min(range(len(points)), key=lambda i: _distance(point, points[i], points[i]))

    def walk(step: int) -> int:
        i, walked = k, 0.0
        while 0 <= i + step < len(points) and walked < LOCAL_M:
            walked += _distance(points[i], points[i + step], points[i + step])
            i += step
        return i

    return _bearing(points[walk(-1)], points[walk(1)]), _bearing(points[0], points[-1])


def approach_bearing(point: Point, line: list[Point], heading: float, both: bool,
                     reach: float = CURVE_M) -> tuple[float, float]:
    """把來車方向的彎道算進去：旁邊和 `reach` 之前的走向都要在容許值內，才不會轉過彎才提醒。

    `heading` 是照相點旁邊的行車走向；`both` 是雙向，兩頭都算來車方向。回傳（方向，來車那頭的路有多長）。
    """
    points = _dense(line)
    k = min(range(len(points)), key=lambda i: _distance(point, points[i], points[i]))
    forward = _difference(_bearing(points[max(0, k - 6)], points[min(len(points) - 1, k + 6)]), heading) < 90
    offsets, walked = [0.0], 0.0
    for step in ((-1, 1) if both else (-1 if forward else 1,)):
        i, walked = k, 0.0
        while 0 <= i + 6 * step < len(points) and walked < reach:
            course = _bearing(points[i + 6 * step], points[i])
            if (step == 1) == forward:
                course = (course + 180) % 360     # 折線順序和行車方向相反的那一頭
            offsets.append((course - heading + 180) % 360 - 180)
            walked += _distance(points[i], points[i + 6 * step], points[i + 6 * step])
            i += 6 * step
    shift = (min(offsets) + max(offsets)) / 2
    return (heading + max(-CURVE_DEGREES, min(CURVE_DEGREES, shift))) % 360, walked


def _freeway_km(address: str) -> float | None:
    match = re.search(r"(\d+(?:\.\d+)?)(?:公里|[kK])", normalize(address))
    return float(match[1]) if match else None


def _freeway_points(cameras: list[Camera]) -> dict[str, list[tuple[float, Point]]]:
    points: dict[str, list[tuple[float, Point]]] = defaultdict(list)
    for camera in cameras:
        ref, km = freeway_ref(camera.address), _freeway_km(camera.address)
        if ref and km is not None:
            points[ref].append((km, (camera.lat, camera.lon)))
    return points


def _freeway_side(camera: Camera, bearing: float, points: dict[str, list[tuple[float, Point]]]) -> float | None:
    """南向、東向里程遞增，北向、西向遞減：看鄰近照相點的里程，選出行車走向。"""
    km = _freeway_km(camera.address)
    if km is None or camera.heading is None:
        return None
    increasing = camera.heading in (90.0, 180.0)
    here = (camera.lat, camera.lon)
    votes = 0
    near = sorted((abs(other - km), other, point) for other, point in points[freeway_ref(camera.address) or ""]
                  if FREEWAY_MIN_KM <= abs(other - km) <= FREEWAY_KM)
    for _, other, point in near[:5]:
        along = _bearing(here, point)
        if (other > km) != increasing:
            along = (along + 180) % 360
        gap = _difference(along, bearing)
        votes += (gap < 60) - (gap > 120)
    if votes == 0:
        return None
    return bearing if votes > 0 else (bearing + 180) % 360


def _side(official: float, near: float, whole: float) -> float | None:
    """道路的兩個走向裡，和官方方向一致的那個；照相點旁邊和整段的結論要一樣。"""
    choices = set()
    for value in (near, whole):
        gap = _difference(official, value)
        if min(gap, 180 - gap) <= SIDE_DEGREES:
            choices.add(gap < 90)
    if len(choices) != 1:
        return None
    return near if choices.pop() else (near + 180) % 360


def corrected(camera: Camera, lines: list[list[Point]],
              freeways: dict[str, list[tuple[float, Point]]]) -> tuple[float | None, float | None] | None:
    """新的（heading, axis）；不用改就是 None。"""
    official = camera.heading if camera.heading is not None else camera.axis
    # 不是 45 的倍數就是量出來的角度（人工資料、里程牌、分向車道），不用再改
    if official is None or official % 45 != 0 or not lines:
        return None
    here = (camera.lat, camera.lon)
    roads = sorted((_axis_difference(official, near), near, whole, line)
                   for line in lines for near, whole in (local_bearing(here, line),))
    gap, near, whole, line = roads[0]

    reach = FAST_CURVE_M if (camera.speedLimit or 0) >= FAST_LIMIT else CURVE_M

    def both() -> tuple[None, float]:
        return None, round(approach_bearing(here, line, near, True, reach)[0] % 180, 1) % 180

    if gap <= KEEP_DEGREES:
        return None
    if len(roads) > 1 and roads[1][0] - gap < ROAD_MARGIN_DEGREES:
        # 45 度以內還是會提醒；都超過才放掉方向
        return (None, None) if gap > 45 else None
    if camera.heading is None:
        return both()
    if freeway_ref(camera.address):
        side = _freeway_side(camera, near, freeways)
        # 里程和照相點旁邊的走向都分得出來時要一致，不一致就不敢說是哪一邊
        local = _side(official, near, near) if gap <= 45 else None
        if side is not None and local is not None and side != local:
            side = None
        side = side if side is not None else local
    else:
        side = _side(official, near, whole)
    if side is None:
        return both()
    heading, approach = approach_bearing(here, line, side, False, reach)
    if approach < MIN_APPROACH_M:
        return (None, None) if gap > 45 else None
    return round(heading, 1) % 360, None


def _degrees(text: str) -> float | None:
    return float(text.removesuffix("°")) if text else None


def load_checked(path: str) -> list[dict]:
    """核對表。「120.0°」是單向、「雙向42.3°」是沿路雙向、「不設」是分不出方向。"""
    rows = []
    with open(path, encoding="utf-8-sig", newline="") as f:
        for row in csv.DictReader(f):
            value = row["核對後方向"]
            match = re.fullmatch(r"(雙向)?(\d{1,3}(?:\.\d+)?)°|不設", value)
            if not match or not row["依據"] or (match[2] and float(match[2]) >= (180 if match[1] else 360)):
                raise ValueError(f"camera_directions.csv 格式不對：{row['照相點ID']} {value}")
            angle = float(match[2]) if match[2] else None
            rows.append({"id": row["照相點ID"], "point": (float(row["緯度"]), float(row["經度"])),
                         "from": (_degrees(row["官方方向"]), _degrees(row["官方軸向"])),
                         "to": (None, angle) if match[1] else (angle, None)})
    if len({row["id"] for row in rows}) != len(rows):
        raise ValueError("camera_directions.csv 有重複的照相點")
    return rows


def apply_checked(cameras: list[Camera], rows: list[dict], log=print) -> set[str]:
    """套用核對表，回傳套用到的照相點 ID。"""
    by_id = {camera.id: camera for camera in cameras}
    applied, skipped = set(), []
    for row in rows:
        camera = by_id.get(row["id"])
        if camera is None:
            skipped.append(f"{row['id']} 已不在資料裡")
        elif _distance(row["point"], (camera.lat, camera.lon), (camera.lat, camera.lon)) > SAME_PLACE_M:
            skipped.append(f"{row['id']} {camera.address} 座標變了")
        elif (camera.heading, camera.axis) != row["from"]:
            skipped.append(f"{row['id']} {camera.address} 官方方向變成 {camera.heading}/{camera.axis}")
        else:
            camera.heading, camera.axis = row["to"]
            applied.add(camera.id)
    log(f"逐支核對的方向：套用 {len(applied)} 支、不套用 {len(skipped)} 支")
    for reason in skipped:
        log(f"  [待查] 核對過的方向不套用：{reason}")
    return applied


def align(cameras: list[Camera], roads: dict[str, list[list[int]]], checked: set[str] = frozenset(),
          log=print) -> list[dict]:
    """就地更正方向，回傳更正清單。`checked` 是逐支核對過的，不再動。"""
    freeways = _freeway_points(cameras)
    changes = []
    for camera in cameras:
        if camera.type in ("mobile", "noise") or camera.id in checked:
            continue
        result = corrected(camera, [decode(line) for line in roads.get(camera.id, []) if len(line) >= 4], freeways)
        if result is None:
            continue
        changes.append({"id": camera.id, "address": camera.address,
                        "from": {"heading": camera.heading, "axis": camera.axis},
                        "to": {"heading": result[0], "axis": result[1]}})
        camera.heading, camera.axis = result
    single = sum(c["to"]["heading"] is not None for c in changes)
    both = sum(c["to"]["axis"] is not None for c in changes)
    log(f"方向依實際道路更正 {len(changes)} 支：單向 {single}、沿路雙向 {both}、"
        f"路口分不出哪條路而不設方向 {len(changes) - single - both}")
    for c in changes:
        log(f"  [方向更正] {c['id']} {c['address']}｜{c['from']['heading']}/{c['from']['axis']}"
            f" → {c['to']['heading']}/{c['to']['axis']}")
    return changes

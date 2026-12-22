"""只用標準函式庫讀 OpenStreetMap 的 .osm.pbf（Geofabrik 等提供的全台檔案）。

只解碼這個專案用到的部分：DenseNodes（座標、紅綠燈標記）和 Way（標籤、節點 id）。
檔案依慣例先放全部節點、再放路，所以同一趟掃描裡讀到路時，需要的節點座標都已經讀過。
"""
from __future__ import annotations

import struct
import zlib
from typing import Callable, Iterator


def _varint(d: bytes, p: int) -> tuple[int, int]:
    v = s = 0
    while True:
        b = d[p]
        p += 1
        v |= (b & 127) << s
        if b < 128:
            return v, p
        s += 7


def _fields(d: bytes) -> Iterator[tuple[int, object]]:
    p = 0
    n = len(d)
    while p < n:
        k, p = _varint(d, p)
        wire = k & 7
        if wire == 0:
            v, p = _varint(d, p)
        elif wire == 2:
            z, p = _varint(d, p)
            v = d[p:p + z]
            p += z
        elif wire == 5:
            v = d[p:p + 4]
            p += 4
        elif wire == 1:
            v = d[p:p + 8]
            p += 8
        else:
            raise ValueError(f"不支援的 protobuf wire type {wire}")
        yield k >> 3, v


def _packed(d: bytes) -> list[int]:
    out = []
    p = 0
    n = len(d)
    while p < n:
        v, p = _varint(d, p)
        out.append(v)
    return out


def _zigzag(n: int) -> int:
    return (n >> 1) ^ -(n & 1)


def _blocks(path: str) -> Iterator[bytes]:
    with open(path, "rb") as f:
        while raw := f.read(4):
            header = dict(_fields(f.read(struct.unpack(">I", raw)[0])))
            blob = dict(_fields(f.read(header[3])))
            if header[1] != b"OSMData":
                continue
            if 1 in blob:
                yield blob[1]
            elif 3 in blob:
                yield zlib.decompress(blob[3])
            else:
                raise ValueError("只支援未壓縮或 zlib 壓縮的 PBF 區塊")


NodeCallback = Callable[[int, float, float, dict], None]
WayCallback = Callable[[int, dict, list], None]


def scan(path: str, on_node: NodeCallback | None = None, on_way: WayCallback | None = None,
         node_tag_keys: frozenset[str] = frozenset()) -> None:
    """依檔案順序呼叫 on_node(id, lat, lon, tags) 與 on_way(id, tags, node_ids)。

    節點只解出 node_tag_keys 列出的標籤（其他略過以加快速度）；不需要節點時傳 None，整段跳過。
    """
    for data in _blocks(path):
        block = list(_fields(data))
        table = next(v for n, v in block if n == 1)
        strings = [v.decode("utf-8") for n, v in _fields(table) if n == 1]
        info = {n: v for n, v in block if n >= 17}
        gran = info.get(17, 100)
        lat_off, lon_off = info.get(19, 0), info.get(20, 0)
        wanted = {i for i, s in enumerate(strings) if s in node_tag_keys}
        for n, group in block:
            if n != 2:
                continue
            for kind, raw in _fields(group):
                if kind == 2 and on_node is not None:
                    _dense(raw, strings, wanted, gran, lat_off, lon_off, on_node)
                elif kind == 3 and on_way is not None:
                    o = dict(_fields(raw))
                    tags = {strings[k]: strings[v] for k, v in zip(_packed(o.get(2, b"")), _packed(o.get(3, b"")))}
                    ref = 0
                    refs = []
                    for d in _packed(o.get(8, b"")):
                        ref += _zigzag(d)
                        refs.append(ref)
                    on_way(o[1], tags, refs)


def _dense(raw: bytes, strings: list[str], wanted: set[int], gran: int, lat_off: int, lon_off: int,
           on_node: NodeCallback) -> None:
    o = dict(_fields(raw))
    ids, lats, lons = _packed(o[1]), _packed(o[8]), _packed(o[9])
    kv = _packed(o.get(10, b""))
    ki = 0
    nid = lat = lon = 0
    for di, dy, dx in zip(ids, lats, lons):
        nid += _zigzag(di)
        lat += _zigzag(dy)
        lon += _zigzag(dx)
        tags = {}
        while ki < len(kv) and kv[ki] != 0:
            if kv[ki] in wanted:
                tags[strings[kv[ki]]] = strings[kv[ki + 1]]
            ki += 2
        ki += 1
        on_node(nid, (lat_off + gran * lat) * 1e-9, (lon_off + gran * lon) * 1e-9, tags)

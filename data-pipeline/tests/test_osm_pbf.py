import os
import struct
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

from speedcam_data import osm_pbf  # noqa: E402


def varint(v):
    out = bytearray()
    while True:
        b = v & 127
        v >>= 7
        out.append(b | (128 if v else 0))
        if not v:
            return bytes(out)


def zz(v):
    return (v << 1) ^ (v >> 63)


def field(n, payload):
    if isinstance(payload, int):
        return varint(n << 3) + varint(payload)
    return varint(n << 3 | 2) + varint(len(payload)) + payload


def packed(values):
    return b"".join(varint(v) for v in values)


def deltas(values):
    prev = 0
    out = []
    for v in values:
        out.append(zz(v - prev))
        prev = v
    return out


def write_pbf(path):
    strings = [b"", b"highway", b"traffic_signals", b"name", "測試路".encode(), b"primary"]
    table = b"".join(field(1, s) for s in strings)
    ids = [10, 11, 12]
    lats = [250000000, 250001000, 250002000]  # 單位 100 奈度（granularity 100）
    lons = [1215000000, 1215001000, 1215002000]
    # 節點 11 是紅綠燈；每個節點以 0 結束標籤
    kv = [0, 1, 2, 0, 0]
    dense = field(1, packed(deltas(ids))) + field(8, packed(deltas(lats))) + field(9, packed(deltas(lons))) \
        + field(10, packed(kv))
    way = field(1, 99) + field(2, packed([3, 1])) + field(3, packed([4, 5])) + field(8, packed(deltas(ids)))
    block = field(1, table) + field(2, field(2, dense)) + field(2, field(3, way))
    blob = field(2, len(block)) + field(3, zlib.compress(block))
    with open(path, "wb") as f:
        header = field(1, b"OSMHeader") + field(3, len(field(1, b"")))
        f.write(struct.pack(">I", len(header)) + header + field(1, b""))
        header = field(1, b"OSMData") + field(3, len(blob))
        f.write(struct.pack(">I", len(header)) + header + blob)


def test_scan_reads_dense_nodes_and_ways(tmp_path):
    path = str(tmp_path / "t.osm.pbf")
    write_pbf(path)
    nodes, ways = [], []
    osm_pbf.scan(path, on_node=lambda i, la, lo, t: nodes.append((i, round(la, 7), round(lo, 7), t)),
                 on_way=lambda i, t, r: ways.append((i, t, r)), node_tag_keys=frozenset({"highway"}))
    assert nodes == [(10, 25.0, 121.5, {}), (11, 25.0001, 121.5001, {"highway": "traffic_signals"}),
                     (12, 25.0002, 121.5002, {})]
    assert ways == [(99, {"name": "測試路", "highway": "primary"}, [10, 11, 12])]


def test_scan_skips_nodes_when_not_requested(tmp_path):
    path = str(tmp_path / "t.osm.pbf")
    write_pbf(path)
    ways = []
    osm_pbf.scan(path, on_way=lambda i, t, r: ways.append(i))
    assert ways == [99]

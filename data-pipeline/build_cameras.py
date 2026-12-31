#!/usr/bin/env python3
"""產生 App 內建的 cameras.json。

用法：
  python3 build_cameras.py                       # 從政府開放資料下載
  python3 build_cameras.py --input raw.csv       # 使用本機檔案（可重複指定）
  python3 build_cameras.py --output path/to/cameras.json --min-count 500

資料來源與授權：內政部警政署「測速執法設置點」，政府資料開放授權條款－第1版。
"""
from __future__ import annotations

import argparse
import csv
import datetime as dt
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from speedcam_data import sources  # noqa: E402
from speedcam_data.normalize import NormalizeReport, normalize_rows  # noqa: E402
from speedcam_data import mileposts  # noqa: E402
from speedcam_data.sections import (  # noqa: E402
    apply_official_lengths, attach_paths, load_sections, manual_range_keys, uses_mileposts,
)
from speedcam_data import section_text  # noqa: E402
from speedcam_data import official  # noqa: E402
from speedcam_data import additional_sources, camera_directions, osm_cameras  # noqa: E402
from speedcam_data.source_merge import SourceReport, merge_sources  # noqa: E402

DEFAULT_OUTPUT = os.path.join(HERE, "..", "SpeedCam", "Resources", "cameras.json")
DEFAULT_SECTIONS = os.path.join(HERE, "manual", "sections.csv")
DEFAULT_EXTRA = os.path.join(HERE, "manual", "cameras_extra.csv")
DEFAULT_SECTIONS_TEXT = os.path.join(HERE, "manual", "sections_text.csv")
DEFAULT_SECTION_LENGTHS = os.path.join(HERE, "manual", "section_lengths.csv")
DEFAULT_FREEWAY_SNAPSHOT = os.path.join(HERE, "manual", "freeway_cameras_13940.csv")
DEFAULT_NTPC_SNAPSHOT = os.path.join(HERE, "manual", "ntpc_sections_126156.csv")
DEFAULT_ROAD_LINES = os.path.join(HERE, "..", "SpeedCam", "Resources", "road_lines.json")
DEFAULT_CAMERA_ROADS = os.path.join(HERE, "..", "SpeedCam", "Resources", "camera_roads.json")
DEFAULT_CAMERA_DIRECTIONS = os.path.join(HERE, "manual", "camera_directions.csv")
TEXT_SOURCE_ATTRIBUTION = "立法院議事附件：全國測速取締設置點清單（2026-05），補充開放資料未收錄的區間測速"
LENGTHS_ATTRIBUTION = "新北市政府警察局「區間平均速率執法設備設置地點一覽表」（1140919 修訂）：區間範圍與偵測長度"
TUNNEL_ATTRIBUTION = "隧道區間的位置：© OpenStreetMap 貢獻者（ODbL）"


class CachedMilepostIndex:
    """里程牌資料只下載一次，人工區間與自動區間共用。"""

    def __init__(self, save: str | None = None) -> None:
        self._save = save
        self._index = None
        self._error: Exception | None = None

    def __call__(self, log=print):
        if self._index is None and self._error is None:
            try:
                self._index = mileposts.fetch_index(log=log, save=self._save)
            except Exception as exc:  # noqa: BLE001
                self._error = exc
                log(f"[警告] 7040 里程牌來源無法取得：{exc}")
        if self._error is not None:
            raise self._error
        return self._index

    def status(self) -> dict:
        if self._error is not None:
            return {"status": "unavailable", "reason": str(self._error)}
        if self._index is not None:
            return {"status": "available", "count": self._index.count()}
        return {"status": "not-requested"}


def auto_sections(rows: list[dict], text_rows: list[dict], manual_path: str, fetch_index, log=print) -> list[dict]:
    """從區間測速的文字描述自動產生區間（開放資料＋補充清單）。"""
    report = section_text.TextParseReport()
    segments = section_text.extract_from_rows(rows + text_rows, report)
    log(f"自動區間：從文字解析出 {len(segments)} 段；無法使用 {len(report.skipped)} 筆")
    for text, why in report.skipped:
        log(f"  略過：{why}")
    if not segments:
        return []
    try:
        index = fetch_index(log=log)
    except Exception as exc:  # noqa: BLE001
        log(f"[警告] 里程牌資料無法取得，自動區間全部略過：{exc}")
        return []
    return section_text.to_sections(segments, index.resolve, exclude=manual_range_keys(manual_path), log=log)


def add_paths(sections: list[dict], fetch_index, log=print) -> None:
    """用里程牌資料替區間加上沿路座標，讓 App 在地圖上順著路形畫。里程牌資料拿不到時就畫直線。"""
    if not any(s.get("road") for s in sections):
        return
    try:
        index = fetch_index(log=log)
    except Exception as exc:  # noqa: BLE001
        log(f"[警告] 里程牌資料無法取得，區間在地圖上會畫成直線：{exc}")
        return
    attach_paths(sections, index.path, log=log)


def build(rows: list[dict], sections: list[dict], now: dt.datetime | None = None,
          extra_sources: tuple = (), road_data: dict | None = None, log=print,
          supplemental: bool = False, offline_sources: bool = False, recheck_addresses: bool = False, resolve_mobile=None,
          camera_roads: dict | None = None, checked_directions: list[dict] = ()) -> tuple[dict, NormalizeReport]:
    now = now or dt.datetime.now(dt.timezone.utc)
    report = NormalizeReport()
    cameras = normalize_rows(rows, report)
    supplemental_report = None
    comparison = None
    if supplemental:
        supplemental_report = SourceReport()
        manual_rows = [row for row in rows if row.get("_manual")]
        manual_ids = {camera.id for camera in normalize_rows(manual_rows)}
        for camera in cameras:
            camera.source = "manual" if camera.id in manual_ids else "7320"
            camera.sourceID = camera.id
            camera.sourceURL = ("https://github.com/sigma449/speed_camera_warning"
                                if camera.source == "manual" else "https://data.gov.tw/dataset/7320")
        for source, downloaded, added in (
            ("7320", len(rows) - len(manual_rows), len(cameras) - len(manual_ids)),
            ("manual", len(manual_rows), len(manual_ids)),
        ):
            supplemental_report.count(source, "downloaded", downloaded)
            supplemental_report.count(source, "usable", added)
            supplemental_report.count(source, "added", added)
        # 三組來源互不相關，同時下載；取用與合併的順序不變
        osm_load = sources.Background(lambda log: osm_cameras.load_elements(offline=offline_sources, log=log))
        mobile_load = sources.Background(
            lambda log: additional_sources.load_mobile_rows(offline=offline_sources, recheck=recheck_addresses, log=log))
        additions, attribution = additional_sources.load_official(supplemental_report, offline=offline_sources, log=log)
        cameras = merge_sources(cameras, additions, supplemental_report)
        elements = osm_load.result(log)
        osm = osm_cameras.parse_cameras(elements, supplemental_report)
        supplemental_report.count("osm", "downloaded", sum(
            e.get("tags", {}).get("highway") == "speed_camera"
            or e.get("tags", {}).get("type") == "enforcement" for e in elements))
        supplemental_report.count("osm", "usable", len(osm))
        comparison = osm_cameras.comparison(osm, [c for c in cameras if c.source != "manual"])
        log("OSM 距離＋方向比對：" + json.dumps(comparison, ensure_ascii=False))
        cameras = merge_sources(cameras, osm, supplemental_report)
        hotspots, mobile_attribution = additional_sources.load_mobile(
            supplemental_report, offline=offline_sources, resolve=resolve_mobile, junctions=cameras, log=log,
            loaded=mobile_load)
        cameras = merge_sources(cameras, hotspots, supplemental_report)
        extra_sources = tuple(extra_sources) + tuple(attribution) + tuple(mobile_attribution)
        if osm:
            extra_sources += (osm_cameras.ATTRIBUTION,)
        if any(camera.positionMethod in ("official-milepost", "milestone") for camera in hotspots):
            extra_sources += (mileposts.ATTRIBUTION,)
    official.audit_cameras(cameras, sections, road_data or {}, log=log)
    direction_changes = []
    if camera_roads:
        # 合併之後才改：合併看的是官方寫的東西南北，ID 也不跟著變
        checked = camera_directions.apply_checked(cameras, checked_directions, log=log)
        direction_changes = camera_directions.align(cameras, camera_roads, checked, log=log)
    db = {
        "version": now.strftime("%Y-%m-%d"),
        "generatedAt": now.replace(microsecond=0).isoformat().replace("+00:00", "Z"),
        "sources": list(dict.fromkeys(list(sources.ATTRIBUTION) + list(extra_sources))),
        "cameras": [c.to_json() for c in cameras],
        "sections": sections,
    }
    if supplemental_report:
        db["sourceReport"] = {"sources": supplemental_report.counts, "osmComparison": comparison,
                              "mobileDirections": supplemental_report.mobile_directions,
                              "locations": supplemental_report.locations,
                              "locationFailures": supplemental_report.location_failures,
                              "conflicts": supplemental_report.conflicts, "issues": supplemental_report.issues,
                              "directionCorrections": direction_changes}
        supplemental_report.print(cameras, log=log)
    return db, report


def unchanged(path: str, db: dict) -> bool:
    """照相點與區間都跟現有檔案相同時回傳 True（避免每週只因日期不同就產生變更）。"""
    try:
        with open(path, encoding="utf-8") as f:
            old = json.load(f)
    except (OSError, ValueError):
        return False
    return old.get("cameras") == db["cameras"] and old.get("sections") == db["sections"] \
        and old.get("sources") == db["sources"] and old.get("sourceReport") == db.get("sourceReport") \
        and old.get("buildStatus") == db.get("buildStatus")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--input", action="append", help="本機原始資料（CSV 或 JSON），可重複指定")
    ap.add_argument("--output", default=DEFAULT_OUTPUT)
    ap.add_argument("--sections", default=DEFAULT_SECTIONS)
    ap.add_argument("--extra", default=DEFAULT_EXTRA, help="人工補充的照相點 CSV（欄位同原始資料）")
    ap.add_argument("--sections-text", default=DEFAULT_SECTIONS_TEXT,
                    help="補充的區間測速文字清單（只用來產生區間，不當作照相點）")
    ap.add_argument("--section-lengths", default=DEFAULT_SECTION_LENGTHS, help="警方公告的區間偵測長度")
    ap.add_argument("--freeway-input", help="13940 本機 CSV／ZIP（--input 離線建置時可另外指定）")
    ap.add_argument("--ntpc-input", help="126156 本機 CSV（--input 離線建置時可另外指定）")
    ap.add_argument("--additional-snapshots", action="store_true",
                    help="搭配 --input，明確加入 repo 多來源／OSM 快照；新增來源不連網")
    ap.add_argument("--no-auto-sections", action="store_true", help="不從文字自動產生區間")
    ap.add_argument("--require-mileposts", action="store_true",
                    help="7040 里程牌拿不到就馬上停止：這份資料反正不能發布，不必再等其他來源")
    ap.add_argument("--save-mileposts", metavar="FILE", help="把下載到的 7040 原始檔另存成 gzip")
    ap.add_argument("--recheck-addresses", action="store_true",
                    help="公告的門牌／桿號就算快照都查過，仍重抓官方原檔（300 多 MB）和快照比對；每週更新用")
    ap.add_argument("--min-count", type=int, default=0,
                    help="照相點少於這個數量就視為失敗（避免把空資料打包進 App）")
    args = ap.parse_args(argv)

    if args.input:
        rows = sources.read_local_rows(args.input)
    else:
        rows = sources.fetch_national_rows()
    if os.path.exists(args.extra):
        extra = sources.read_local_rows([args.extra])
        print(f"人工補充照相點 {len(extra)} 筆")
        rows += [dict(row, _manual=True) for row in extra]

    freeway_rows = []
    ntpc_rows = []
    if args.freeway_input:
        freeway_rows = sources.read_local_rows([args.freeway_input])
        official.validate_freeway_rows(freeway_rows)
    elif not args.input:
        freeway_rows = sources.fetch_official_rows("13940", DEFAULT_FREEWAY_SNAPSHOT,
                                                   official.validate_freeway_rows)
    if args.ntpc_input:
        ntpc_rows = sources.read_local_rows([args.ntpc_input])
        official.validate_ntpc_rows(ntpc_rows)
    elif not args.input:
        ntpc_rows = sources.fetch_official_rows("126156", DEFAULT_NTPC_SNAPSHOT,
                                                official.validate_ntpc_rows,
                                                fallback_urls=(sources.NTPC_SECTION_URL,))
    if freeway_rows:
        rows = official.apply_freeway_coordinates(rows, freeway_rows)

    fetch_index = CachedMilepostIndex(args.save_mileposts)
    if args.require_mileposts:
        try:
            fetch_index()
        except Exception:  # noqa: BLE001（原因已經寫進 log）
            print("[錯誤] 沒有 7040 里程牌，這份資料不能發布；先停止，不再下載其他來源", file=sys.stderr)
            return 1
    sections = load_sections(args.sections, fetch_index=fetch_index)
    manual_count = len(sections)
    auto: list[dict] = []
    text_rows: list[dict] = []
    if not args.no_auto_sections:
        if os.path.exists(args.sections_text):
            text_rows = sources.read_local_rows([args.sections_text])
        auto = auto_sections(rows, text_rows, args.sections, fetch_index)
        sections = sections + auto
    lengths_applied = apply_official_lengths(sections, args.section_lengths)
    before_official = len(sections)
    sections = official.apply_ntpc_sections(sections, ntpc_rows)
    official_added = len(sections) - before_official
    add_paths(sections, fetch_index)
    extra: tuple = ()
    if sections and (auto or uses_mileposts(args.sections)):
        extra += (mileposts.ATTRIBUTION,)
    if any(s["id"].startswith("auto-") for s in auto) and text_rows:
        extra += (TEXT_SOURCE_ATTRIBUTION,)
    if lengths_applied:
        extra += (LENGTHS_ATTRIBUTION,)
    if freeway_rows:
        extra += (sources.FREEWAY_ATTRIBUTION,)
    if ntpc_rows:
        extra += (sources.NTPC_ATTRIBUTION,)
    if any("tunnel" in s["id"] for s in sections):
        extra += (TUNNEL_ATTRIBUTION,)
    try:
        with open(DEFAULT_ROAD_LINES, encoding="utf-8") as f:
            road_data = json.load(f)
    except (OSError, ValueError) as exc:
        print(f"[警告] 道路線形讀取失敗，無法稽核國道座標：{exc}")
        road_data = {}
    # 這兩份都在 repo 裡，壞了就停：少了它們，國道等走向和「南北」差很多的照相點會變成經過也不提醒
    with open(DEFAULT_CAMERA_ROADS, encoding="utf-8") as f:
        camera_roads = json.load(f)["roads"]
    checked_directions = camera_directions.load_checked(DEFAULT_CAMERA_DIRECTIONS)
    mobile_milepost_warning = False

    def resolve_mobile(road, km):
        nonlocal mobile_milepost_warning
        try:
            return fetch_index().resolve(road, km)
        except (OSError, ValueError, RuntimeError, KeyError, csv.Error) as exc:
            if not mobile_milepost_warning:
                print(f"[警告] 移動熱點無法取得里程牌，里程地點不發布：{exc}")
                mobile_milepost_warning = True
            return None

    db, report = build(rows, sections, extra_sources=extra, road_data=road_data,
                       supplemental=not args.input or args.additional_snapshots,
                       offline_sources=args.additional_snapshots, recheck_addresses=args.recheck_addresses,
                       resolve_mobile=resolve_mobile,
                       camera_roads=camera_roads, checked_directions=checked_directions)
    db["buildStatus"] = {
        "mode": "local" if args.input else "online",
        "supplemental": not args.input or args.additional_snapshots,
        "autoSections": not args.no_auto_sections,
        "mileposts": fetch_index.status(),
    }
    print(report.summary())
    diag = report.diagnostics()
    if diag:
        print(diag)
    print(f"區間測速 {len(sections)} 段（人工 {manual_count}、自動 {len(auto)}、官方新增 {official_added}）")

    if len(db["cameras"]) < args.min_count:
        print(f"[錯誤] 照相點只有 {len(db['cameras'])} 筆，少於 --min-count={args.min_count}", file=sys.stderr)
        return 1

    if unchanged(args.output, db):
        print("資料沒有變動，保留原本的檔案（不更新版本日期）")
        return 0

    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(db, f, ensure_ascii=False, indent=1, sort_keys=False)
        f.write("\n")
    print(f"已寫入 {args.output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

"""同時下載只能省時間：取用的順序、log、結果與失敗時的退回都要和逐一下載相同。"""
import gzip
import importlib.util
import io
from pathlib import Path
import sys
import threading
import time
import urllib.parse

import pytest

from ci_contract_helpers import ROOT

sys.path.insert(0, str(ROOT / "data-pipeline"))

import build_cameras
from speedcam_data import additional_sources as extra, mileposts, sources
from speedcam_data.source_merge import SourceReport


def test_result_replays_the_log_before_returning_or_raising():
    def fail(log):
        log("先試")
        raise ValueError("失敗")

    lines = []
    assert sources.Background(lambda log: log("下載") or 7).result(lines.append) == 7
    with pytest.raises(ValueError, match="失敗"):
        sources.Background(fail).result(lines.append)
    assert lines == ["下載", "先試"]


def test_unreachable_sites_are_waited_for_together_and_fall_back_in_order(monkeypatch):
    chosen = tuple(s for s in extra.OFFICIAL_SOURCES if s.id in ("178144", "172940", "119017"))
    monkeypatch.setattr(extra, "OFFICIAL_SOURCES", chosen)
    expected_log, live_log = [], []
    expected = extra.load_official(SourceReport(), offline=True, log=expected_log.append)
    together = threading.Barrier(len(chosen))  # 逐一等的話，後面的還沒開始，第一個永遠等不到

    def unreachable(url, timeout=None):
        together.wait(5)
        raise OSError(f"{urllib.parse.urlsplit(url).netloc} timed out")

    monkeypatch.setattr(sources, "http_get", unreachable)
    actual = extra.load_official(SourceReport(), log=live_log.append)
    assert [c.to_json() for c in actual[0]] == [c.to_json() for c in expected[0]] and actual[1] == expected[1]
    assert [line for line in live_log if "下載／驗證失敗" not in line] == expected_log
    assert [line.split()[1] for line in live_log if "下載／驗證失敗" in line] == [s.id for s in chosen]


def test_one_site_never_sees_more_than_two_connections_and_overpass_only_one(monkeypatch):
    active, most, lock = {}, {}, threading.Lock()

    class Response(io.BytesIO):
        def __init__(self, site):
            super().__init__(b"ok")
            self.site = site
            with lock:
                active[site] = active.get(site, 0) + 1
                most[site] = max(most.get(site, 0), active[site])

        def read(self, *args):
            time.sleep(0.02)
            return super().read(*args)

        def close(self):
            if not self.closed:
                with lock:
                    active[self.site] -= 1
            super().close()

    monkeypatch.setattr(sources.urllib.request, "urlopen",
                        lambda request, **kwargs: Response(urllib.parse.urlsplit(request.full_url).netloc))
    urls = [f"https://{site}.example/{n}" for n in range(6) for site in ("a", "b", "overpass-test")]
    loads = [sources.Background(lambda log, url=url: sources.http_get(url)) for url in urls]
    assert [load.result() for load in loads] == [b"ok"] * len(urls)
    assert most == {"a.example": sources.SITE_LIMIT, "b.example": sources.SITE_LIMIT, "overpass-test.example": 1}


def test_blocked_mileposts_stop_a_release_build_before_other_downloads(monkeypatch, tmp_path, capsys):
    def blocked(**kwargs):
        raise ValueError("來源回傳 HTML，不是資料")

    def too_late(*args, **kwargs):
        pytest.fail("7040 已經擋下，不應再下載其他來源")

    monkeypatch.setattr(sources, "fetch_national_rows", lambda: [])
    monkeypatch.setattr(sources, "fetch_official_rows", lambda *args, **kwargs: [])
    monkeypatch.setattr(mileposts, "fetch_index", blocked)
    for name in ("load_official", "load_mobile_rows", "load_mobile"):
        monkeypatch.setattr(extra, name, too_late)
    output = tmp_path / "cameras.json"
    assert build_cameras.main(["--output", str(output), "--require-mileposts"]) == 1
    printed = capsys.readouterr()
    assert "7040 里程牌來源無法取得：來源回傳 HTML" in printed.out and "不再下載其他來源" in printed.err
    assert not output.exists()


@pytest.mark.parametrize("release", [False, True])
def test_only_release_bundles_require_mileposts(monkeypatch, tmp_path, release):
    spec = importlib.util.spec_from_file_location("bundle", ROOT / "scripts" / "ci" / "data-bundle.py")
    bundle = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(bundle)
    calls = []
    monkeypatch.setattr(bundle, "run_builder", lambda *args: calls.append(args) or 1)
    monkeypatch.setattr(bundle.subprocess, "check_output", lambda *args, **kwargs: "a" * 40)
    arguments = ["prepare", "--directory", str(tmp_path), "--commit", "a" * 40]
    assert bundle.main(arguments + (["--release"] if release else [])) == 1
    assert calls == [(tmp_path, "--require-mileposts") if release else (tmp_path,)]
    calls.clear()
    assert bundle.main(arguments + ["--recheck-addresses"]) == 1
    assert calls == [(tmp_path, "--recheck-addresses")]


def test_original_milepost_file_is_kept_only_when_it_is_data(monkeypatch, tmp_path):
    raw = "公路編號,牌面,坐標-E-WGS84,坐標-N-WGS84\n台9,19K,121.6,24.9\n".encode("utf-8-sig")
    monkeypatch.setattr(sources, "dataset_download_urls", lambda _: [("https://example.invalid/7040.csv", "CSV")])
    saved = tmp_path / "7040.csv.gz"
    monkeypatch.setattr(sources, "http_get", lambda *args, **kwargs: b"<html>blocked</html>")
    with pytest.raises(RuntimeError):
        mileposts.fetch_index(log=lambda _: None, save=str(saved))
    assert not saved.exists()
    monkeypatch.setattr(sources, "http_get", lambda *args, **kwargs: raw)
    assert mileposts.fetch_index(log=lambda _: None, save=str(saved)).count() == 1
    assert gzip.decompress(saved.read_bytes()) == raw

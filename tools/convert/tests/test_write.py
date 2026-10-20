"""Package output: staging, determinism, aliases and the package/manifest contract."""
import re
import subprocess

from fixtures.make_fixtures import build, clean, conn, hall, package, room

from a2b_convert.checksum import checksum
from a2b_convert.write import alias_key, alias_rows

MANIFEST_FORMAT = {
    "package_version": r"\d{4}\.\d{2}\.\d{2}-\d+",
    "schema_version": r"1",
    "coverage": r"skeletal",
    "crs": r"EPSG:32617",
    "buildings": r"DOW,GGBL",
    "built_at": r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z",
    "source_commit": r"[0-9a-f]{40}(-dirty)?",
    "tool_version": r"\d+\.\d+\.\d+",
    "node_count": r"\d+",
    "edge_count": r"\d+",
    "room_count": r"\d+",
    "checksum": r"[0-9a-f]{64}",
}


def test_alias_keys():
    assert [alias_key(a) for a in ("G.G. Brown 1571", "GG-1571", "Chrysler  Auditorium")] == ["ggbrown1571", "gg1571", "chryslerauditorium"]
    rows = alias_rows([{"room_id": "GGBL-1571", "aliases": "Chrysler auditorium; Chrysler Auditorium; -"}])
    assert rows == [{"alias_key": "chryslerauditorium", "room_id": "GGBL-1571", "source": "traced"}]


def test_traced_aliases_reach_the_package(tmp_path):
    assert build(tmp_path, clean()).problems == []
    assert [tuple(r) for r in package(tmp_path).execute("SELECT alias_key, room_id FROM aliases")] == [("ggbrown1571", "GGBL-1571")]


def test_failed_build_leaves_previous_build_untouched(tmp_path):
    world = clean()
    world["GGBL_1"] = [hall((22.5, 0), (40, 0)), room(30, 0, "1571"), conn(22.5, 0, "DOW2-GGBL1")]   # R11 in VCN-3
    report = build(tmp_path, world)        # build() asserts build/ is byte-for-byte unchanged and build.tmp/ is gone
    assert report.stage == "VCN-3" and sorted(p.name for p in (tmp_path / "build").iterdir()) == ["previous"]


def test_success_replaces_build(tmp_path):
    assert build(tmp_path, clean()).problems == []
    assert sorted(p.name for p in (tmp_path / "build").iterdir()) == ["a2b_map.sqlite", "floorplans"]
    assert not (tmp_path / "build.tmp").exists()


def test_two_builds_give_the_same_checksum(tmp_path):
    assert build(tmp_path, clean()).problems == []
    first = checksum(tmp_path / "build/a2b_map.sqlite")
    assert build(tmp_path, clean()).problems == []
    assert checksum(tmp_path / "build/a2b_map.sqlite") == first


def test_package_format(tmp_path):
    git = lambda *a: subprocess.run(["git", "-C", str(tmp_path), *a], check=True, capture_output=True)
    tmp_path.mkdir(exist_ok=True)
    git("init", "-q")
    assert build(tmp_path, clean()).problems == []
    git("add", "-A")
    git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "fixture")
    assert build(tmp_path, clean()).problems == []
    con = package(tmp_path)
    manifest = dict(con.execute("SELECT key, value FROM manifest").fetchall())
    assert manifest.keys() == MANIFEST_FORMAT.keys()
    for k, pattern in MANIFEST_FORMAT.items():
        assert re.fullmatch(pattern, manifest[k]), (k, manifest[k])
    for k, table in (("node_count", "nodes"), ("edge_count", "edges"), ("room_count", "rooms")):
        assert int(manifest[k]) == con.execute(f"SELECT count(*) FROM {table}").fetchone()[0]
    assert manifest["checksum"] == checksum(tmp_path / "build/a2b_map.sqlite")
    assert con.execute("PRAGMA foreign_key_check").fetchall() == []
    assert con.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
    assert con.execute("PRAGMA journal_mode").fetchone()[0] == "delete"


def test_build_leaves_no_open_handles(tmp_path):
    """Windows drives (WSL /mnt/c) refuse to rename build.tmp/ while any file in it is open."""
    import os
    assert build(tmp_path, clean()).problems == []
    fds = [os.readlink(f"/proc/self/fd/{fd}") for fd in os.listdir("/proc/self/fd") if os.path.islink(f"/proc/self/fd/{fd}")]
    assert not [f for f in fds if str(tmp_path) in f]

"""Package output: staging, determinism, aliases and the package/manifest contract."""
import re
import subprocess

import pytest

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
    "attribution": r"© OpenStreetMap contributors, ODbL — openstreetmap\.org/copyright",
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


def test_failed_swap_keeps_the_previous_build(tmp_path, monkeypatch):
    """If build.tmp/ cannot be renamed (a locked file on a Windows drive), the old package must survive."""
    from pathlib import Path
    real_rename = Path.rename

    def locked(self, target):
        if self.name == "build.tmp":
            raise PermissionError("locked")
        return real_rename(self, target)

    monkeypatch.setattr(Path, "rename", locked)
    with pytest.raises(PermissionError):
        build(tmp_path, clean())
    assert (tmp_path / "build/previous").read_text() == "previous build"
    assert not (tmp_path / "build.tmp").exists() and not (tmp_path / "build.old").exists()


def test_failed_write_closes_the_package(tmp_path, monkeypatch):
    """A check failing inside write() must still close the SQLite file, or build.tmp/ cannot be removed on /mnt/c."""
    import os
    from a2b_convert import write

    def failing_check(*args):
        raise RuntimeError("integrity_check failed")

    monkeypatch.setattr(write, "fill", failing_check)
    with pytest.raises(RuntimeError):
        build(tmp_path, clean())
    fds = [os.readlink(f"/proc/self/fd/{fd}") for fd in os.listdir("/proc/self/fd") if os.path.islink(f"/proc/self/fd/{fd}")]
    assert not [f for f in fds if str(tmp_path) in f] and not (tmp_path / "build.tmp").exists()


def test_locked_leftover_stage_reports_its_real_cause(tmp_path, monkeypatch):
    """A build.tmp/ that cannot be removed must surface the lock, not a confusing FileExistsError."""
    import shutil
    from fixtures.make_fixtures import write_root
    from a2b_convert import run
    root = write_root(tmp_path, clean())
    (root / "build.tmp").mkdir()
    real_rmtree = shutil.rmtree

    def locked(path, *args, **kwargs):
        if str(path).endswith("build.tmp") and not kwargs.get("ignore_errors"):
            raise PermissionError(f"locked: {path}")
        return real_rmtree(path, *args, **kwargs)

    monkeypatch.setattr(shutil, "rmtree", locked)
    with pytest.raises(PermissionError, match="locked"):
        run(root)


def test_source_commit_without_git(tmp_path, monkeypatch):
    import subprocess
    from a2b_convert.write import source_commit

    def no_git(*args, **kwargs):
        raise FileNotFoundError("git")

    monkeypatch.setattr(subprocess, "run", no_git)
    assert source_commit(tmp_path) == "unknown"


def test_interrupted_swap_recovers_the_last_package(tmp_path):
    """If a run died after setting build/ aside, build.old/ is the only package left and must not be deleted."""
    assert build(tmp_path, clean()).problems == []
    (tmp_path / "build").rename(tmp_path / "build.old")
    from a2b_convert import replace_build
    staging = tmp_path / "build.tmp"
    staging.mkdir()
    (staging / "new").write_text("new")
    replace_build(staging, tmp_path / "build")
    assert sorted(p.name for p in (tmp_path / "build").iterdir()) == ["new"]
    assert not (tmp_path / "build.old").exists()


def test_insert_rejects_rows_missing_a_column(tmp_path):
    import sqlite3
    from a2b_convert.write import SCHEMA, insert
    con = sqlite3.connect(tmp_path / "t.sqlite")
    con.executescript(SCHEMA)
    with pytest.raises(KeyError, match="center_y"):
        insert(con, "buildings", [{"building_id": "DOW", "name": "Dow", "center_x": 0.0, "footprint": None,
                                   "indoor_mapped": 1, "destination_node_id": None}])

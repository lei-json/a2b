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
    "coverage": r"mvp",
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


def test_suite_member_aliases():
    # Define the parent room and suite member
    parent_room = {
        "room_id": "DOW-2105",
        "building_id": "DOW",
        "room_number": "2105",
        "aliases": "Dow Main Room; Main Room"
    }
    suite_member = {
        "room_id": "DOW-2105A",
        "building_id": "DOW",
        "room_number": "2105A",
        "aliases": ""
    }

    # Call alias_rows with both the parent room and suite member
    rows = alias_rows([parent_room, suite_member])

    # Verify parent room aliases
    assert {"alias_key": "dow2105", "room_id": "DOW-2105", "source": "generated"} in rows
    assert {"alias_key": "2105dow", "room_id": "DOW-2105", "source": "generated"} in rows

    # Verify suite member aliases
    assert {"alias_key": "dow2105a", "room_id": "DOW-2105A", "source": "generated"} in rows
    assert {"alias_key": "2105adow", "room_id": "DOW-2105A", "source": "generated"} in rows

    # Verify suite member aliases do not map to the parent room ID
    assert {"alias_key": "dow2105a", "room_id": "DOW-2105", "source": "generated"} not in rows
    assert {"alias_key": "2105adow", "room_id": "DOW-2105", "source": "generated"} not in rows

def test_traced_aliases_reach_the_package(tmp_path):
    assert build(tmp_path, clean()).problems == []
    con = package(tmp_path)
    rows = con.execute("SELECT alias_key, room_id, source FROM aliases WHERE alias_key = 'ggbrown1571'").fetchall()
    assert ("ggbrown1571", "GGBL-1571", "traced") in [tuple(row) for row in rows]

def test_failed_build_leaves_previous_build_untouched(tmp_path):
    world = clean()
    world["GGBL_1"] = [hall((22.5, 0), (40, 0)), room(30, 0, "1571"), conn(22.5, 0, "DOW2-GGBL1")]   # R11 in VCN-3
    report = build(tmp_path, world)        # build() asserts build/ is byte-for-byte unchanged and build.tmp/ is gone
    assert report.stage == "VCN-3" and sorted(p.name for p in (tmp_path / "build").iterdir()) == ["previous"]

def test_ambiguous_room_numbers():
    # Define two rooms with the same room number but different buildings
    dow_room = {
        "room_id": "DOW-2105",
        "building_id": "DOW",
        "room_number": "2105",
        "aliases": ""
    }
    ggbl_room = {
        "room_id": "GGBL-2105",
        "building_id": "GGBL",
        "room_number": "2105",
        "aliases": ""
    }

    # Call alias_rows with both rooms
    rows = alias_rows([dow_room, ggbl_room])

    # Verify bare room-number alias maps to both room IDs
    assert {row["room_id"] for row in rows if row["alias_key"] == "2105"} == {"DOW-2105", "GGBL-2105"}
    assert {"alias_key": "2105", "room_id": "DOW-2105", "source": "generated"} in rows
    assert {"alias_key": "2105", "room_id": "GGBL-2105", "source": "generated"} in rows

    # Verify building-qualified aliases for DOW-2105
    assert {"alias_key": "dow2105", "room_id": "DOW-2105", "source": "generated"} in rows
    assert {"alias_key": "2105dow", "room_id": "DOW-2105", "source": "generated"} in rows

    # Verify building-qualified aliases for GGBL-2105
    assert {"alias_key": "ggbl2105", "room_id": "GGBL-2105", "source": "generated"} in rows
    assert {"alias_key": "2105ggbl", "room_id": "GGBL-2105", "source": "generated"} in rows
    for key, room_id in (("dow2105", "DOW-2105"), ("2105dow", "DOW-2105"),
                         ("ggbl2105", "GGBL-2105"), ("2105ggbl", "GGBL-2105")):
        assert {row["room_id"] for row in rows if row["alias_key"] == key} == {room_id}
    
def test_hyphen_collisions_retain_all_room_ids(tmp_path):
    world = clean()
    world["GGBL_1"] += [room(32, 0, "15-71"), room(34, 0, "157-1")]
    assert build(tmp_path, world).problems == []
    with package(tmp_path) as con:
        for alias in ("1571", "GGBL 15-71", "157-1 GGBL"):
            matches = con.execute(
                "SELECT room_id FROM aliases WHERE alias_key = ?", (alias_key(alias),)
            ).fetchall()
            assert {row["room_id"] for row in matches} == {"GGBL-1571", "GGBL-15-71", "GGBL-157-1"}
        rooms = con.execute("SELECT room_id, room_number FROM rooms WHERE building_id = 'GGBL'").fetchall()
        assert {tuple(row) for row in rooms} == {
            ("GGBL-1571", "1571"), ("GGBL-15-71", "15-71"), ("GGBL-157-1", "157-1")
        }


def test_success_replaces_build(tmp_path):
    assert build(tmp_path, clean()).problems == []
    assert sorted(p.name for p in (tmp_path / "build").iterdir()) == ["a2b_map.sqlite", "floorplans"]
    assert not (tmp_path / "build.tmp").exists()


def test_two_builds_give_the_same_checksum(tmp_path):
    assert build(tmp_path, clean()).problems == []
    first = checksum(tmp_path / "build/a2b_map.sqlite")
    assert build(tmp_path, clean()).problems == []
    assert checksum(tmp_path / "build/a2b_map.sqlite") == first


def test_dow_2_and_ggbl_1_share_a_level(tmp_path):
    assert build(tmp_path, clean()).problems == []
    con = package(tmp_path)
    levels = dict(con.execute("SELECT floor_id, level FROM floors WHERE floor_id IN ('DOW-2', 'GGBL-1')"))
    assert levels["DOW-2"] == levels["GGBL-1"] == 2
    rows = con.execute("SELECT floor_id FROM floors WHERE level = ? ORDER BY floor_id", (levels["DOW-2"],)).fetchall()
    assert [row["floor_id"] for row in rows] == ["DOW-2", "GGBL-1"]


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


@pytest.mark.parametrize(("key", "value"), [
    ("package_version", None),
    ("built_at", ""),
    ("attribution", " \t\n"),
    ("node_count", "0"),
    ("edge_count", "0"),
    ("room_count", "0"),
    ("node_count", "-1"),
    ("edge_count", "many"),
    ("schema_version", None),
    ("schema_version", "invalid"),
    ("schema_version", "0"),
    ("schema_version", "-1"),
    ("schema_version", "2"),
    ("coverage", "invalid"),
    ("crs", "EPSG:4326"),
    ("checksum", "0" * 64),
])
def test_staged_manifest_failure_keeps_previous_package(tmp_path, monkeypatch, key, value):
    from a2b_convert import write

    assert build(tmp_path, clean()).problems == []
    saved_package = tmp_path / "build/a2b_map.sqlite"
    previous_bytes = saved_package.read_bytes()
    validate_manifest = write.validate_manifest

    def damage_then_validate(con, path):
        # Change the written manifest just before the real read-back. The map rows are still valid.
        if value is None:
            con.execute("DELETE FROM manifest WHERE key = ?", (key,))
        else:
            con.execute("UPDATE manifest SET value = ? WHERE key = ?", (value, key))
        validate_manifest(con, path)

    monkeypatch.setattr(write, "validate_manifest", damage_then_validate)
    with pytest.raises(RuntimeError, match=f"manifest {key}"):
        build(tmp_path, clean())
    assert saved_package.read_bytes() == previous_bytes
    assert not (tmp_path / "build.tmp").exists()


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

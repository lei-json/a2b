"""Package output: the SQLite package and its manifest, written into the staging directory."""
import re
import sqlite3
import subprocess
import tomllib
import unicodedata
from contextlib import closing
from datetime import UTC, datetime
from pathlib import Path

import shapely

from .checksum import TABLES, checksum
from .load import EPSG, Source

SCHEMA = Path(__file__).with_name("schema.sql").read_text()
SCHEMA_VERSION = 1
# The exact credit the app shows wherever it displays outdoor map data (ODbL; handed to NAV-3).
ATTRIBUTION = "© OpenStreetMap contributors, ODbL — openstreetmap.org/copyright"
TOOL_VERSION = tomllib.loads((Path(__file__).parents[1] / "pyproject.toml").read_text())["project"]["version"]


def alias_key(alias: str) -> str:
    # Matches IOPE-1's query normalisation (proposal 4.4.1), so "G.G. Brown 1571" and "ggbrown 1571" meet.
    return re.sub(r"[\s.\-]", "", unicodedata.normalize("NFKC", alias).lower())


def alias_rows(rooms: list[dict]) -> list[dict]:
    """One row per distinct non-empty key per room; duplicates would break the (alias_key, room_id) primary key."""
    rows = []
    for room in rooms:
        keys = dict.fromkeys(alias_key(alias) for alias in (room.get("aliases") or "").split(";"))
        rows += [{"alias_key": key, "room_id": room["room_id"], "source": "traced"} for key in keys if key]
    return rows


def footprint_text(outline: shapely.Polygon) -> str:
    """The outer ring as 'x y;x y;...', closed and counter-clockwise (OSM gives Dow's clockwise and GGBL's
    counter-clockwise), 3 decimals like edge shapes."""
    ring = shapely.orient_polygons(outline).exterior.coords
    return ";".join(f"{x:.3f} {y:.3f}" for x, y in ring)


def building_rows(src: Source) -> list[dict]:
    """Buildings with a floor file. destination_node_id waits for CX-A2."""
    names = {row["building_id"]: row["name"] for row in src.buildings}
    footprints = {footprint.attrs["building_code"]: footprint_text(footprint.geom)
                  for footprint in (src.outdoor.layers["footprints"] if src.outdoor else [])}
    rows = []
    for building in sorted({floor_file.building for floor_file in src.files}):
        hallways = [line.geom for floor_file in src.files if floor_file.building == building
                    for line in floor_file.layers["hallways"]]
        left, bottom, right, top = shapely.total_bounds(hallways)
        rows.append({"building_id": building, "name": names[building], "center_x": (left + right) / 2,
                     "center_y": (bottom + top) / 2, "footprint": footprints.get(building), "indoor_mapped": 1,
                     "destination_node_id": None})
    return rows


def insert(con: sqlite3.Connection, table: str, rows: list[dict]) -> None:
    """Columns come from the live schema, so a row may carry build-only keys (node dicts, source lines) that are
    not written; a schema column missing from a row raises KeyError instead of becoming a silent NULL. Rows go in
    primary-key order (Package output step 3)."""
    columns = con.execute(f"PRAGMA table_info({table})").fetchall()   # (cid, name, type, notnull, default, pk)
    names = [column[1] for column in columns]
    primary_key = [column[1] for column in sorted((c for c in columns if c[5]), key=lambda c: c[5])]
    rows = sorted(rows, key=lambda row: tuple(row[name] for name in primary_key))
    con.executemany(f"INSERT INTO {table} ({', '.join(names)}) VALUES ({', '.join('?' * len(names))})",
                    [tuple(row[name] for name in names) for row in rows])   # a missing column fails loudly


def source_commit(root: Path) -> str:
    """HEAD, marked -dirty when the map or the tool has uncommitted changes, so a package names its exact inputs."""
    git = lambda *args: subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True)
    try:
        head = git("rev-parse", "HEAD")
    except FileNotFoundError:   # no git installed
        return "unknown"
    if head.returncode:
        return "unknown"
    dirty = git("status", "--porcelain", "--", "map", "tools/convert").stdout.strip()
    return head.stdout.strip() + ("-dirty" if dirty else "")


def write(path: Path, src: Source, floors: dict, tables: dict, build_number: int) -> None:
    data = tables | {"buildings": building_rows(src), "building_names": [], "floors": list(floors.values()),
                     "aliases": alias_rows(tables["rooms"])}
    # Closed even when a check raises: an open handle blocks renaming build.tmp/ on a Windows drive (WSL /mnt/c).
    with closing(sqlite3.connect(path, isolation_level=None)) as con:
        fill(con, path, data, src, build_number)


def fill(con: sqlite3.Connection, path: Path, data: dict, src: Source, build_number: int) -> None:
    """Package output steps 2 to 9: schema, one transaction, manifest with checksum, final checks, VACUUM."""
    con.executescript(SCHEMA)
    # Never WAL: the app opens the package read-only and immutable.
    con.execute("PRAGMA journal_mode=DELETE")
    con.execute("PRAGMA foreign_keys=ON")
    # One transaction; foreign keys are checked at COMMIT, so a suite member may sort before its parent.
    con.execute("BEGIN")
    con.execute("PRAGMA defer_foreign_keys=ON")
    for table in TABLES:
        insert(con, table, data[table])
    con.execute("COMMIT")

    # The manifest is excluded from the checksum, so built_at and source_commit never break determinism.
    now = datetime.now(UTC)
    manifest = {
        "package_version": f"{now:%Y.%m.%d}-{build_number}",
        "schema_version": str(SCHEMA_VERSION),
        "coverage": "skeletal",
        "crs": f"EPSG:{EPSG}",
        "buildings": ",".join(row["building_id"] for row in data["buildings"]),
        "built_at": f"{now:%Y-%m-%dT%H:%M:%S}.{now.microsecond // 1000:03d}Z",
        "source_commit": source_commit(src.root),
        "tool_version": TOOL_VERSION,
        "node_count": str(len(data["nodes"])),
        "edge_count": str(len(data["edges"])),
        "room_count": str(len(data["rooms"])),
        "attribution": ATTRIBUTION,
        "checksum": checksum(path),
    }
    con.executemany("INSERT INTO manifest VALUES (?, ?)", sorted(manifest.items()))
    if bad := con.execute("PRAGMA foreign_key_check").fetchall():
        raise RuntimeError(f"foreign_key_check failed: {bad[:5]}")
    if (ok := con.execute("PRAGMA integrity_check").fetchone()[0]) != "ok":
        raise RuntimeError(f"integrity_check failed: {ok}")
    con.execute("VACUUM")

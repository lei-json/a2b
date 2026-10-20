"""Package output: the SQLite package and its manifest, written into the staging directory."""
import re
import sqlite3
import subprocess
import tomllib
import unicodedata
from datetime import UTC, datetime
from pathlib import Path

import shapely

from .checksum import TABLES, checksum
from .load import Source

SCHEMA = Path(__file__).with_name("schema.sql").read_text()
SCHEMA_VERSION = 1
TOOL_VERSION = tomllib.loads((Path(__file__).parents[1] / "pyproject.toml").read_text())["project"]["version"]


def alias_key(alias: str) -> str:
    # Matches IOPE-1's query normalisation (proposal 4.4.1), so "G.G. Brown 1571" and "ggbrown 1571" meet.
    return re.sub(r"[\s.\-]", "", unicodedata.normalize("NFKC", alias).lower())


def alias_rows(rooms) -> list[dict]:
    return [{"alias_key": k, "room_id": r["room_id"], "source": "traced"}
            for r in rooms for k in dict.fromkeys(alias_key(a) for a in (r.get("aliases") or "").split(";")) if k]


def building_rows(src: Source) -> list[dict]:
    names = {r["building_id"]: r["name"] for r in src.buildings}
    out = []
    for b in sorted({ff.building for ff in src.files}):
        x0, y0, x1, y1 = shapely.total_bounds([f.geom for ff in src.files if ff.building == b for f in ff.layers["hallways"]])
        out.append({"building_id": b, "name": names[b], "center_x": (x0 + x1) / 2, "center_y": (y0 + y1) / 2,
                    "footprint": None, "indoor_mapped": 1, "destination_node_id": None})
    return out


def insert(con, table, rows) -> None:
    info = con.execute(f"PRAGMA table_info({table})").fetchall()
    cols = [r[1] for r in info]
    pk = [r[1] for r in sorted((r for r in info if r[5]), key=lambda r: r[5])]
    rows = sorted(rows, key=lambda r: tuple(r[c] for c in pk))
    con.executemany(f"INSERT INTO {table} ({', '.join(cols)}) VALUES ({', '.join('?' * len(cols))})", [tuple(r.get(c) for c in cols) for r in rows])


def source_commit(root: Path) -> str:
    git = lambda *args: subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True)
    head = git("rev-parse", "HEAD")
    if head.returncode:
        return "unknown"
    return head.stdout.strip() + ("-dirty" if git("status", "--porcelain", "--", "map", "tools/convert").stdout.strip() else "")


def write(path: Path, src: Source, floors: dict, tables: dict, build_number: int) -> None:
    data = tables | {"buildings": building_rows(src), "building_names": [], "floors": list(floors.values()), "aliases": alias_rows(tables["rooms"])}
    con = sqlite3.connect(path, isolation_level=None)
    con.executescript(SCHEMA)
    con.execute("PRAGMA journal_mode=DELETE")
    con.execute("PRAGMA foreign_keys=ON")
    con.execute("BEGIN")
    con.execute("PRAGMA defer_foreign_keys=ON")
    for t in TABLES:
        insert(con, t, data[t])
    con.execute("COMMIT")

    now = datetime.now(UTC)
    manifest = {
        "package_version": f"{now:%Y.%m.%d}-{build_number}",
        "schema_version": str(SCHEMA_VERSION),
        "coverage": "skeletal",
        "crs": "EPSG:32617",
        "buildings": ",".join(r["building_id"] for r in data["buildings"]),
        "built_at": f"{now:%Y-%m-%dT%H:%M:%S}.{now.microsecond // 1000:03d}Z",
        "source_commit": source_commit(src.root),
        "tool_version": TOOL_VERSION,
        "node_count": str(len(data["nodes"])),
        "edge_count": str(len(data["edges"])),
        "room_count": str(len(data["rooms"])),
        "checksum": checksum(path),
    }
    con.executemany("INSERT INTO manifest VALUES (?, ?)", sorted(manifest.items()))
    if bad := con.execute("PRAGMA foreign_key_check").fetchall():
        raise RuntimeError(f"foreign_key_check failed: {bad[:5]}")
    if (ok := con.execute("PRAGMA integrity_check").fetchone()[0]) != "ok":
        raise RuntimeError(f"integrity_check failed: {ok}")
    con.execute("VACUUM")
    con.close()

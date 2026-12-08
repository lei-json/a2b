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
MANIFEST_FIELDS = (
    "package_version", "schema_version", "coverage", "crs", "buildings", "built_at", "source_commit",
    "tool_version", "node_count", "edge_count", "room_count", "attribution", "checksum",
)
COUNT_TABLES = (("node_count", "nodes"), ("edge_count", "edges"), ("room_count", "rooms"))
# The exact credit the app shows wherever it displays outdoor map data (ODbL; handed to NAV-3).
ATTRIBUTION = "© OpenStreetMap contributors, ODbL — openstreetmap.org/copyright"
TOOL_VERSION = tomllib.loads((Path(__file__).parents[1] / "pyproject.toml").read_text())["project"]["version"]
ACCEPTED_BUILDING_NAMES = {
        "DOW": ["DOW", "Dow Building", "Herbert Dow", "Herbert H. Dow", "Herbert H. Dow Building"],
        "GGBL": ["GGBL", "GGB", "GG", "GG Brown", "G.G. Brown", "GG Brown Lab", "GG Brown Laboratory"],
        "BBB": ["BBB", "Beyster", "Beyster Building", "Bob and Betty Beyster", "Bob and Betty Beyster Building"],
        "EECS": ["EECS", "EECS Building", "Electrical Engineering and Computer Science",
                 "Electrical Engineering and Computer Science Building"],
    }

def alias_key(alias: str) -> str:
    # Normalize Unicode, remove whole words "room" and "rm", then remove spaces, periods, and hyphens.
    alias = unicodedata.normalize("NFKC", alias).lower()
    alias = re.sub(r"\b(room|rm)\b", "", alias)  # Remove whole words "room" and "rm"
    return re.sub(r"[\s.\-]", "", alias)  # Remove spaces, periods, and hyphens

def alias_rows(rooms: list[dict]) -> list[dict]:
    """Generate aliases for rooms, including traced aliases, building-first and room-first orders, and suite members."""
    rows = []
    for room in rooms:
        # Collect all aliases for this room
        alias_set = {}
        room_id = room["room_id"]
        building_id = room["building_id"]
        room_number = room["room_number"]

        # Add traced aliases
        traced_aliases = (room.get("aliases") or "").split(";")
        for alias in traced_aliases:
            normalized = alias_key(alias)
            if normalized:  # Exclude empty normalized aliases
                alias_set[normalized] = "traced"

        # Add generated aliases
        if building_id in ACCEPTED_BUILDING_NAMES:
            for building_name in ACCEPTED_BUILDING_NAMES[building_id]:
                # Building-first and room-first aliases
                for generated_alias in [f"{building_name} {room_number}", f"{room_number} {building_name}"]:
                    normalized = alias_key(generated_alias)
                    if normalized and normalized not in alias_set:
                        alias_set[normalized] = "generated"

        # Add bare room number
        normalized = alias_key(room_number)
        if normalized and normalized not in alias_set:
            alias_set[normalized] = "generated"

        # Create rows for unique aliases
        rows += [{"alias_key": alias, "room_id": room_id, "source": source} for alias, source in alias_set.items()]

    return rows

def building_name_rows(buildings: list[dict]) -> list[dict]:
    """Generate rows for the building_names table using accepted building aliases for existing buildings."""
    rows = []
    for building in buildings:
        # CX-A2: every building is found by its ID and full name, as well as any accepted nicknames.
        names = [building["building_id"], building["name"], *ACCEPTED_BUILDING_NAMES.get(building["building_id"], [])]
        # Normalize names and remove duplicates
        keys = dict.fromkeys(alias_key(name) for name in names)
        rows += [{"name_key": key, "building_id": building["building_id"]} for key in keys if key]
    return rows

def footprint_text(outline: shapely.Polygon) -> str:
    """The outer ring as 'x y;x y;...', closed and counter-clockwise (OSM gives Dow's clockwise and GGBL's
    counter-clockwise), 3 decimals like edge shapes."""
    ring = shapely.orient_polygons(outline).exterior.coords
    return ";".join(f"{x:.3f} {y:.3f}" for x, y in ring)


def building_rows(src: Source, destinations: dict[str, int]) -> list[dict]:
    """Every buildings.csv row (CX-A2). A building without a floor file is reached at its pin's node; its centre comes
    from its outline, since it has no hallways."""
    outlines = {footprint.attrs["building_code"]: footprint.geom
                for footprint in (src.outdoor.layers["footprints"] if src.outdoor else [])}
    mapped = {floor_file.building for floor_file in src.files}
    rows = []
    for building in sorted(src.buildings, key=lambda row: row["building_id"]):
        building_id = building["building_id"]
        hallways = [line.geom for floor_file in src.files if floor_file.building == building_id
                    for line in floor_file.layers["hallways"]]
        outline = outlines.get(building_id)
        # A listed building with neither floor files nor an outline has nothing to stand on; fixtures without
        # OUTDOOR.gpkg list buildings this way.
        if not hallways and outline is None:
            continue
        left, bottom, right, top = shapely.total_bounds(hallways or [outline])
        rows.append({"building_id": building_id, "name": building["name"], "center_x": (left + right) / 2,
                     "center_y": (bottom + top) / 2,
                     "footprint": footprint_text(outline) if outline is not None else None,
                     "indoor_mapped": int(building_id in mapped),
                     "destination_node_id": None if building_id in mapped else destinations.get(building_id)})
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
    buildings = building_rows(src, tables["destinations"])  # Generate building records
    data = tables | {
        "buildings": buildings,
        "building_names": building_name_rows(buildings),  # Pass building records to building_name_rows
        "floors": list(floors.values()),
        "aliases": alias_rows(tables["rooms"]),
    }
    # Closed even when a check raises: an open handle blocks renaming build.tmp/ on a Windows drive (WSL /mnt/c).
    with closing(sqlite3.connect(path, isolation_level=None)) as con:
        fill(con, path, data, src, build_number)

def manifest_counts(con: sqlite3.Connection) -> dict[str, str]:
    # COUNT(*) asks SQLite how many rows actually made it into each table.
    return {key: str(con.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]) for key, table in COUNT_TABLES}


# Compare the saved manifest with the rows SQLite actually stored and with a fresh checksum.
def validate_manifest(con: sqlite3.Connection, path: Path) -> None:
    """Read back the staged manifest. Raising an error stops the build before it replaces the previous package."""
    manifest = dict(con.execute("SELECT key, value FROM manifest"))
    version = manifest.get("schema_version")
    if not isinstance(version, str) or version.lstrip("0") != str(SCHEMA_VERSION):
        raise RuntimeError("manifest schema_version is invalid or unsupported")
    for key in MANIFEST_FIELDS:
        value = manifest.get(key)
        if not isinstance(value, str) or not value.strip():
            raise RuntimeError(f"manifest {key} is missing, blank, or not text")
    if manifest["coverage"] not in ("skeletal", "mvp", "sg1", "sg2"):
        raise RuntimeError("manifest coverage is unsupported")
    if manifest["crs"] != f"EPSG:{EPSG}":
        raise RuntimeError("manifest crs is unsupported")

    # Accept decimal digits with leading zeroes. Compare as text to avoid converting an oversized count.
    for key, actual in manifest_counts(con).items():
        recorded = manifest[key]
        if not re.fullmatch(r"[0-9]+", recorded):
            raise RuntimeError(f"manifest {key} must be a nonnegative decimal integer")
        if (recorded.lstrip("0") or "0") != actual:
            raise RuntimeError(f"manifest {key} does not match the stored rows")
    if manifest["checksum"] != checksum(path):
        raise RuntimeError("manifest checksum does not match the stored rows")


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
    # The build time uses UTC. The two stars before manifest_counts add its count entries to this manifest.
    now = datetime.now(UTC)
    manifest = {
        "package_version": f"{now:%Y.%m.%d}-{build_number}",
        "schema_version": str(SCHEMA_VERSION),
        "coverage": "mvp",
        "crs": f"EPSG:{EPSG}",
        # Indoor coverage only; the other CX-A2 buildings are destinations, not mapped buildings.
        "buildings": ",".join(row["building_id"] for row in data["buildings"] if row["indoor_mapped"]),
        "built_at": f"{now:%Y-%m-%dT%H:%M:%S}.{now.microsecond // 1000:03d}Z",
        "source_commit": source_commit(src.root),
        "tool_version": TOOL_VERSION,
        **manifest_counts(con),
        "attribution": ATTRIBUTION,
        "checksum": checksum(path),
    }
    con.executemany("INSERT INTO manifest VALUES (?, ?)", sorted(manifest.items()))
    validate_manifest(con, path)
    if bad := con.execute("PRAGMA foreign_key_check").fetchall():
        raise RuntimeError(f"foreign_key_check failed: {bad[:5]}")
    if (ok := con.execute("PRAGMA integrity_check").fetchone()[0]) != "ok":
        raise RuntimeError(f"integrity_check failed: {ok}")
    con.execute("VACUUM")

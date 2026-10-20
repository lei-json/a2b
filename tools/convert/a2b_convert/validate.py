"""VCN-1: import and validation. Rejections stop the build; warnings only report."""
import math
import re
from collections import Counter, defaultdict
from itertools import combinations

import numpy as np
import shapely
from shapely import Point, STRtree

from .load import POINT_LAYERS, FloorFile, Problem, Source, raster_path, read_raster

MERGE, ATTACH, MAX = 0.01, 0.5, 1.0
NEAR_VERTEX = 0.05
SHARED_VERTEX = 1e-6
BARRIER_LENGTH = 2.0
EPSG = 32617

YES_NO = {"yes", "no"}
PUBLIC_PRIVATE = {"public", "private"}
ROOM_NUMBER = re.compile(r"[A-Za-z0-9-]{1,10}")
CONNECTOR_ID = re.compile(r"[A-Z]+[A-Za-z0-9]+-[A-Z]+[A-Za-z0-9]+(-[A-Z])?")

# space_type, room access, entrance_class and entry are not traced inputs: room access comes from the corridor
# (VCN-3), the rest are package placeholders, and an empty exit_only means 'no'.
REQUIRED = {
    "hallways": ("building", "floor_label", "access", "kind", "step_free"),
    "rooms": ("building", "floor_label", "room_number"),
    "vertical": ("building", "floor_label", "vlink_id", "kind", "access", "no_reentry"),
    "connectors": ("building", "floor_label", "connector_id", "access", "step_free"),
    "entrances": ("building", "floor_label", "entrance_id", "step_free"),
}
ALLOWED = {
    "hallways": {
        "access": {"public", "private", "service"},
        "kind": {"corridor", "lobby", "connector", "outdoor", "entrance_link"},
        "step_free": YES_NO,
        "covered": YES_NO,
        "width_m": (1.0, 20.0),
        "min_clear_width_m": (0.6, 20.0),
    },
    "rooms": {"room_number": ROOM_NUMBER},
    "vertical": {
        "vlink_id": re.compile(r"(BBB|DOW|GGBL|EECS)-(STAIR|ELEV|RAMP)-[A-Za-z0-9]+"),
        "kind": {"stair", "elevator", "ramp"},
        "access": PUBLIC_PRIVATE,
        "no_reentry": YES_NO,
    },
    "connectors": {"connector_id": CONNECTOR_ID, "access": PUBLIC_PRIVATE, "step_free": YES_NO},
    "entrances": {"entrance_id": re.compile(r"(BBB|DOW|GGBL|EECS)-E-[A-Z0-9-]+"), "step_free": YES_NO, "exit_only": YES_NO},
}


def allowed(rule, v) -> bool:
    match rule:
        case set():
            return v in rule
        case (lo, hi):
            return isinstance(v, (int, float)) and lo <= v <= hi
        case re.Pattern():
            return isinstance(v, str) and rule.fullmatch(v) is not None


def number(s) -> float | None:
    try:
        v = float(s)
    except (TypeError, ValueError):
        return None
    return v if math.isfinite(v) else None


def suite_members(attrs) -> list[str]:
    return [m.strip() for m in (attrs.get("suite_members") or "").split(";") if m.strip()]


def geom_key(g) -> tuple:
    return tuple((round(x, 3), round(y, 3)) for x, y in g.coords)


def hallway_lines(ff: FloorFile) -> list:
    """Valid lines in geometry order, so ties never depend on file order or QGIS feature ids."""
    return sorted((f for f in ff.layers["hallways"] if f.geom is not None and f.geom.length > 0), key=lambda f: geom_key(f.geom))


def nearest(pt, geoms, tree) -> tuple[int | None, tuple[int, ...]]:
    """The line a point attaches to and every line tied with it within MERGE; the lowest index sorts first."""
    idx = tree.query(pt, predicate="dwithin", distance=MAX)
    if not idx.size:
        return None, ()
    d = shapely.distance(geoms[idx], pt)
    tied = tuple(int(i) for i in np.sort(idx[d <= d.min() + MERGE]))
    return tied[0], tied


def own_floor(f) -> str:
    return f"{f.attrs['building']}{f.attrs['floor_label']}"


def check_tables(src: Source) -> tuple[list[Problem], dict]:
    problems, floor_rows = [], {}
    for n, r in enumerate(src.floors, 2):
        bad = lambda rule, msg: problems.append(Problem("floors.csv", "", n, rule, msg))
        level, height = number(r.get("level")), number(r.get("floor_height_m"))
        if level is None or not (level * 2).is_integer():
            bad("R2", f"level {r.get('level')!r} is not a whole or half number")
        if height is None or not 2.5 <= height <= 8.0:
            bad("R2", f"floor_height_m {r.get('floor_height_m')!r} is not 2.5 to 8.0")
        if not r.get("floorplan_file"):
            bad("R1", "floorplan_file is empty")
        floor_rows[(r.get("building"), r.get("floor_label"))] = r
    names = {r.get("building_id"): r.get("name") for r in src.buildings}
    for ff in src.files:
        bad = lambda rule, msg, layer="": problems.append(Problem(ff.name, layer, None, rule, msg))
        if ff.building is None:
            bad("R17", "file name is not <BUILDING>_<label>.gpkg")
            continue
        problems += [Problem(ff.name, n, None, "R1", "required layer is missing") for n in ff.missing]
        problems += [Problem(ff.name, n, None, "R9", f"layer is EPSG:{e}, not EPSG:{EPSG}") for n, e in ff.epsg.items() if e != EPSG]
        if (row := floor_rows.get(ff.floor)) is None:
            bad("R3", f"{ff.building} floor {ff.label} has no row in floors.csv")
        elif (raster := read_raster(raster_path(src.root, row.get("floorplan_file") or ""))) is None:
            bad("R9", f"warped floorplan {raster_path(src.root, row.get('floorplan_file') or '').name} is missing")
        elif raster["epsg"] != EPSG or not raster["north_up"]:
            bad("R9", f"warped floorplan is EPSG:{raster['epsg']}, north-up {raster['north_up']}; need EPSG:{EPSG}, north-up")
        if not names.get(ff.building):
            bad("R12", f"buildings.csv has no named row for {ff.building}")
    return problems, floor_rows


def check_feature(f, ff: FloorFile, floor_rows) -> list[Problem]:
    a, out = f.attrs, []
    bad = lambda rule, msg: out.append(Problem(f.file, f.layer, f.fid, rule, msg))
    if f.geometry_problem:
        bad(*f.geometry_problem)
    elif f.layer == "hallways" and f.geom.length == 0:
        bad("R8", "line has zero length")
    for k in REQUIRED[f.layer]:
        if a.get(k) is None:
            bad("R1", f"{k} is empty")
    for k, rule in ALLOWED[f.layer].items():
        if (v := a.get(k)) is not None and not allowed(rule, v):
            bad("R2", f"{k} = {v!r} is not allowed")
    if f.layer == "rooms":
        for m in suite_members(a):
            if not ROOM_NUMBER.fullmatch(m):
                bad("R2", f"suite member {m!r} is not a valid room number")
    b, label = a.get("building"), a.get("floor_label")
    if b and label:
        if (b, label) not in floor_rows:
            bad("R3", f"{b} floor {label} is not in floors.csv")
        if ff.building and (b, label) != ff.floor:
            bad("R17", f"{b} floor {label} does not belong in {ff.name}")
    return out


def check_connectors(src: Source, conn) -> tuple[list[Problem], list[Problem]]:
    problems, warnings = [], []
    traced = {f"{ff.building}{ff.label}" for ff in src.files}
    by_id = defaultdict(list)
    for f in conn:
        by_id[f.attrs["connector_id"]].append(f)
    for cid, pts in by_id.items():
        first, second = cid.split("-")[:2]
        # A single point is a join to a floor not traced yet (e.g. GGBL1-EECS2); it waits rather than rejects.
        far = (second if own_floor(pts[0]) == first else first) if len(pts) == 1 else None
        reason = (
            f"does not name this point's floor {own_floor(pts[0])}" if far and own_floor(pts[0]) not in (first, second)
            else f"has only one point; floor {far} is traced, so it needs the other side" if far in traced
            else None if far
            else f"is used by {len(pts)} points; a join has exactly two" if len(pts) > 2
            else "joins two points in one building" if pts[0].attrs["building"] == pts[1].attrs["building"]
            else "must be <building><floor_label>-<building><floor_label> naming both points"
            if {own_floor(p) for p in pts} != {first, second}
            else None
        )
        problems += [Problem(p.file, p.layer, p.fid, "R5", f"{cid} {reason}") for p in pts] if reason else []
        warnings += [Problem(p.file, p.layer, p.fid, "W-deferred", f"{cid} skipped until floor {far} is traced") for p in pts] if far and not reason else []
    return problems, warnings


def check_vertical(vert) -> list[Problem]:
    by_id = defaultdict(list)
    for f in vert:
        by_id[f.attrs["vlink_id"]].append(f)
    problems = []
    for vid, pts in by_id.items():
        reason = (
            "has only one landing" if len(pts) < 2
            else "has two landings on one floor" if len({own_floor(p) for p in pts}) < len(pts)
            else "landings disagree on kind or building" if len({(p.attrs["kind"], p.attrs["building"]) for p in pts}) > 1
            else None
        )
        problems += [Problem(p.file, p.layer, p.fid, "R6", f"{vid} {reason}") for p in pts] if reason else []
    return problems


def check_unique(rooms, entrances) -> list[Problem]:
    numbers = Counter((f.attrs["building"], n) for f in rooms for n in (f.attrs.get("room_number"), *suite_members(f.attrs)) if n)
    ids = Counter((f.attrs["building"], f.attrs["entrance_id"]) for f in entrances)
    return [
        Problem(f.file, f.layer, f.fid, "R7", f"room number {n} repeats in {f.attrs['building']}")
        for f in rooms for n in dict.fromkeys((f.attrs.get("room_number"), *suite_members(f.attrs))) if n and numbers[(f.attrs["building"], n)] > 1
    ] + [
        Problem(f.file, f.layer, f.fid, "R7", f"entrance_id {f.attrs['entrance_id']} repeats")
        for f in entrances if ids[(f.attrs["building"], f.attrs["entrance_id"])] > 1
    ]


def check_geometry(ff: FloorFile) -> tuple[list[Problem], list[Problem]]:
    """R4 plus the per-file warnings: missed snaps, crossings without a vertex, near vertices, ties, barriers."""
    lines = hallway_lines(ff)
    geoms = np.array([f.geom for f in lines], dtype=object)
    tree = STRtree(geoms)
    problems, warnings = [], []
    warn = lambda f, rule, msg: warnings.append(Problem(ff.name, f.layer if f else "hallways", f.fid if f else None, rule, msg))

    for i, f in enumerate(lines):
        for end in map(Point, (f.geom.coords[0], f.geom.coords[-1])):
            near = [j for j in tree.query(end, predicate="dwithin", distance=ATTACH) if j != i]
            if near and min(geoms[j].distance(end) for j in near) > MERGE:
                warn(f, "W-snap", f"line end {end.x:.3f} {end.y:.3f} is within {ATTACH} m of another line without touching it")
        if f.geom.length > BARRIER_LENGTH and (f.attrs.get("step_free") == "no" or f.attrs.get("min_clear_width_m") is not None):
            warn(f, "W-barrier", f"{f.geom.length:.1f} m line carries a barrier value; trace the barrier as its own short feature")

    for i, j in zip(*tree.query(geoms, predicate="crosses")):
        if i < j:
            verts = [shapely.points(shapely.get_coordinates(geoms[k])) for k in (i, j)]
            for c in shapely.get_coordinates(geoms[i].intersection(geoms[j])):
                if any(shapely.distance(v, Point(c)).min() > MERGE for v in verts):
                    warn(lines[i], "W-cross", f"crosses fid {lines[j].fid} at {c[0]:.3f} {c[1]:.3f} without a shared vertex")

    verts = np.unique(shapely.get_coordinates(geoms), axis=0) if len(lines) else np.empty((0, 2))
    vpts = shapely.points(verts)
    for a, b in zip(*STRtree(vpts).query(vpts, predicate="dwithin", distance=NEAR_VERTEX)):
        # QGIS snapping leaves ~1e-9 m float noise on shared vertices; that is still a shared vertex.
        if a < b and math.dist(verts[a], verts[b]) > SHARED_VERTEX:
            warn(None, "W-vertex", f"vertices {verts[a][0]:.3f} {verts[a][1]:.3f} and {verts[b][0]:.3f} {verts[b][1]:.3f} are {math.dist(verts[a], verts[b]) * 100:.1f} cm apart")

    for layer in POINT_LAYERS:
        for f in ff.layers[layer]:
            if f.geom is None:
                continue
            i, tied = nearest(f.geom, geoms, tree)
            if i is None:
                problems.append(Problem(f.file, f.layer, f.fid, "R4", f"point is more than {MAX} m from every hallway line"))
                continue
            spots = [geoms[t].interpolate(geoms[t].project(f.geom)) for t in tied]
            if any(p.distance(q) > MERGE for p, q in combinations(spots, 2)):
                warn(f, "W-tie", "point is equally close to lines that project to different places; the first line by geometry wins")
    return problems, warnings


def validate(src: Source) -> tuple[list[Problem], list[Problem]]:
    problems, floor_rows = check_tables(src)
    warnings = []
    for ff in src.files:
        for layer in ff.layers.values():
            for f in layer:
                problems += check_feature(f, ff, floor_rows)
        p, w = check_geometry(ff)
        problems, warnings = problems + p, warnings + w
    complete = lambda layer, *keys: [f for ff in src.files for f in ff.layers[layer] if all(f.attrs.get(k) for k in ("building", "floor_label", *keys))]
    conn = [f for f in complete("connectors", "connector_id") if CONNECTOR_ID.fullmatch(f.attrs["connector_id"])]
    p, w = check_connectors(src, conn)
    problems += p + check_vertical(complete("vertical", "vlink_id", "kind")) + check_unique(complete("rooms"), complete("entrances", "entrance_id"))
    order = lambda p: (p.file, p.layer, p.fid if p.fid is not None else -1, p.rule, p.message)
    return sorted(set(problems), key=order), sorted(set(warnings + w), key=order)

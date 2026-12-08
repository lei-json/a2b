"""VCN-1: import and validation. Rejections stop the build; warnings only report.

Every check reports all the problems it finds, so a tracer sees the whole list in one run (VCN-1 step 5)."""
import math
import re
from collections import Counter
from itertools import combinations

import numpy as np
import shapely
from shapely import Point, STRtree

from .geometry import ATTACH, MAX, MERGE, hallway_lines, nearest
from .load import (ACCESS, EPSG, EXTRA_FIELDS, OUTDOOR_FLOOR, OUTDOOR_KINDS, POINT_LAYERS, VERTICAL_KINDS, Feature,
                   FloorFile, Problem, Source, connector_floors, floor_code, group_by, parse_float, raster_path,
                   read_raster, suite_members)

# Distinct vertices under NEAR_VERTEX (5 cm) apart are probably a missed snap; under SHARED_VERTEX (1 µm) they are one
# shared vertex carrying QGIS float noise.
NEAR_VERTEX, SHARED_VERTEX = 0.05, 1e-6
# A barrier value on a line longer than this (m) was probably applied to a whole corridor, not just the barrier (D4).
BARRIER_LENGTH = 2.0
FLOOR_HEIGHT_M = (2.5, 8.0)
# An entrance further than this (m) from its building's outline was traced on the wrong wall or building (R23).
ENTRANCE_OUTLINE_M = 3.0
# Outdoor lines sharing more than this (m) are probably an OSM duplicate (W-overlap); an outdoor line running more than
# INSIDE_M into a footprint is probably mapped through the building (W-inside).
OVERLAP_M, INSIDE_M = 1.0, 2.0

YES_NO = {"yes", "no"}
PUBLIC_PRIVATE = {"public", "private"}
ROOM_NUMBER = re.compile(r"[A-Za-z0-9-]{1,10}")
CONNECTOR_ID = re.compile(r"[A-Z]+[A-Za-z0-9]+-[A-Z]+[A-Za-z0-9]+(-[A-Z])?")
ENTRANCE_ID = re.compile(r"[A-Z]+-E-[A-Z0-9-]+")
# Entrance and vertical ids start with their building; check_feature() compares that prefix with the point's building.
ID_PREFIXED = {"entrances": "entrance_id", "vertical": "vlink_id"}

# Not required (D11): room space_type and access (access comes from the corridor in VCN-3), entrance entrance_class,
# entry and exit_only (empty means 'no'), and connector entry. The first ones are package placeholders.
REQUIRED = {
    "hallways": ("building", "floor_label", "access", "kind", "step_free"),
    "rooms": ("building", "floor_label", "room_number"),
    "vertical": ("building", "floor_label", "vlink_id", "kind", "access", "no_reentry"),
    "connectors": ("building", "floor_label", "connector_id", "access", "step_free"),
    "entrances": ("building", "floor_label", "entrance_id", "step_free"),
    "footprints": ("building_code",),
    "destinations": ("building_code",),
}
# Outdoor lines must carry a surveyed `covered` (the on-foot review).
REQUIRED_BY_KIND = {"outdoor": ("covered",)}
# Per field, a value must be in the set, inside the (low, high) range, or match the pattern (R2).
ALLOWED = {
    "hallways": {
        "access": set(ACCESS),
        "kind": {"corridor", "lobby", "connector", "outdoor", "entrance_link"},
        "step_free": YES_NO,
        "covered": YES_NO,
        "width_m": (1.0, 20.0),
        "min_clear_width_m": (0.6, 20.0),
    },
    "rooms": {"room_number": ROOM_NUMBER},
    "vertical": {
        "vlink_id": re.compile(r"[A-Z]+-(STAIR|ELEV|RAMP)-[A-Za-z0-9]+"),
        "kind": set(VERTICAL_KINDS),
        "access": PUBLIC_PRIVATE,
        "no_reentry": YES_NO,
    },
    "connectors": {"connector_id": CONNECTOR_ID, "access": PUBLIC_PRIVATE, "step_free": YES_NO},
    "entrances": {"entrance_id": ENTRANCE_ID, "step_free": YES_NO, "exit_only": YES_NO},
    "footprints": {},
    "destinations": {},
}


def allowed(rule, value) -> bool:
    match rule:
        case set():
            return value in rule
        case (low, high):
            return isinstance(value, (int, float)) and low <= value <= high
        case re.Pattern():
            return isinstance(value, str) and rule.fullmatch(value) is not None


def report_order(problem: Problem) -> tuple:
    return problem.file, problem.layer, -1 if problem.fid is None else problem.fid, problem.rule, problem.message


# --- shared tables and floor files ----------------------------------------------------------------------------------

def extra_fields(file: str, rows: list[dict]) -> list[Problem]:
    """An unquoted comma ("G.G. Brown, Laboratory") shifts every later value; reported with its line (R2)."""
    return [Problem(file, "", line_no, "R2", f"row has more fields than the header: {row[EXTRA_FIELDS]}; "
                    "quote values that contain commas")
            for line_no, row in enumerate(rows, start=2) if EXTRA_FIELDS in row]


def check_building_rows(src: Source) -> list[Problem]:
    counts = Counter(row.get("building_id") for row in src.buildings)
    return extra_fields("buildings.csv", src.buildings) + [
        Problem("buildings.csv", "", line_no, "R12", f"building {row.get('building_id')} has more than one row")
        for line_no, row in enumerate(src.buildings, start=2) if counts[row.get("building_id")] > 1]


def check_floor_rows(src: Source) -> tuple[list[Problem], dict]:
    """floors.csv is read as text (D5), so every number is parsed and range-checked here. A floor, and a floorplan
    image, may appear only once: a second row would silently win."""
    problems, floor_rows = extra_fields("floors.csv", src.floors), {}
    floor_count = Counter((row.get("building"), row.get("floor_label")) for row in src.floors)
    image_count = Counter(row.get("floorplan_file") for row in src.floors)
    for line_no, row in enumerate(src.floors, start=2):   # line 1 is the CSV header
        bad = lambda rule, message: problems.append(Problem("floors.csv", "", line_no, rule, message))
        if floor_count[(row.get("building"), row.get("floor_label"))] > 1:
            bad("R2", f"{row.get('building')} floor {row.get('floor_label')} has more than one row")
        image = row.get("floorplan_file")
        if image and not image.lower().endswith(".png"):
            bad("R2", f"floorplan_file {image!r} must be a .png: the warped GeoTIFF is converted to a PNG "
                      "under that name")
        if image and image_count[image] > 1:
            bad("R2", f"floorplan_file {image!r} is used by more than one floor")
        level, height = parse_float(row.get("level")), parse_float(row.get("floor_height_m"))
        if level is None or not (level * 2).is_integer():
            bad("R2", f"level {row.get('level')!r} is not a whole or half number")
        if height is None or not FLOOR_HEIGHT_M[0] <= height <= FLOOR_HEIGHT_M[1]:
            bad("R2", f"floor_height_m {row.get('floor_height_m')!r} is not {FLOOR_HEIGHT_M[0]} to {FLOOR_HEIGHT_M[1]}")
        if not row.get("floorplan_file"):
            bad("R1", "floorplan_file is empty")
        floor_rows[(row.get("building"), row.get("floor_label"))] = row
    return problems, floor_rows


def check_floor_file(src: Source, floor_file: FloorFile, floor_rows: dict, building_names: dict) -> list[Problem]:
    """The file as a whole: its name, layers, CRS, floors.csv row, warped floorplan and building name."""
    name = floor_file.name
    if floor_file.building is None:
        return [Problem(name, "", None, "R17", "file name is not <BUILDING>_<label>.gpkg")]
    if floor_file.open_error:
        return [Problem(name, "", None, "R1", f"cannot open the file: {floor_file.open_error}")]
    problems = [Problem(name, layer, None, "R1", "required layer is missing") for layer in floor_file.missing]
    if not floor_file.missing and not hallway_lines(floor_file):
        # A floor with no corridor routes nothing and gives its building no centre; e.g. a template copy not traced yet.
        problems.append(Problem(name, "hallways", None, "R1", "no hallway lines: trace the floor or remove the file"))
    problems += [Problem(name, layer, None, "R9", f"layer is EPSG:{epsg}, not EPSG:{EPSG}")
                 for layer, epsg in floor_file.epsg.items() if epsg != EPSG]
    row = floor_rows.get(floor_file.floor)
    if row is None:
        problems.append(Problem(name, "", None, "R3",
                                f"{floor_file.building} floor {floor_file.label} has no row in floors.csv"))
    else:
        tif = raster_path(src.root, row.get("floorplan_file") or "")
        raster = read_raster(tif)
        if raster is None:
            problems.append(Problem(name, "", None, "R9", f"warped floorplan {tif.name} is missing"))
        elif "error" in raster:
            problems.append(Problem(name, "", None, "R9",
                                    f"cannot read warped floorplan {tif.name}: {raster['error']}"))
        elif raster["epsg"] != EPSG or not raster["north_up"]:
            problems.append(Problem(name, "", None, "R9", f"warped floorplan is EPSG:{raster['epsg']}, north-up "
                                                          f"{raster['north_up']}; need EPSG:{EPSG}, north-up"))
    if not building_names.get(floor_file.building):
        problems.append(Problem(name, "", None, "R12", f"buildings.csv has no named row for {floor_file.building}"))
    return problems


# --- single features ------------------------------------------------------------------------------------------------

def check_feature(feature: Feature, floor_file: FloorFile, floor_rows: dict) -> list[Problem]:
    """Everything one feature can get wrong on its own: geometry (R8, R19), empty fields (R1), values (R2), and a
    floor that is unknown (R3) or belongs in another file (R17)."""
    attrs, problems = feature.attrs, []
    bad = lambda rule, message: problems.append(Problem(feature.file, feature.layer, feature.fid, rule, message))
    if feature.geometry_problem:
        bad(*feature.geometry_problem)
    elif feature.layer == "hallways" and feature.geom.length == 0:
        bad("R8", "line has zero length")
    kind = attrs.get("kind") if feature.layer == "hallways" else None
    for field in REQUIRED[feature.layer] + REQUIRED_BY_KIND.get(kind, ()):
        if attrs.get(field) is None:
            bad("R1", f"{field} is empty")
    for field, rule in ALLOWED[feature.layer].items():
        if (value := attrs.get(field)) is not None and not allowed(rule, value):
            bad("R2", f"{field} = {value!r} is not allowed")
    for member in suite_members(attrs):
        if not ROOM_NUMBER.fullmatch(member):
            bad("R2", f"suite member {member!r} is not a valid room number")
    building, label = attrs.get("building"), attrs.get("floor_label")
    id_field = ID_PREFIXED.get(feature.layer)
    if building and id_field and (traced_id := attrs.get(id_field)) and traced_id.split("-")[0] != building:
        bad("R2", f"{id_field} {traced_id} does not start with its building {building}")
    outdoor_file = floor_file.floor == OUTDOOR_FLOOR
    outdoor_feature = building == OUTDOOR_FLOOR[0] or label == OUTDOOR_FLOOR[1]
    if building and label:
        if (building, label) not in floor_rows and not outdoor_feature:
            bad("R3", f"{building} floor {label} is not in floors.csv")
        if outdoor_feature and (building, label) != OUTDOOR_FLOOR:
            bad("R17", f"building {OUTDOOR_FLOOR[0]} goes with floor_label {OUTDOOR_FLOOR[1]} only")
        if floor_file.building and (building, label) != floor_file.floor:
            bad("R17", f"{building} floor {label} does not belong in {floor_file.name}")
    if outdoor_file and kind and kind != "outdoor":
        bad("R17", f"kind {kind} does not belong in {floor_file.name}: every line there is outdoor, and the build "
                   "tags the edges ending on an entrance as entrance_link")
    elif not outdoor_file and kind in OUTDOOR_KINDS:
        bad("R17", f"kind {kind} lines belong in OUTDOOR.gpkg")
    return problems


# --- features that must agree across files --------------------------------------------------------------------------

def connector_reason(connector_id: str, points: list[Feature],
                     traced_floors: set[str]) -> tuple[str | None, str | None]:
    """R5 for one connector id: (rejection reason, untraced far floor). Both None means a valid join."""
    owning, far = connector_floors(connector_id)
    if len(points) == 1:
        own = floor_code(points[0])
        if own not in (owning, far):
            return f"does not name this point's floor {own}", None
        other = far if own == owning else owning
        if other in traced_floors:
            return f"has only one point; floor {other} is traced, so it needs the other side", None
        # D12: the far floor is not traced yet (e.g. GGBL1-EECS2), so the join waits instead of rejecting.
        return None, other
    if len(points) > 2:
        return f"is used by {len(points)} points; a join has exactly two", None
    if points[0].attrs["building"] == points[1].attrs["building"]:
        return "joins two points in one building", None
    if {floor_code(point) for point in points} != {owning, far}:
        return "must be <building><floor_label>-<building><floor_label> naming both points", None
    return None, None


def check_connectors(src: Source, connectors: list[Feature]) -> tuple[list[Problem], list[Problem]]:
    """R5 across all floor files: the two sides of a join live in different files."""
    traced_floors = {f"{floor_file.building}{floor_file.label}" for floor_file in src.files}
    problems, warnings = [], []
    for connector_id, points in group_by(connectors, lambda point: point.attrs["connector_id"]).items():
        reason, untraced = connector_reason(connector_id, points, traced_floors)
        for point in points:
            if reason:
                problems.append(Problem(point.file, point.layer, point.fid, "R5", f"{connector_id} {reason}"))
            elif untraced:
                warnings.append(Problem(point.file, point.layer, point.fid, "W-deferred",
                                        f"{connector_id} skipped until floor {untraced} is traced"))
    return problems, warnings


def landing_reason(landings: list[Feature]) -> str | None:
    """R6 for one vlink_id. One vertical_links row needs one kind and one building."""
    if len(landings) < 2:
        return "has only one landing"
    if len({floor_code(landing) for landing in landings}) < len(landings):
        return "has two landings on one floor"
    if len({(landing.attrs["kind"], landing.attrs["building"]) for landing in landings}) > 1:
        return "landings disagree on kind or building"
    return None


def check_vertical(vertical: list[Feature]) -> list[Problem]:
    landings_of = group_by(vertical, lambda landing: landing.attrs["vlink_id"])
    return [Problem(landing.file, landing.layer, landing.fid, "R6", f"{vlink_id} {reason}")
            for vlink_id, landings in landings_of.items() if (reason := landing_reason(landings))
            for landing in landings]


def check_unique(rooms: list[Feature], entrances: list[Feature],
                 room_lines: dict[tuple[str, int], tuple[int, ...]]) -> tuple[list[Problem], list[Problem]]:
    """R7. Room numbers repeat only within a building (room_id is building-prefixed), counting suite members; an
    entrance_id is the entrances table's primary key, so it must be unique across all buildings. W-doors: every
    accepted second door, because a copied point whose number was never changed looks exactly like one."""
    # Every occurrence counts, so a member that repeats its parent ("2150" listing "2150") or itself ("2151;2151")
    # is caught here rather than as a duplicate room_id when the package is written.
    numbers_of = lambda room: [number for number in (room.attrs.get("room_number"), *suite_members(room.attrs))
                               if number]
    # A room with several doors is one point per door, pasted with identical attributes, so it counts once; points
    # that differ in any field are two rooms sharing a number, since the package can keep only one row. Most rooms
    # carry nothing but their number, so an identical copy is only a second door on a hallway line the room isn't on
    # yet: a copy on the same line is the same room typed twice. A point at a junction is on every line tied there,
    # so two copies at one corner can't pass as two doors.
    distinct, lines_of, extra_doors = [], {}, []
    for room in rooms:
        key, lines = tuple(sorted(room.attrs.items())), set(room_lines.get((room.file, room.fid), ()))
        if key in lines_of and lines and not lines & lines_of[key]:
            lines_of[key] |= lines
            extra_doors.append(room)
            continue
        lines_of.setdefault(key, set()).update(lines)
        distinct.append(room)
    room_count = Counter((room.attrs["building"], number) for room in distinct for number in numbers_of(room))
    entrance_count = Counter(entrance.attrs["entrance_id"] for entrance in entrances)
    problems = [Problem(room.file, room.layer, room.fid, "R7",
                        f"room number {number} repeats in {room.attrs['building']}")
                for room in rooms for number in dict.fromkeys(numbers_of(room))
                if room_count[(room.attrs["building"], number)] > 1]
    problems += [Problem(entrance.file, entrance.layer, entrance.fid, "R7",
                         f"entrance_id {entrance.attrs['entrance_id']} repeats")
                 for entrance in entrances if entrance_count[entrance.attrs["entrance_id"]] > 1]
    warnings = [Problem(room.file, room.layer, room.fid, "W-doors",
                        f"second door of room {room.attrs['room_number']}; check it isn't a copied point whose number "
                        "was never changed") for room in extra_doors]
    return problems, warnings


# --- geometry within one floor file ---------------------------------------------------------------------------------

def missed_snaps(lines: list[Feature], geoms: np.ndarray, tree: STRtree) -> list[Problem]:
    """W-snap: a dangling line end (touching no other line) within ATTACH of one. Ends at a junction never warn."""
    warnings = []
    for line_no, line in enumerate(lines):
        for end in map(Point, (line.geom.coords[0], line.geom.coords[-1])):
            others = [other for other in tree.query(end, predicate="dwithin", distance=ATTACH) if other != line_no]
            if others and min(geoms[other].distance(end) for other in others) > MERGE:
                warnings.append(Problem(line.file, line.layer, line.fid, "W-snap", f"line end {end.x:.3f} {end.y:.3f} "
                                        f"is within {ATTACH} m of another line without touching it"))
    return warnings


def barrier_lines(lines: list[Feature]) -> list[Problem]:
    """W-barrier: one step marked on a whole corridor would block step-free routes along all of it (D4)."""
    return [Problem(line.file, line.layer, line.fid, "W-barrier", f"{line.geom.length:.1f} m line carries a barrier "
                    "value; trace the barrier as its own short feature")
            for line in lines if line.geom.length > BARRIER_LENGTH
            and (line.attrs.get("step_free") == "no" or line.attrs.get("min_clear_width_m") is not None)]


def vertex_free_crossings(geoms: np.ndarray, tree: STRtree):
    """(first line_no, second line_no, x, y) for every crossing where neither line has a vertex. A crossing where
    either line has a vertex is already a proper junction."""
    for first, second in zip(*tree.query(geoms, predicate="crosses")):
        if first >= second:
            continue
        vertices = [shapely.points(shapely.get_coordinates(geoms[line_no])) for line_no in (first, second)]
        for x, y in shapely.get_coordinates(geoms[first].intersection(geoms[second])):
            if all(shapely.distance(line_vertices, Point(x, y)).min() > MERGE for line_vertices in vertices):
                yield int(first), int(second), x, y


def unshared_crossings(lines: list[Feature], geoms: np.ndarray, tree: STRtree) -> list[Problem]:
    """W-cross: lines crossing where neither has a vertex. VCN-3 joins them at the computed crossing, but the
    junction should be a shared vertex the tracer placed (D4). A crossing where either line has a vertex is already
    a proper junction and does not warn."""
    return [Problem(lines[first].file, lines[first].layer, lines[first].fid, "W-cross",
                    f"crosses fid {lines[second].fid} at {x:.3f} {y:.3f} with no vertex on either line; joined there, "
                    "but add a shared vertex in QGIS")
            for first, second, x, y in vertex_free_crossings(geoms, tree)]


def near_vertices(floor_file: FloorFile, geoms: np.ndarray) -> list[Problem]:
    """W-vertex: two distinct vertices closer than NEAR_VERTEX, probably meant to be one shared vertex."""
    vertices = np.unique(shapely.get_coordinates(geoms), axis=0) if len(geoms) else np.empty((0, 2))
    points = shapely.points(vertices)
    warnings = []
    for first, second in zip(*STRtree(points).query(points, predicate="dwithin", distance=NEAR_VERTEX)):
        gap = math.dist(vertices[first], vertices[second])
        if first < second and gap > SHARED_VERTEX:
            (x0, y0), (x1, y1) = vertices[first], vertices[second]
            warnings.append(Problem(floor_file.name, "hallways", None, "W-vertex",
                                    f"vertices {x0:.3f} {y0:.3f} and {x1:.3f} {y1:.3f} are {gap * 100:.1f} cm apart"))
    return warnings


def point_placement(floor_file: FloorFile, geoms: np.ndarray,
                    tree: STRtree) -> tuple[list[Problem], list[Problem], dict[tuple[str, int], tuple[int, ...]]]:
    """R4 (a point off the network) and W-tie (a point between two lines that project to different places), plus the
    line each room point attaches to, which R7 needs."""
    problems, warnings, room_lines = [], [], {}
    for point in (point for layer in POINT_LAYERS for point in floor_file.layers[layer] if point.geom is not None):
        line_no, tied = nearest(point.geom, geoms, tree)
        if point.layer == "rooms":
            room_lines[(point.file, point.fid)] = tied
        if line_no is None:
            problems.append(Problem(point.file, point.layer, point.fid, "R4",
                                    f"point is more than {MAX} m from every hallway line"))
            continue
        spots = [geoms[t].interpolate(geoms[t].project(point.geom)) for t in tied]
        if any(a.distance(b) > MERGE for a, b in combinations(spots, 2)):
            warnings.append(Problem(point.file, point.layer, point.fid, "W-tie", "point is equally close to lines "
                                    "that project to different places; the first line by geometry wins"))
    return problems, warnings, room_lines


def check_geometry(floor_file: FloorFile) -> tuple[list[Problem], list[Problem], dict[tuple[str, int], tuple[int, ...]]]:
    """Checks that need the floor's lines together; uses the same line order and index as VCN-3."""
    lines = hallway_lines(floor_file)
    geoms = np.array([line.geom for line in lines], dtype=object)
    tree = STRtree(geoms)
    problems, warnings, room_lines = point_placement(floor_file, geoms, tree)
    warnings += missed_snaps(lines, geoms, tree) + barrier_lines(lines)
    warnings += unshared_crossings(lines, geoms, tree) + near_vertices(floor_file, geoms)
    return problems, warnings, room_lines


# --- the outdoor file (CX-1) ----------------------------------------------------------------------------------------

def check_outdoor_file(outdoor: FloorFile) -> list[Problem]:
    """OUTDOOR.gpkg as a whole. It has no floors.csv row, warped floorplan or buildings.csv row (R3, R9, R12), but its
    layers are still EPSG:32617."""
    name = outdoor.name
    if outdoor.open_error:
        return [Problem(name, "", None, "R1", f"cannot open the file: {outdoor.open_error}")]
    problems = [Problem(name, layer, None, "R1", "required layer is missing") for layer in outdoor.missing]
    if "hallways" not in outdoor.missing and not hallway_lines(outdoor):
        problems.append(Problem(name, "hallways", None, "R1", "no outdoor lines: seed them with QuickOSM"))
    return problems + [Problem(name, layer, None, "R9", f"layer is EPSG:{epsg}, not EPSG:{EPSG}")
                       for layer, epsg in outdoor.epsg.items() if epsg != EPSG]


def check_doors(lines: list[Feature], entrances: list[Feature]) -> list[Problem]:
    """VCN-3 merges an outdoor line end lying on a traced entrance point into the entrance node. R20: a line end near
    an entrance but off it is a missed snap, which would otherwise leave the line dangling. R21: a line passing
    through the door with a vertex there would put a sidewalk on the entrance node, which must stay the outside end of
    the door; an end on entrances of two floors has no single door. R22: every traced entrance needs a line."""
    doors = [entrance for entrance in entrances if entrance.geom is not None]
    end_of = [(line, xy) for line in lines for xy in (line.geom.coords[0], line.geom.coords[-1])]
    ends = shapely.points([xy for _, xy in end_of])
    middles = [(line, shapely.points(shapely.get_coordinates(line.geom)[1:-1])) for line in lines]
    doors_at = group_by([(k, door) for door in doors for k in np.flatnonzero(shapely.distance(ends, door.geom) <= MERGE)],
                        lambda k_door: k_door[0])
    problems = []
    for door in doors:
        entrance_id, gaps = door.attrs["entrance_id"], shapely.distance(ends, door.geom)
        problems += [Problem(end_of[k][0].file, end_of[k][0].layer, end_of[k][0].fid, "R20",
                             f"ends {gaps[k] * 100:.1f} cm from entrance {entrance_id}; snap it onto the entrance")
                     for k in np.flatnonzero((gaps > MERGE) & (gaps <= MAX))]
        problems += [Problem(line.file, line.layer, line.fid, "R21", f"passes through entrance {entrance_id} with a "
                             "vertex there; only line ends may meet at a door")
                     for line, vertices in middles if len(vertices) and shapely.distance(vertices, door.geom).min() <= MERGE]
        if not (gaps <= MERGE).any():
            problems.append(Problem(door.file, door.layer, door.fid, "R22",
                                    f"entrance {entrance_id} has no outdoor line ending on it"))
    for k, found in doors_at.items():
        if len({floor_code(door) for _, door in found}) > 1:
            line = end_of[k][0]
            problems.append(Problem(line.file, line.layer, line.fid, "R21", "ends on entrances of different floors: "
                                    + ", ".join(sorted(door.attrs["entrance_id"] for _, door in found))))
    return problems


def check_footprints(src: Source, outdoor: FloorFile, entrances: list[Feature]) -> list[Problem]:
    """R23. Footprints of buildings with no floor file are ignored until CX-A2. GGBL and Dow share a wall and Dow's
    hallways run up to 2 cm outside its outline, so nothing here uses zero tolerance."""
    # CX-A2: every buildings.csv row is a destination, so each needs its outline, mapped inside or not.
    traced = {floor_file.building for floor_file in src.files if floor_file.building}
    listed = traced | {row["building_id"] for row in src.buildings if row.get("building_id")}
    coded = [footprint for footprint in outdoor.layers["footprints"]
             if footprint.geom is not None and footprint.attrs.get("building_code")]
    footprints = group_by((footprint for footprint in coded if footprint.attrs["building_code"] in listed),
                          lambda footprint: footprint.attrs["building_code"])
    problems = [Problem(outdoor.name, "footprints", None, "R23",
                        f"{building} has {len(footprints.get(building, []))} footprints; it needs exactly one")
                for building in sorted(listed) if len(footprints.get(building, [])) != 1]
    problems += [Problem(footprint.file, footprint.layer, footprint.fid, "R23",
                         f"building_code {footprint.attrs['building_code']} has no buildings.csv row")
                 for footprint in coded if footprint.attrs["building_code"] not in listed]
    for footprint in (footprint for group in footprints.values() for footprint in group):
        bad = lambda message: problems.append(Problem(footprint.file, footprint.layer, footprint.fid, "R23", message))
        if not footprint.geom.is_valid:
            bad(f"footprint is invalid: {shapely.is_valid_reason(footprint.geom)}")
        if footprint.geom.interiors:
            bad("footprint has holes; trace the outer outline only")
    for entrance in entrances:
        if entrance.geom is None or len(outline := footprints.get(entrance.attrs["building"], [])) != 1:
            continue
        if (gap := outline[0].geom.boundary.distance(entrance.geom)) > ENTRANCE_OUTLINE_M:
            problems.append(Problem(entrance.file, entrance.layer, entrance.fid, "R23",
                                    f"entrance is {gap:.2f} m from the outline of {entrance.attrs['building']}; "
                                    f"over {ENTRANCE_OUTLINE_M:g} m"))
    return problems


def unjoined_touches(lines: list[Feature], geoms: np.ndarray, tree: STRtree) -> list[Problem]:
    """W-unjoined: outdoors, lines join only at shared vertices (VCN-3), so a vertex lying on another line that has no
    vertex there, typically a T-join snapped without topological editing, is a silent dead end."""
    warnings = []
    for line_no, line in enumerate(lines):
        for x, y in shapely.get_coordinates(line.geom):
            for other_no in tree.query(Point(x, y), predicate="dwithin", distance=MERGE):
                other_vertices = shapely.points(shapely.get_coordinates(geoms[other_no]))
                if other_no != line_no and shapely.distance(other_vertices, Point(x, y)).min() > MERGE:
                    warnings.append(Problem(line.file, line.layer, line.fid, "W-unjoined",
                                            f"vertex {x:.3f} {y:.3f} lies on fid {lines[other_no].fid}, which has no "
                                            "vertex there, so they do not join; add a shared vertex if they meet"))
    return warnings


def outdoor_crossings(lines: list[Feature], geoms: np.ndarray, tree: STRtree) -> list[Problem]:
    """W-cross outdoors: unlike indoors, a vertex-free crossing is not joined, because it is usually a grade
    separation (the underpass)."""
    return [Problem(lines[first].file, lines[first].layer, lines[first].fid, "W-cross",
                    f"crosses fid {lines[second].fid} at {x:.3f} {y:.3f} with no shared vertex; not joined, as at the "
                    "underpass. Add a shared vertex if they meet at grade")
            for first, second, x, y in vertex_free_crossings(geoms, tree)]


def overlaps(lines: list[Feature], geoms: np.ndarray, tree: STRtree) -> list[Problem]:
    """W-overlap: R14 only catches duplicates with identical shapes; a sidewalk overlapping a crossing is a typical
    OSM duplicate."""
    warnings = []
    for first, second in zip(*tree.query(geoms, predicate="dwithin", distance=MERGE)):
        if first >= second:
            continue
        a, b = geoms[first], geoms[second]
        if (shared := max(a.intersection(b.buffer(MERGE)).length, b.intersection(a.buffer(MERGE)).length)) > OVERLAP_M:
            line = lines[first]
            warnings.append(Problem(line.file, line.layer, line.fid, "W-overlap",
                                    f"shares {shared:.2f} m with fid {lines[second].fid}; delete the duplicate"))
    return warnings


def check_pins(src: Source, outdoor: FloorFile, lines: list[Feature]) -> list[Problem]:
    """R24. A building without an indoor map is reached at one pin a person placed at its main door, on an outdoor line
    end so VCN-3 already makes it a node. A pin on a mapped building would bypass its traced entrances."""
    traced = {floor_file.building for floor_file in src.files if floor_file.building}
    listed = {row["building_id"] for row in src.buildings if row.get("building_id")}
    pins = [pin for pin in outdoor.layers["destinations"] if pin.geom is not None and pin.attrs.get("building_code")]
    by_code = group_by(pins, lambda pin: pin.attrs["building_code"])
    problems = [Problem(outdoor.name, "destinations", None, "R24",
                        f"{building} has {len(by_code.get(building, []))} pins; a building without floor files needs "
                        "exactly one at its main door")
                for building in sorted(listed - traced) if len(by_code.get(building, [])) != 1]
    end_lines = [(line, Point(xy)) for line in lines for xy in (line.geom.coords[0], line.geom.coords[-1])]
    for pin in pins:
        code = pin.attrs["building_code"]
        bad = lambda message: problems.append(Problem(pin.file, pin.layer, pin.fid, "R24", message))
        if code in traced:
            bad(f"{code} has floor files, so it is reached through its traced entrances; delete the pin")
        elif code not in listed:
            bad(f"building_code {code} has no buildings.csv row")
        at_end = [line for line, end in end_lines if end.distance(pin.geom) <= MERGE]
        if not at_end:
            bad("is not on the end of an outdoor line; snap it onto a line end at the door")
        elif all(line.attrs.get("access") != "public" for line in at_end):
            bad("its line end touches no public outdoor line")
        if any(other is not pin and other.geom.distance(pin.geom) <= MERGE for other in pins):
            bad("shares its line end with another pin")
    return problems


def inside_footprints(lines: list[Feature], outdoor: FloorFile) -> list[Problem]:
    """W-inside: only a warning, because arcades and building passages are legitimate."""
    shrunk = [footprint.geom.buffer(-INSIDE_M) for footprint in outdoor.layers["footprints"]
              if footprint.geom is not None and footprint.geom.is_valid]
    return [Problem(line.file, line.layer, line.fid, "W-inside", f"runs {inside:.2f} m into the part of a footprint more "
                    f"than {INSIDE_M:g} m from its outline; check it is a passage people walk")
            for line in lines for inside in [sum(line.geom.intersection(area).length for area in shrunk)] if inside > 0]


def check_outdoor(src: Source, outdoor: FloorFile, entrances: list[Feature]) -> tuple[list[Problem], list[Problem]]:
    """Every rule about the outdoor network that needs the file's lines together. W-snap and W-vertex apply as on any
    floor; W-cross keeps its test but not its join, and W-barrier does not apply (an outdoor flight of steps is often
    over 2 m)."""
    lines = hallway_lines(outdoor)
    geoms = np.array([line.geom for line in lines], dtype=object)
    tree = STRtree(geoms)
    problems = check_doors(lines, entrances) + check_footprints(src, outdoor, entrances) + check_pins(src, outdoor, lines)
    warnings = missed_snaps(lines, geoms, tree) + near_vertices(outdoor, geoms) + overlaps(lines, geoms, tree)
    warnings += outdoor_crossings(lines, geoms, tree) + unjoined_touches(lines, geoms, tree)
    return problems, warnings + inside_footprints(lines, outdoor)


# --- the stage ------------------------------------------------------------------------------------------------------

def validate(src: Source) -> tuple[list[Problem], list[Problem]]:
    """(rejections, warnings), each sorted by file, layer and feature so a tracer can work down the list."""
    problems, floor_rows = check_floor_rows(src)
    problems += check_building_rows(src)
    building_names = {row.get("building_id"): row.get("name") for row in src.buildings}
    warnings, room_lines = [], {}
    for floor_file in src.files:
        problems += check_floor_file(src, floor_file, floor_rows, building_names)
        problems += [problem for layer in floor_file.layers.values() for feature in layer
                     for problem in check_feature(feature, floor_file, floor_rows)]
        geometry_problems, geometry_warnings, floor_room_lines = check_geometry(floor_file)
        room_lines |= floor_room_lines
        problems += geometry_problems
        warnings += geometry_warnings

    # Cross-file checks only see features whose keys are filled; an empty key was already reported as R1.
    def complete(layer: str, *keys: str) -> list[Feature]:
        return [feature for floor_file in src.files for feature in floor_file.layers[layer]
                if all(feature.attrs.get(key) for key in ("building", "floor_label", *keys))]

    connectors = [connector for connector in complete("connectors", "connector_id")
                  if CONNECTOR_ID.fullmatch(connector.attrs["connector_id"])]
    connector_problems, connector_warnings = check_connectors(src, connectors)
    problems += connector_problems + check_vertical(complete("vertical", "vlink_id", "kind"))
    entrances = complete("entrances", "entrance_id")
    unique_problems, unique_warnings = check_unique(complete("rooms"), entrances, room_lines)
    problems += unique_problems
    warnings += unique_warnings

    # Every outdoor rule runs only when OUTDOOR.gpkg exists; a file that cannot be read whole gets only its R1/R9.
    if (outdoor := src.outdoor) is not None:
        file_problems = check_outdoor_file(outdoor)
        problems += file_problems + [problem for layer in outdoor.layers.values() for feature in layer
                                     for problem in check_feature(feature, outdoor, floor_rows)]
        if not file_problems:
            outdoor_problems, outdoor_warnings = check_outdoor(src, outdoor, entrances)
            problems += outdoor_problems
            warnings += outdoor_warnings
    return sorted(problems, key=report_order), sorted(warnings + connector_warnings, key=report_order)

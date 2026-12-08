"""VCN-3: graph derivation.

Attaches points to hallway lines, splits the lines into edges, clusters piece ends into nodes, gives every point its own
feature node, adds the doorway crossings and the outdoor network's entrance links, then numbers everything by stable keys
(4.5.1) so that neither file order nor QGIS feature ids can change the package."""
import hashlib
import math
from bisect import bisect_left
from collections import defaultdict
from itertools import combinations, pairwise
from typing import NamedTuple

import numpy as np
import shapely
from pyproj import Transformer
from shapely import Point, STRtree
from shapely.ops import substring

from .geometry import ATTACH, MERGE, hallway_lines, nearest
from .load import (ACCESS, EPSG, OUTDOOR_FLOOR, OUTDOOR_KINDS, POINT_LAYERS, VERTICAL_KINDS, Feature, FloorFile,
                   Problem, Source, group_by, suite_members)

# Piece ends that cluster wider than this (2 cm) are separate points chained together, not one junction (D6, R16).
CLUSTER_WIDTH_M = 0.02
# The two sides of a doorway join may sit at most this far apart (D1, R11).
DOORWAY_GAP_M = 1.0
# Width assumed for a hallway with no traced width_m, and for stair and elevator edges until surveyed.
DEFAULT_WIDTH_M = 2.5
CORRIDOR_KINDS = {"corridor", "lobby", "connector"}
FEATURE_KIND = {"rooms": "room", "connectors": "connector", "entrances": "entrance", "vertical": "vertical"}
TRACED_KEY = {"rooms": "room_number", "connectors": "connector_id", "entrances": "entrance_id", "vertical": "vlink_id"}
TO_WGS84 = Transformer.from_crs(f"EPSG:{EPSG}", "EPSG:4326", always_xy=True)
# OUTDOOR.gpkg goes through floor_graph() on this pseudo-floor; it never reaches the floors table.
OUTDOOR_ROW = {"floor_id": None, "level": None}
# An R18 message names at most this many targets, plus a count: an outdoor island can hold hundreds.
MAX_NAMED = 10

# A node or edge is a dict of its package columns plus build-only keys. Edges and table rows hold node dicts, not ids,
# until assign_ids() numbers the nodes.
type Node = dict
type Edge = dict
type XY = tuple[float, float]


class LineIndex(NamedTuple):
    """One floor's valid hallway lines, with the geometry arrays every splitting step shares. Lines are referred to
    by their position in `lines` (line_no)."""
    lines: list[Feature]
    geoms: np.ndarray
    tree: STRtree
    coords: list[list[XY]]
    offsets: list[list[float]]      # distance along the line at each vertex
    shared_only: bool               # outdoors, lines join only at shared vertices


class Piece(NamedTuple):
    line: Feature
    start: XY
    end: XY
    interior: list[XY]              # the line's own vertices strictly between start and end (bends, 4.4.1)


class Split(NamedTuple):
    pieces: list[Piece]
    ends: dict[XY, bool]            # every piece end and attach position -> whether it is a traced vertex
    attach_at: dict[tuple, tuple[XY, int]]   # point key -> (attach position, line_no)


class Features(NamedTuple):
    by_point: dict[tuple, tuple[Node, Edge]]   # point key -> (its feature node, its spur or transition)
    rooms: list[dict]
    entrances: list[dict]


class FloorGraph(NamedTuple):
    nodes: list[Node]
    edges: list[Edge]
    features: Features
    problems: list[Problem]


def stricter(*access: str) -> str:
    return max(access, key=ACCESS.index)


def vertical_step_free(kind: str) -> int:
    # Ramps count as not step-free until the first ramp is surveyed (plan open item).
    return int(kind == "elevator")


def feature_key(feature: Feature) -> tuple:
    return feature.file, feature.layer, feature.fid


def union_find_roots(count: int, pairs) -> list[int]:
    """The component root of each of `count` items, given the pairs that join them."""
    parent = list(range(count))

    def find(i: int) -> int:
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    for i, j in pairs:
        parent[find(i)] = find(j)
    return [find(i) for i in range(count)]


# --- positions along a line ---------------------------------------------------------------------------------------

def index_lines(floor_file: FloorFile) -> LineIndex:
    lines = hallway_lines(floor_file)
    geoms = np.array([line.geom for line in lines], dtype=object)
    coords = [list(geom.coords) for geom in geoms]
    offsets = [[0.0, *np.cumsum(np.hypot(*np.diff(np.asarray(c), axis=0).T)).tolist()] for c in coords]
    return LineIndex(lines, geoms, STRtree(geoms), coords, offsets, floor_file.floor == OUTDOOR_FLOOR)


def point_at(index: LineIndex, line_no: int, offset: float) -> tuple[XY, bool]:
    """Also says whether the point is a traced vertex: a vertex offset returns the vertex itself, so traced
    coordinates reach the package untouched."""
    offsets, coords = index.offsets[line_no], index.coords[line_no]
    k = bisect_left(offsets, offset)
    if offsets[k] == offset:
        return tuple(coords[k]), True
    t = (offset - offsets[k - 1]) / (offsets[k] - offsets[k - 1])
    (x0, y0), (x1, y1) = coords[k - 1], coords[k]
    return (x0 + t * (x1 - x0), y0 + t * (y1 - y0)), False


def project(index: LineIndex, line_no: int, point: Point) -> float:
    # GEOS can return a hair outside [0, length]; point_at() needs the offset inside the line.
    return min(max(index.geoms[line_no].project(point), 0.0), index.offsets[line_no][-1])


def offset_on(index: LineIndex, line_no: int, xy: XY) -> float:
    """Offset of a point lying on a line. The line's own vertex wins when one is within MERGE, so a junction lands
    exactly on the traced vertex instead of a computed point a fraction of a millimetre away."""
    distances = np.hypot(*(np.asarray(index.coords[line_no]) - xy).T)
    nearest_vertex = int(distances.argmin())
    if distances[nearest_vertex] <= MERGE:
        return index.offsets[line_no][nearest_vertex]
    return project(index, line_no, Point(xy))


def lines_under(index: LineIndex, points_xy: np.ndarray) -> list[tuple[int, int]]:
    """(point index, line_no) for every point lying on a line within MERGE, from one bulk spatial-index query, so
    splitting stays near-linear as the map grows."""
    if len(points_xy) == 0:
        return []
    point_indexes, line_nos = index.tree.query(shapely.points(points_xy), predicate="dwithin", distance=MERGE)
    return list(zip(point_indexes.tolist(), line_nos.tolist()))


# --- splitting --------------------------------------------------------------------------------------------------

def touch_offsets(index: LineIndex) -> list[set[float]]:
    """Where each line meets another, or itself (D4). A junction counts even when only one of the two lines has a
    vertex there, and where two lines cross with no vertex at all (W-cross): on one floor, crossing corridors meet.
    Outdoors, lines join only where both have a vertex (OSM ways share nodes, and QGIS topological editing inserts one
    on a snapped T-join), so a sidewalk crossing over the underpass, with no shared vertex, does not join it."""
    vertices = shapely.get_coordinates(index.geoms)            # every line's vertices, line by line
    owners = np.repeat(np.arange(len(index.lines)), [len(c) for c in index.coords]).tolist()
    vertex_offsets = [offset for offsets in index.offsets for offset in offsets]
    touches = [set() for _ in index.lines]
    for vertex, line_no in lines_under(index, vertices):
        owner = owners[vertex]
        if owner == line_no:
            continue
        offset = offset_on(index, line_no, vertices[vertex])
        if not index.shared_only or offset in index.offsets[line_no]:   # offset_on returns a vertex's own offset
            touches[line_no].add(offset)                    # its vertex lies on this line
            touches[owner].add(vertex_offsets[vertex])      # and so it touches the other line
    for first, second in zip(*index.tree.query(index.geoms, predicate="crosses").tolist()):
        if first < second and not index.shared_only:
            for xy in shapely.get_coordinates(index.geoms[first].intersection(index.geoms[second])):
                touches[first].add(offset_on(index, first, xy))
                touches[second].add(offset_on(index, second, xy))
    for line_no, line_touches in enumerate(touches):
        line_touches |= self_touches(index, line_no)
    return touches


def self_touches(index: LineIndex, line_no: int) -> set[float]:
    """A line that ends on its own middle (a lollipop or P shape) meets itself there; without a cut, its end would be
    a dead end lying on the corridor it touches."""
    geom, offsets, coords = index.geoms[line_no], index.offsets[line_no], index.coords[line_no]
    length = offsets[-1]
    skip = 2 * MERGE   # the stretch right next to an end is trivially within MERGE of it
    if length <= 2 * skip:
        return set()
    found = set()
    for end_offset, rest, rest_start in ((0.0, substring(geom, skip, length), skip),
                                         (length, substring(geom, 0.0, length - skip), 0.0)):
        end = Point(coords[0] if end_offset == 0.0 else coords[-1])
        if rest.distance(end) > MERGE:
            continue
        # As in offset_on(): the line's own vertex wins, but never the end vertex itself.
        vertex_offsets = [offset for offset, xy in zip(offsets, coords)
                          if abs(offset - end_offset) > skip and Point(xy).distance(end) <= MERGE]
        found.add(vertex_offsets[0] if vertex_offsets else rest_start + rest.project(end))
    return found


def snap(found: list[tuple[float, Feature]], targets: list[float]) -> list[tuple[float, Feature]]:
    """Slide attach positions along their line onto a vertex or touch point, else onto the previous kept position,
    within ATTACH, so nearly coincident attaches share a node instead of leaving micro-edges (4.2.3)."""
    kept, snapped = [], []
    for offset, point in sorted(found, key=lambda found_point: found_point[0]):
        # targets are sorted, so the nearest is one of the two either side; the lower wins a tie.
        k = bisect_left(targets, offset)
        target = min(targets[max(k - 1, 0):k + 1], key=lambda t: abs(t - offset))
        if abs(target - offset) <= ATTACH:
            offset = target
        elif kept and abs(offset - kept[-1]) <= ATTACH:
            offset = kept[-1]
        if not kept or kept[-1] != offset:
            kept.append(offset)
        snapped.append((offset, point))
    return snapped


type Attaches = list[list[tuple[float, Feature]]]   # per line_no: (offset, point) for each point attaching there


def attach_offsets(index: LineIndex, points: list[Feature], touches: list[set[float]]) -> Attaches:
    """Each line's snapped attach positions, with the points attaching there."""
    found = defaultdict(list)
    for point in points:
        line_no, _ = nearest(point.geom, index.geoms, index.tree)
        found[line_no].append((project(index, line_no, point.geom), point))
    return [snap(found[line_no], sorted({*index.offsets[line_no], *touches[line_no]}))
            for line_no in range(len(index.lines))]


def split_lines(index: LineIndex, touches: list[set[float]], snapped: Attaches) -> Split:
    """Cut every line at its touch points and attach positions (D4), and nowhere else."""
    ends: dict[XY, bool] = {}

    def mark(xy: XY, traced: bool) -> None:
        ends[xy] = ends.get(xy, False) or traced

    attach_at = {}
    for line_no, attaches in enumerate(snapped):
        for offset, point in attaches:
            xy, traced = point_at(index, line_no, offset)
            mark(xy, traced)
            attach_at[feature_key(point)] = xy, line_no

    # An attach position lying on an overlapping or crossing line splits that line too, so both lines share the node,
    # and a line traced twice splits identically for R14 to catch.
    attach_xy = np.array([xy for xy, _ in attach_at.values()]).reshape(-1, 2)
    attach_owner = [line_no for _, line_no in attach_at.values()]
    foreign_attaches = [set() for _ in index.lines]
    for attach, line_no in lines_under(index, attach_xy):
        if attach_owner[attach] != line_no:
            foreign_attaches[line_no].add(offset_on(index, line_no, attach_xy[attach]))
    pieces = []
    for line_no, line in enumerate(index.lines):
        cuts = {0.0, index.offsets[line_no][-1], *touches[line_no], *foreign_attaches[line_no]}
        cuts |= {offset for offset, _ in snapped[line_no]}
        for start, end in pairwise(split_loops(index, line_no, sorted(cuts))):
            start_xy, start_traced = point_at(index, line_no, start)
            end_xy, end_traced = point_at(index, line_no, end)
            mark(start_xy, start_traced)
            mark(end_xy, end_traced)
            interior = [tuple(xy) for xy, offset in zip(index.coords[line_no], index.offsets[line_no])
                        if start < offset < end]
            pieces.append(Piece(line, start_xy, end_xy, interior))
    return Split(pieces, ends, attach_at)


def split_loops(index: LineIndex, line_no: int, cuts: list[float]) -> list[float]:
    """A piece whose two ends meet, such as a loop corridor touching the network only at its start, would collapse
    into one node and vanish; a cut at its middle keeps it as two edges."""
    closed = [(start + end) / 2 for start, end in pairwise(cuts) if end - start > CLUSTER_WIDTH_M
              and math.dist(point_at(index, line_no, start)[0], point_at(index, line_no, end)[0]) <= CLUSTER_WIDTH_M]
    return sorted(cuts + closed)


def cluster(ends: dict[XY, bool], floor_file: FloorFile) -> tuple[dict[XY, XY], list[Problem]]:
    """Merge piece ends within MERGE into node positions (D6). Clustering, unlike rounding, has no bucket boundaries.
    A node sits on its first traced vertex, so traced coordinates survive; rounding to the millimetre comes last."""
    keys = list(ends)
    points = shapely.points(np.array(keys).reshape(-1, 2))
    roots = union_find_roots(len(keys), zip(*STRtree(points).query(points, predicate="dwithin", distance=MERGE)))
    groups = group_by(zip(keys, roots), lambda key_root: key_root[1])
    node_of, problems = {}, []
    for members in ([key for key, _ in group] for group in groups.values()):
        member_xy = np.array(members)
        width = np.hypot(*(member_xy[:, None, :] - member_xy[None, :, :]).transpose(2, 0, 1)).max()
        if width > CLUSTER_WIDTH_M:
            x, y = member_xy[0]
            problems.append(Problem(floor_file.name, "hallways", None, "R16",
                                    f"{len(members)} line ends near {x:.3f} {y:.3f} span {width * 100:.1f} cm; "
                                    f"over {CLUSTER_WIDTH_M * 100:g} cm"))
        traced = [xy for xy in members if ends[xy]]
        x, y = min(traced, key=lambda xy: (round(xy[0], 3), round(xy[1], 3))) if traced else member_xy.mean(axis=0)
        node_of |= dict.fromkeys(members, (round(float(x), 3), round(float(y), 3)))
    return node_of, problems


# --- nodes and edges ------------------------------------------------------------------------------------------------

def new_node(floor: dict, floor_file: FloorFile, xy: XY, kind: str, layer: str = "hallways", traced_key: str = "",
             ref_id: str | None = None, target: str | None = None) -> Node:
    """`file`, `layer` and `key` exist only for the stable-id sort (4.5.1). `target` marks the nodes R18 must connect:
    "both" (reachable and able to leave), "arrive" (an exit-only entrance only has to be reachable) or None."""
    return {"kind": kind, "floor_id": floor["floor_id"], "level": floor["level"], "x": xy[0], "y": xy[1],
            "ref_id": ref_id, "file": floor_file.name, "layer": layer, "key": traced_key, "target": target}


def edge(start: Node, end: Node, kind: str, *, transition_type=None, ref_id=None, interior=(), access="public",
         step_free=1, min_clear_width_m=None, width_m=DEFAULT_WIDTH_M, name=None, exit_only=0, covered=1,
         source_line: Feature | None = None) -> Edge:
    """Unoriented until finish_edge(). `entry` is always 'open' because it is not traced (D11)."""
    return {"start": start, "end": end, "kind": kind, "transition_type": transition_type, "ref_id": ref_id,
            "interior": list(interior), "access": access, "step_free": step_free,
            "min_clear_width_m": min_clear_width_m,
            "entry": "open", "covered": covered, "width_m": width_m, "name": name, "exit_only": exit_only,
            "source_line": source_line}


def traced_edge(piece: Piece, start: Node, end: Node) -> Edge:
    """Step 11: a traced edge copies its attributes from the line it was cut from."""
    attrs = piece.line.attrs
    return edge(start, end, attrs["kind"], interior=piece.interior, access=attrs["access"],
                step_free=int(attrs["step_free"] == "yes"), min_clear_width_m=attrs.get("min_clear_width_m"),
                width_m=attrs.get("width_m") or DEFAULT_WIDTH_M, name=attrs.get("name"),
                # Only outdoor lines trace `covered`; an indoor line leaves it empty and is covered.
                # Outdoors, a missing value must never make a sidewalk count as covered.
                covered=int(attrs.get("covered") == "yes" if attrs["kind"] in OUTDOOR_KINDS
                            else attrs.get("covered") != "no"), source_line=piece.line)


def corridor_graph(split: Split, node_of: dict[XY, XY], floor: dict,
                   floor_file: FloorFile) -> tuple[dict[XY, Node], list[Edge]]:
    """A piece whose two ends fell into one cluster is shorter than CLUSTER_WIDTH_M (split_loops() halves longer
    ones), so dropping it loses no corridor."""
    kept = [piece for piece in split.pieces if node_of[piece.start] != node_of[piece.end]]
    attach_positions = {node_of[xy] for xy, _ in split.attach_at.values()}
    used = attach_positions | {node_of[xy] for piece in kept for xy in (piece.start, piece.end)}
    # D7: a corridor node where a point attaches is `attach`; every other corridor node is a `junction`.
    nodes = {xy: new_node(floor, floor_file, xy, "attach" if xy in attach_positions else "junction") for xy in used}
    return nodes, [traced_edge(piece, nodes[node_of[piece.start]], nodes[node_of[piece.end]]) for piece in kept]


def room_access(corridor_edges_here: list[Edge], line: Feature) -> str:
    # D11: a room on, or at a junction with, any non-public corridor is private.
    corridor_access = stricter(*(e["access"] for e in corridor_edges_here), line.attrs["access"])
    return "public" if corridor_access == "public" else "private"


def reach_target(layer: str, attrs: dict, access: str | None) -> str | None:
    """What R18 asks of this point's node; all entrances are routable (D11)."""
    match layer:
        case "rooms" | "connectors":
            return "both" if access == "public" else None
        case "entrances":
            return "arrive" if attrs.get("exit_only") == "yes" else "both"
        case _:
            return None


def feature_graph(index: LineIndex, split: Split, node_of: dict[XY, XY], corridor_nodes: dict[XY, Node],
                  corridor_edges: list[Edge], points: list[Feature], floor: dict, floor_file: FloorFile) -> Features:
    """One feature node per point on a zero-length spur or transition from its attach node (4.2.3), plus the
    package rows the points produce. Edge defaults follow the plan's defaults table."""
    at_node = group_by([(end, e) for e in corridor_edges for end in (e["start"], e["end"])],
                       lambda end_edge: (end_edge[0]["x"], end_edge[0]["y"]))

    features, rooms, entrances = {}, [], []
    for point in points:
        attach_xy, line_no = split.attach_at[feature_key(point)]
        attach = corridor_nodes[node_of[attach_xy]]
        here = [e for _, e in at_node.get((attach["x"], attach["y"]), [])]
        width = min((e["width_m"] for e in here if e["kind"] in CORRIDOR_KINDS), default=DEFAULT_WIDTH_M)
        attrs, layer = point.attrs, point.layer
        room_id = f"{attrs['building']}-{attrs['room_number']}" if layer == "rooms" else None
        # Entrances have no access field: an entrance transition is always public (defaults table).
        access = (room_access(here, index.lines[line_no]) if layer == "rooms"
                  else "public" if layer == "entrances" else attrs["access"])
        node = new_node(floor, floor_file, (attach["x"], attach["y"]), FEATURE_KIND[layer], layer,
                        attrs[TRACED_KEY[layer]], room_id or attrs[TRACED_KEY[layer]],
                        target=reach_target(layer, attrs, access))
        step_free = int(attrs.get("step_free") == "yes")
        match layer:
            case "rooms":
                link = edge(attach, node, "spur", width_m=width)
                rooms += room_rows(attrs, room_id, node, access, floor)
            case "connectors":
                link = edge(attach, node, "transition", transition_type="connector", ref_id=attrs["connector_id"],
                            access=access, step_free=step_free, width_m=width, name=attrs.get("name"))
            case "entrances":
                link = edge(attach, node, "transition", transition_type="entrance", ref_id=attrs["entrance_id"],
                            step_free=step_free, width_m=width, name=attrs.get("name"),
                            exit_only=int(attrs.get("exit_only") == "yes"))
                entrances.append(entrance_row(attrs, node, step_free))
            case "vertical":
                link = edge(attach, node, "transition", transition_type=attrs["kind"], ref_id=attrs["vlink_id"],
                            access=access, step_free=vertical_step_free(attrs["kind"]), width_m=width,
                            name=attrs.get("name"), exit_only=int(attrs["no_reentry"] == "yes"))
            case _:
                raise ValueError(f"no feature node for layer {layer!r}")
        features[feature_key(point)] = node, link
    return Features(features, merged_doors(rooms), entrances)


def room_rows(attrs: dict, room_id: str, node: Node, access: str, floor: dict) -> list[dict]:
    """The room's row plus one per suite member, sharing its node, so routing to a member routes to the parent's door
    (4.8.3). `space_type` is a placeholder (D11)."""
    parent = {"room_id": room_id, "building_id": attrs["building"], "floor_id": floor["floor_id"],
              "room_number": attrs["room_number"], "node": node, "space_type": "other", "access": access,
              "display_name": attrs.get("display_name"), "suite_parent": None, "aliases": attrs.get("aliases")}
    members = [parent | {"room_id": f"{attrs['building']}-{number}", "room_number": number, "display_name": None,
                         "suite_parent": room_id, "aliases": None} for number in suite_members(attrs)]
    return [parent, *members]


def merged_doors(rows: list[dict]) -> list[dict]:
    """One row per room: every door point makes a room node with the room's ref_id, and the row keeps the first door's
    node. D11 decides access per door, and one public door makes the room reachable, so any public door wins."""
    merged = {}
    for row in rows:
        kept = merged.setdefault(row["room_id"], row)
        merged[row["room_id"]] = kept | {"access": "public"} if row["access"] == "public" else kept
    return list(merged.values())


def entrance_row(attrs: dict, node: Node, step_free: int) -> dict:
    lon, lat = TO_WGS84.transform(node["x"], node["y"])   # always_xy: longitude first, so unpack by name
    # entrance_class and entry are placeholders (D11).
    return {"entrance_id": attrs["entrance_id"], "node": node, "entrance_class": "main", "step_free": step_free,
            "entry": "open", "lat": lat, "lon": lon, "name": attrs.get("name")}


def floor_graph(floor_file: FloorFile, floor: dict, points: list[Feature]) -> FloorGraph:
    """VCN-3 steps 1 to 7 for one floor file. Floors never share nodes, even at equal coordinates."""
    index = index_lines(floor_file)
    touches = touch_offsets(index)
    split = split_lines(index, touches, attach_offsets(index, points, touches))
    node_of, problems = cluster(split.ends, floor_file)
    corridor_nodes, corridor_edges = corridor_graph(split, node_of, floor, floor_file)
    features = feature_graph(index, split, node_of, corridor_nodes, corridor_edges, points, floor, floor_file)
    feature_nodes = [node for node, _ in features.by_point.values()]
    links = [link for _, link in features.by_point.values()]
    return FloorGraph([*corridor_nodes.values(), *feature_nodes], corridor_edges + links, features, problems)


# --- joins between floors ---------------------------------------------------------------------------------------

def doorways(pairs: list[dict],
             features: dict[tuple, tuple[Node, Edge]]) -> tuple[list[Edge], list[dict], list[Problem]]:
    """One `connector` edge between the two connector nodes of each doorway join (D1, D2), and its `connectors` row."""
    crossings, rows, problems = [], [], []
    for pair in pairs:
        owner, far = pair["a"], pair["b"]
        owner_node, owner_transition = features[feature_key(owner)]
        far_node, far_transition = features[feature_key(far)]
        gap = math.dist((owner_node["x"], owner_node["y"]), (far_node["x"], far_node["y"]))
        if gap > DOORWAY_GAP_M:
            message = (f"{pair['connector_id']} connector nodes are {gap:.2f} m apart after snapping; "
                       f"over {DOORWAY_GAP_M:g} m")
            problems += [Problem(side.file, side.layer, side.fid, "R11", message) for side in (owner, far)]
        # A crossing is as strict as its stricter side and step-free only if both sides are (4.4.1).
        shared = {"access": stricter(owner.attrs["access"], far.attrs["access"]),
                  "step_free": int(owner.attrs["step_free"] == far.attrs["step_free"] == "yes"),
                  "name": owner.attrs.get("name") or far.attrs.get("name")}
        width = min(owner_transition["width_m"], far_transition["width_m"])
        crossings.append(edge(owner_node, far_node, "connector", ref_id=pair["connector_id"], width_m=width, **shared))
        rows.append({"connector_id": pair["connector_id"], "join_type": "doorway", "node_a": owner_node,
                     "node_b": far_node, "floor_a": pair["floor_a"], "floor_b": pair["floor_b"], "level": pair["level"],
                     "entry": "open"} | shared)
    return crossings, rows, problems


def verticals(src: Source, floors: dict,
              features: dict[tuple, tuple[Node, Edge]]) -> tuple[list[Edge], list[dict], list[dict]]:
    """Stairs and ramps join consecutive landings by level; elevators join every pair of served floors."""
    every_landing = [(floors[floor_file.floor]["level"], features[feature_key(landing)][0], landing)
                     for floor_file in src.files for landing in floor_file.layers["vertical"]]
    landings_of = group_by(every_landing, lambda level_node_landing: level_node_landing[2].attrs["vlink_id"])
    edges, links, landing_rows = [], [], []
    for vlink_id, landings in sorted(landings_of.items()):
        landings.sort(key=lambda landing: landing[0])
        kind, building = landings[0][2].attrs["kind"], landings[0][2].attrs["building"]
        joined = combinations(landings, 2) if kind == "elevator" else pairwise(landings)
        edges += [edge(lower_node, upper_node, kind, ref_id=vlink_id, step_free=vertical_step_free(kind),
                       access=stricter(lower.attrs["access"], upper.attrs["access"]),
                       name=lower.attrs.get("name") or upper.attrs.get("name"))
                  for (_, lower_node, lower), (_, upper_node, upper) in joined]
        names = [landing.attrs["name"] for *_, landing in landings if landing.attrs.get("name")]
        links.append({"vlink_id": vlink_id, "kind": kind, "building_id": building,
                      "access": stricter(*(landing.attrs["access"] for *_, landing in landings)),
                      "name": names[0] if names else None})
        landing_rows += [{"vlink_id": vlink_id, "node": node, "level": level} for level, node, _ in landings]
    return edges, links, landing_rows


def entrance_links(outdoor: FloorGraph, doors: list[tuple[Node, Point]]) -> tuple[list[Node], list[Edge]]:
    """The cross-file join of the outdoor network, as doorways() is for connectors, pairing by position: an outdoor node
    on a traced entrance point (`doors`: (entrance node, traced point)) is merged into the entrance node rather than
    bridged, and its edges become `entrance_link`. VCN-1 guarantees only line ends meet there (R20, R21), so the entrance
    node stays the outside end of the door and the route reads path -> entrance_link -> entrance -> transition ->
    attach. Every node left on a public outdoor edge becomes an R18 target, which makes R18's existing checks the CX-1
    acceptance test: every room reaches the outdoor network and back."""
    merged = {id(node): door for node in outdoor.nodes for door, traced in doors
              if traced.distance(Point(node["x"], node["y"])) <= MERGE}
    swap = lambda node: merged.get(id(node), node)
    at_door = lambda e: id(e["start"]) in merged or id(e["end"]) in merged
    edges = [e | {"start": swap(e["start"]), "end": swap(e["end"]), "kind": "entrance_link" if at_door(e) else e["kind"]}
             for e in outdoor.edges]
    on_public = {id(end) for e in edges if e["access"] == "public" for end in (e["start"], e["end"])}
    nodes = [node for node in outdoor.nodes if id(node) not in merged]
    for node in nodes:
        node["target"] = "both" if id(node) in on_public else node["target"]
    return nodes, edges


# --- ids, geometry and connectivity -----------------------------------------------------------------------------

def bearing(segments) -> float | None:
    """Compass bearing of the first segment with any length; rounding can leave a zero-length one next to a node."""
    for (x0, y0), (x1, y1) in segments:
        if (x0, y0) != (x1, y1):
            degrees = math.degrees(math.atan2(x1 - x0, y1 - y0)) % 360.0
            return 0.0 if degrees >= 360.0 else degrees   # -1e-15 % 360 is 360.0
    return None


def finish_edge(e: Edge) -> Edge:
    """Orient (D8), then derive shape, length and bearings from the final rounded node coordinates (step 12)."""
    start, end, interior = e["start"], e["end"], e["interior"]
    # Spurs and transitions always run attach -> feature; walking them from -> to means entering (4.8.1).
    if e["kind"] not in ("spur", "transition") and start["node_id"] > end["node_id"]:
        start, end, interior = end, start, interior[::-1]
    shape = [(start["x"], start["y"]), *((round(x, 3), round(y, 3)) for x, y in interior), (end["x"], end["y"])]
    segments = list(pairwise(shape))
    length = sum(math.dist(a, b) for a, b in segments)
    has_bearing = e["kind"] not in VERTICAL_KINDS and length >= MERGE
    return e | {"from_node": start["node_id"], "to_node": end["node_id"], "length_m": length,
                "shape": ";".join(f"{x:.3f} {y:.3f}" for x, y in shape),
                "start_bearing_deg": bearing(segments) if has_bearing else None,
                "end_bearing_deg": bearing(reversed(segments)) if has_bearing else None}


def node_sort_key(node: Node) -> tuple:
    # Outdoor nodes (no floor) sort after every floor's, so outdoor edits never shift indoor ids, whatever a future
    # floor file is called.
    return node["floor_id"] is None, node["file"], node["layer"], node["x"], node["y"], node["kind"], node["key"]


def edge_sort_key(e: Edge) -> tuple:
    # The plan (4.5.1) and the app contract name a shape hash as the last key; it keeps keys short and fixed-size.
    low, high = sorted((e["from_node"], e["to_node"]))
    return low, high, e["kind"], hashlib.sha256(e["shape"].encode()).hexdigest()


def assign_ids(nodes: list[Node], edges: list[Edge]) -> tuple[list[Node], list[Edge], list[Problem]]:
    """Stable ids (4.5.1): sort by content, never by file order or QGIS fid. A tie left over means the same thing was
    traced twice, and fails (R14). Ids are written onto the node dicts themselves because edges and table rows hold
    those dicts; finish_edge() then reads them."""
    nodes = sorted(nodes, key=node_sort_key)
    problems = [Problem(node["file"], node["layer"], None, "R14",
                        f"two {node['kind']} nodes tie at {node['x']:.3f} {node['y']:.3f} {node['key']!r}")
                for node, following in pairwise(nodes) if node_sort_key(node) == node_sort_key(following)]
    for node_id, node in enumerate(nodes, 1):
        node["node_id"] = node_id

    finished = sorted((finish_edge(e) for e in edges), key=edge_sort_key)
    for e, following in pairwise(finished):
        if edge_sort_key(e) == edge_sort_key(following) and e["source_line"] and following["source_line"]:
            line = e["source_line"]
            problems.append(Problem(line.file, line.layer, line.fid, "R14",
                                    f"traced twice (with fid {following['source_line'].fid}): {e['shape'][:80]}"))
    for edge_id, e in enumerate(finished, 1):
        e["edge_id"] = edge_id
    return nodes, finished, problems


def connectivity(nodes: list[Node], edges: list[Edge]) -> list[Problem]:
    """R18: every target node (public room, public connector, entrance) must share the main network over public
    edges. This is the proposal's coverage report (4.9.1) moved into the build."""
    public = [e for e in edges if e["access"] == "public"]
    roots = union_find_roots(len(nodes) + 1, [(e["from_node"], e["to_node"]) for e in public])   # ids start at 1
    components = group_by(nodes, lambda node: roots[node["node_id"]])
    targeted = [component for component in components.values() if any(node["target"] for node in component)]
    if not targeted:
        return []
    # The main network is the component with the most targets; ties go to the one holding the lowest node id.
    targeted.sort(key=lambda component: (-sum(bool(node["target"]) for node in component), component[0]["node_id"]))
    main = targeted[0]
    return [cut_off_problem(component, main, edges) for component in targeted[1:]] + one_way_problems(main, public)


def one_way_problems(main: list[Node], public: list[Edge]) -> list[Problem]:
    """Within the main network, exit-only edges (exit-only entrances, no_reentry landings) can be walked from -> to
    only, so a target joined to the rest only through one is still unreachable in one direction."""
    onward, back = defaultdict(list), defaultdict(list)
    for e in public:
        onward[e["from_node"]].append(e["to_node"])
        back[e["to_node"]].append(e["from_node"])
        if not e["exit_only"]:
            onward[e["to_node"]].append(e["from_node"])
            back[e["from_node"]].append(e["to_node"])
    # Start from a target that must both arrive and leave; an exit-only entrance only has to be reachable.
    start = next((node for node in main if node["target"] == "both"), None)
    if start is None:
        return []
    reachable, can_return = reach(onward, start["node_id"]), reach(back, start["node_id"])
    stranded = [node for node in main if node["target"] and (node["node_id"] not in reachable
                or node["target"] == "both" and node["node_id"] not in can_return)]
    if not stranded:
        return []
    return [Problem(stranded[0]["file"], "", None, "R18", f"reachable in one direction only, through an exit-only "
                    f"edge: {target_names(stranded)}")]


def target_names(nodes: list[Node]) -> str:
    """Outdoor nodes have no ref_id, so they are named by position."""
    names = [node["ref_id"] or f"outdoor {node['x']:.3f} {node['y']:.3f}" for node in nodes]
    more = f" and {len(names) - MAX_NAMED} more" if len(names) > MAX_NAMED else ""
    return ", ".join(names[:MAX_NAMED]) + more


def reach(neighbours: dict[int, list[int]], start: int) -> set[int]:
    seen, todo = {start}, [start]
    while todo:
        for following in neighbours[todo.pop()]:
            if following not in seen:
                seen.add(following)
                todo.append(following)
    return seen


def cut_off_problem(component: list[Node], main: list[Node], edges: list[Edge]) -> Problem:
    """Names the cut-off targets and the closest gap to the main network, measured between the drawn corridors (not
    just their nodes), so it points at the actual missed snap."""
    def drawn(nodes: list[Node], floor_id: str):
        ids = {node["node_id"] for node in nodes if node["floor_id"] == floor_id}
        lines = [shapely.LineString([tuple(map(float, xy.split())) for xy in e["shape"].split(";")])
                 for e in edges if e["from_node"] in ids and e["to_node"] in ids]
        points = shapely.MultiPoint([(node["x"], node["y"]) for node in nodes if node["floor_id"] == floor_id])
        return shapely.GeometryCollection([*lines, points])

    # Outdoor nodes have floor_id None, which neither sorts nor compares against a floor id.
    floor_order = lambda floor_id: floor_id or ""
    shared_floors = {node["floor_id"] for node in component} & {node["floor_id"] for node in main}
    gaps = [(drawn(component, floor_id).distance(drawn(main, floor_id)), floor_id)
            for floor_id in sorted(shared_floors, key=floor_order)]
    closest = min(gaps, default=None, key=lambda gap_floor: (gap_floor[0], floor_order(gap_floor[1])))
    gap = f"closest gap {closest[0]:.2f} m on {closest[1] or 'outdoors'}" if closest else "no shared floor"
    cut = target_names([node for node in component if node["target"]])
    return Problem(component[0]["file"], "", None, "R18", f"cut off from the main network: {cut}; {gap}")


def derive(src: Source, floors: dict, pairs: list[dict]) -> tuple[dict[str, list[dict]], list[Problem]]:
    """All package tables except buildings, floors, aliases and manifest (write.py), plus VCN-3's problems."""
    paired = {feature_key(side) for pair in pairs for side in (pair["a"], pair["b"])}
    nodes, edges, features, rooms, entrances, problems, doors = [], [], {}, [], [], [], []
    for floor_file in src.files:
        # One-sided connectors (D12) have no pair and stay out of the graph.
        points = [point for layer in POINT_LAYERS for point in floor_file.layers[layer]
                  if layer != "connectors" or feature_key(point) in paired]
        points.sort(key=lambda point: (point.layer, point.attrs[TRACED_KEY[point.layer]], point.geom.x, point.geom.y))
        floor = floor_graph(floor_file, floors[floor_file.floor], points)
        doors += [(floor.features.by_point[feature_key(point)][0], point.geom)
                  for point in points if point.layer == "entrances"]
        nodes += floor.nodes
        edges += floor.edges
        features |= floor.features.by_point
        rooms += floor.features.rooms
        entrances += floor.features.entrances
        problems += floor.problems
    if src.outdoor is not None:
        outdoor = floor_graph(src.outdoor, OUTDOOR_ROW, [])
        outdoor_nodes, outdoor_edges = entrance_links(outdoor, doors)
        nodes += outdoor_nodes
        edges += outdoor_edges
        problems += outdoor.problems
    crossings, connectors, doorway_problems = doorways(pairs, features)
    vertical_edges, links, landings = verticals(src, floors, features)
    nodes, edges, id_problems = assign_ids(nodes, edges + crossings + vertical_edges)
    problems += doorway_problems + id_problems + connectivity(nodes, edges)
    # CX-A2: R24 puts each pin on an outdoor line end, so its node already exists; floor nodes are never a pin's,
    # because a line end merged into an entrance belongs to the door.
    outdoor_nodes = [node for node in nodes if node["floor_id"] is None]
    destinations = {pin.attrs["building_code"]: node["node_id"]
                    for pin in (src.outdoor.layers["destinations"] if src.outdoor else [])
                    if pin.geom is not None and pin.attrs.get("building_code")
                    for node in outdoor_nodes if math.dist((node["x"], node["y"]), (pin.geom.x, pin.geom.y)) <= MERGE}

    with_node_id = lambda rows: [row | {"node_id": row["node"]["node_id"]} for row in rows]
    return {
        "nodes": nodes,
        "edges": edges,
        "rooms": with_node_id(rooms),
        "connectors": [row | {"node_a": row["node_a"]["node_id"], "node_b": row["node_b"]["node_id"]}
                       for row in connectors],
        "vertical_links": links,
        "vertical_landings": with_node_id(landings),
        "entrances": with_node_id(entrances),
        "destinations": destinations,
    }, problems

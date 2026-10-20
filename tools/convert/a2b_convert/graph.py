"""VCN-3: graph derivation. Attach points to lines, split lines, cluster piece ends into nodes, add feature nodes
and doorway crossings, then number everything by stable keys (4.5.1) so file order and QGIS fids never matter."""
import hashlib
import math
from bisect import bisect_left
from collections import defaultdict
from itertools import combinations, pairwise

import numpy as np
import shapely
from pyproj import Transformer
from shapely import Point, STRtree

from .load import POINT_LAYERS, FloorFile, Problem, Source
from .validate import ATTACH, MERGE, hallway_lines, nearest, suite_members

CLUSTER_WIDTH = 0.02
DOORWAY_GAP = 1.0
DEFAULT_WIDTH = 2.5
CORRIDOR_KINDS = {"corridor", "lobby", "connector"}
VERTICAL_KINDS = {"stair", "elevator", "ramp"}
FEATURE_KIND = {"rooms": "room", "connectors": "connector", "entrances": "entrance", "vertical": "vertical"}
TRACED_KEY = {"rooms": "room_number", "connectors": "connector_id", "entrances": "entrance_id", "vertical": "vlink_id"}
STRICTNESS = ("public", "private", "service")
TO_WGS84 = Transformer.from_crs("EPSG:32617", "EPSG:4326", always_xy=True)


def stricter(*access) -> str:
    return max(access, key=STRICTNESS.index)


def key_of(f) -> tuple:
    return f.file, f.layer, f.fid


def cumulative(coords) -> list[float]:
    return [0.0, *np.cumsum(np.hypot(*np.diff(np.asarray(coords), axis=0).T)).tolist()]


def at(coords, cum, s) -> tuple[tuple[float, float], bool]:
    """The point s metres along a line, and whether it is a traced vertex: vertex positions pass through untouched."""
    k = bisect_left(cum, s)
    if cum[k] == s:
        return tuple(coords[k]), True
    t = (s - cum[k - 1]) / (cum[k] - cum[k - 1])
    (x0, y0), (x1, y1) = coords[k - 1], coords[k]
    return (x0 + t * (x1 - x0), y0 + t * (y1 - y0)), False


def snap(found, targets) -> list[tuple[float, object]]:
    """Slide attach positions along their line onto a vertex or touch point, else onto the previous kept position,
    within ATTACH, so near-coincident attaches never leave micro-edges (4.2.3)."""
    kept, out = [], []
    for s, p in sorted(found, key=lambda sp: sp[0]):
        t = min(targets, key=lambda t: abs(t - s))
        s = t if abs(t - s) <= ATTACH else kept[-1] if kept and abs(s - kept[-1]) <= ATTACH else s
        if not kept or kept[-1] != s:
            kept.append(s)
        out.append((s, p))
    return out


def cluster(ends: dict[tuple, bool], ff: FloorFile) -> tuple[dict[tuple, tuple], list[Problem]]:
    """Union-find over piece ends within MERGE; a cluster sits on its first traced vertex, rounded to the millimetre."""
    keys = list(ends)
    pts = shapely.points(np.array(keys).reshape(-1, 2))
    parent = list(range(len(keys)))

    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    for i, j in zip(*STRtree(pts).query(pts, predicate="dwithin", distance=MERGE)):
        parent[find(i)] = find(j)
    groups = defaultdict(list)
    for i in range(len(keys)):
        groups[find(i)].append(keys[i])
    node_of, problems = {}, []
    for members in groups.values():
        cs = np.array(members)
        width = np.hypot(*(cs[:, None, :] - cs[None, :, :]).transpose(2, 0, 1)).max()
        if width > CLUSTER_WIDTH:
            problems.append(Problem(ff.name, "hallways", None, "R16", f"{len(members)} line ends near {cs[0][0]:.3f} {cs[0][1]:.3f} span {width * 100:.1f} cm; over {CLUSTER_WIDTH * 100:g} cm"))
        traced = [c for c in members if ends[c]]
        x, y = min(traced, key=lambda c: (round(c[0], 3), round(c[1], 3))) if traced else cs.mean(axis=0)
        node_of |= dict.fromkeys(members, (round(float(x), 3), round(float(y), 3)))
    return node_of, problems


def edge(a, b, kind, *, transition_type=None, ref_id=None, interior=(), access="public", step_free=1,
         min_clear_width_m=None, width_m=DEFAULT_WIDTH, name=None, exit_only=0, source=None) -> dict:
    return {"a": a, "b": b, "kind": kind, "transition_type": transition_type, "ref_id": ref_id, "interior": list(interior),
            "access": access, "step_free": step_free, "min_clear_width_m": min_clear_width_m, "entry": "open", "covered": 1,
            "width_m": width_m, "name": name, "exit_only": exit_only, "source": source}


def position_on(i, c, geoms, coords, cums) -> float:
    """Distance along line i of a point lying on it, taken at line i's own vertex when one is within MERGE."""
    d = np.hypot(*(np.asarray(coords[i]) - c).T)
    return cums[i][int(d.argmin())] if d.min() <= MERGE else min(max(geoms[i].project(Point(c)), 0.0), cums[i][-1])


def foreign_positions(i, pts, owner, geoms, coords, cums) -> set[float]:
    """Positions along line i of other lines' points (vertices or attach positions) that lie on it within MERGE."""
    if not len(pts):
        return set()
    near = STRtree(shapely.points(pts)).query(geoms[i], predicate="dwithin", distance=MERGE)
    return {position_on(i, pts[v], geoms, coords, cums) for v in near if owner[v] != i}


def floor_graph(ff: FloorFile, floor: dict, points: list) -> dict:
    lines = hallway_lines(ff)
    geoms = np.array([f.geom for f in lines], dtype=object)
    tree = STRtree(geoms)
    coords = [list(g.coords) for g in geoms]
    cums = [cumulative(c) for c in coords]
    vcoords = shapely.get_coordinates(geoms)
    vowner = np.repeat(np.arange(len(lines)), [len(c) for c in coords])
    # Split where another line's vertex lies on this one, or this line's vertex lies on another (D4).
    touches = [foreign_positions(i, vcoords, vowner, geoms, coords, cums)
               | {cums[i][k] for k, c in enumerate(coords[i]) if any(j != i for j in tree.query(Point(c), predicate="dwithin", distance=MERGE))}
               for i in range(len(lines))]

    found = defaultdict(list)
    for p in points:
        i, _ = nearest(p.geom, geoms, tree)
        found[i].append((min(max(geoms[i].project(p.geom), 0.0), cums[i][-1]), p))
    snapped = [snap(found[i], sorted({*cums[i], *touches[i]})) for i in range(len(lines))]

    ends, pieces, attach_at = {}, [], {}
    mark = lambda c, traced: ends.__setitem__(c, ends.get(c, False) or traced)
    for i in range(len(lines)):
        for s, p in snapped[i]:
            c, traced = at(coords[i], cums[i], s)
            mark(c, traced)
            attach_at[key_of(p)] = c, i
    # An attach position on an overlapping or crossing line splits that line too, so both share the node.
    acoords = np.array([c for c, _ in attach_at.values()]).reshape(-1, 2)
    aowner = [i for _, i in attach_at.values()]
    for i, line in enumerate(lines):
        cuts = sorted({0.0, cums[i][-1], *touches[i], *(s for s, _ in snapped[i]), *foreign_positions(i, acoords, aowner, geoms, coords, cums)})
        for s0, s1 in pairwise(cuts):
            (c0, t0), (c1, t1) = at(coords[i], cums[i], s0), at(coords[i], cums[i], s1)
            mark(c0, t0)
            mark(c1, t1)
            pieces.append((line, c0, c1, [tuple(c) for c, s in zip(coords[i], cums[i]) if s0 < s < s1]))

    node_of, problems = cluster(ends, ff)
    nodes = {}
    node = lambda pos, kind="junction", layer="hallways", key="", ref_id=None: {
        "kind": kind, "floor_id": floor["floor_id"], "level": floor["level"], "x": pos[0], "y": pos[1],
        "ref_id": ref_id, "file": ff.name, "layer": layer, "key": key}
    corridor = lambda c: nodes.setdefault(node_of[c], node(node_of[c]))
    edges = [
        edge(corridor(c0), corridor(c1), line.attrs["kind"], interior=interior, access=line.attrs["access"],
             step_free=int(line.attrs["step_free"] == "yes"), min_clear_width_m=line.attrs.get("min_clear_width_m"),
             width_m=line.attrs.get("width_m") or DEFAULT_WIDTH, name=line.attrs.get("name"), source=line)
        for line, c0, c1, interior in pieces if node_of[c0] != node_of[c1]
    ]
    incident = defaultdict(list)
    for e in edges:
        incident[id(e["a"])].append(e)
        incident[id(e["b"])].append(e)
    width_at = lambda n: min((e["width_m"] for e in incident[id(n)] if e["kind"] in CORRIDOR_KINDS), default=DEFAULT_WIDTH)

    features, rooms, entrances = {}, [], []
    for p in points:
        c, i = attach_at[key_of(p)]
        attach = corridor(c)
        attach["kind"] = "attach"
        a, layer = p.attrs, p.layer
        room_id = f"{a['building']}-{a['room_number']}" if layer == "rooms" else None
        fnode = node((attach["x"], attach["y"]), FEATURE_KIND[layer], layer, a[TRACED_KEY[layer]], room_id or a[TRACED_KEY[layer]])
        features[key_of(p)] = fnode
        width = width_at(attach)
        match layer:
            case "rooms":
                # A room on (or at a junction with) any non-public corridor is private.
                access = stricter(*(e["access"] for e in incident[id(attach)]), lines[i].attrs["access"])
                access = "public" if access == "public" else "private"
                fnode["target"] = access == "public"
                edges.append(edge(attach, fnode, "spur", width_m=width))
                rooms.append({"room_id": room_id, "building_id": a["building"], "floor_id": floor["floor_id"], "room_number": a["room_number"],
                              "node": fnode, "space_type": "other", "access": access, "display_name": a.get("display_name"),
                              "suite_parent": None, "aliases": a.get("aliases")})
                rooms += [rooms[-1] | {"room_id": f"{a['building']}-{m}", "room_number": m, "display_name": None, "suite_parent": room_id, "aliases": None}
                          for m in suite_members(a)]
            case "connectors":
                fnode["target"] = a["access"] == "public"
                edges.append(edge(attach, fnode, "transition", transition_type="connector", ref_id=a["connector_id"], access=a["access"],
                                  step_free=int(a["step_free"] == "yes"), width_m=width, name=a.get("name")))
            case "entrances":
                fnode["target"] = True
                edges.append(edge(attach, fnode, "transition", transition_type="entrance", ref_id=a["entrance_id"],
                                  step_free=int(a["step_free"] == "yes"), width_m=width, name=a.get("name"), exit_only=int(a.get("exit_only") == "yes")))
                lon, lat = TO_WGS84.transform(fnode["x"], fnode["y"])
                entrances.append({"entrance_id": a["entrance_id"], "node": fnode, "entrance_class": "main", "step_free": int(a["step_free"] == "yes"),
                                  "entry": "open", "lat": lat, "lon": lon, "name": a.get("name")})
            case "vertical":
                edges.append(edge(attach, fnode, "transition", transition_type=a["kind"], ref_id=a["vlink_id"], access=a["access"],
                                  step_free=int(a["kind"] == "elevator"), width_m=width, name=a.get("name"), exit_only=int(a["no_reentry"] == "yes")))
    return {"nodes": [*nodes.values(), *features.values()], "edges": edges, "features": features, "rooms": rooms, "entrances": entrances, "problems": problems}


def doorways(pairs, features, edges) -> tuple[list[dict], list[dict], list[Problem]]:
    transition = {id(e["b"]): e for e in edges if e["transition_type"] == "connector"}
    crossings, rows, problems = [], [], []
    for pr in pairs:
        a, b = pr["a"], pr["b"]
        na, nb = features[key_of(a)], features[key_of(b)]
        if (gap := math.dist((na["x"], na["y"]), (nb["x"], nb["y"]))) > DOORWAY_GAP:
            problems += [Problem(p.file, p.layer, p.fid, "R11", f"{pr['connector_id']} connector nodes are {gap:.2f} m apart after snapping; over {DOORWAY_GAP:g} m") for p in (a, b)]
        fields = {"access": stricter(a.attrs["access"], b.attrs["access"]),
                  "step_free": int(a.attrs["step_free"] == b.attrs["step_free"] == "yes"),
                  "name": a.attrs.get("name") or b.attrs.get("name")}
        crossings.append(edge(na, nb, "connector", ref_id=pr["connector_id"], width_m=min(transition[id(na)]["width_m"], transition[id(nb)]["width_m"]), **fields))
        rows.append({"connector_id": pr["connector_id"], "join_type": "doorway", "node_a": na, "node_b": nb, "floor_a": pr["floor_a"],
                     "floor_b": pr["floor_b"], "level": pr["level"], "entry": "open"} | fields)
    return crossings, rows, problems


def verticals(src: Source, floors, features) -> tuple[list[dict], list[dict], list[dict]]:
    """Stairs and ramps join consecutive landings; elevators join every pair of served floors."""
    by_id = defaultdict(list)
    for ff in src.files:
        for f in ff.layers["vertical"]:
            by_id[f.attrs["vlink_id"]].append((floors[ff.floor]["level"], features[key_of(f)], f))
    edges, links, landings = [], [], []
    for vid, ls in sorted(by_id.items()):
        ls.sort(key=lambda t: t[0])
        kind, building = ls[0][2].attrs["kind"], ls[0][2].attrs["building"]
        joined = combinations(ls, 2) if kind == "elevator" else pairwise(ls)
        edges += [edge(na, nb, kind, ref_id=vid, access=stricter(fa.attrs["access"], fb.attrs["access"]), step_free=int(kind == "elevator"),
                       name=fa.attrs.get("name") or fb.attrs.get("name")) for (_, na, fa), (_, nb, fb) in joined]
        links.append({"vlink_id": vid, "kind": kind, "building_id": building, "access": stricter(*(f.attrs["access"] for *_, f in ls)),
                      "name": next((f.attrs["name"] for *_, f in ls if f.attrs.get("name")), None)})
        landings += [{"vlink_id": vid, "node": n, "level": level} for level, n, _ in ls]
    return edges, links, landings


def bearing(segments) -> float | None:
    for (x0, y0), (x1, y1) in segments:
        if (x0, y0) != (x1, y1):
            b = math.degrees(math.atan2(x1 - x0, y1 - y0)) % 360.0
            return 0.0 if b >= 360.0 else b
    return None


def finish_edge(e) -> dict:
    """Orient (D8), then derive shape, length and bearings from the final rounded node coordinates."""
    a, b, interior = e["a"], e["b"], e["interior"]
    if e["kind"] not in ("spur", "transition") and a["node_id"] > b["node_id"]:
        a, b, interior = b, a, interior[::-1]
    pts = [(a["x"], a["y"]), *((round(x, 3), round(y, 3)) for x, y in interior), (b["x"], b["y"])]
    segments = list(pairwise(pts))
    length = sum(math.dist(p, q) for p, q in segments)
    flat = e["kind"] not in VERTICAL_KINDS and length >= MERGE
    return e | {"from_node": a["node_id"], "to_node": b["node_id"], "length_m": length,
                "shape": ";".join(f"{x:.3f} {y:.3f}" for x, y in pts),
                "start_bearing_deg": bearing(segments) if flat else None,
                "end_bearing_deg": bearing(reversed(segments)) if flat else None}


def number(nodes, edges) -> tuple[list[dict], list[Problem]]:
    node_key = lambda n: (n["file"], n["layer"], n["x"], n["y"], n["kind"], n["key"])
    nodes.sort(key=node_key)
    problems = [Problem(n["file"], n["layer"], None, "R14", f"two {n['kind']} nodes tie at {n['x']:.3f} {n['y']:.3f} {n['key']!r}")
                for n, m in pairwise(nodes) if node_key(n) == node_key(m)]
    for i, n in enumerate(nodes, 1):
        n["node_id"] = i
    done = [finish_edge(e) for e in edges]
    edge_key = lambda e: (min(e["from_node"], e["to_node"]), max(e["from_node"], e["to_node"]), e["kind"], hashlib.sha256(e["shape"].encode()).hexdigest())
    done.sort(key=edge_key)
    problems += [Problem(e["source"].file, e["source"].layer, e["source"].fid, "R14", f"traced twice (with fid {f['source'].fid}): {e['shape'][:80]}")
                 for e, f in pairwise(done) if edge_key(e) == edge_key(f) and e["source"] and f["source"]]
    for i, e in enumerate(done, 1):
        e["edge_id"] = i
    return done, problems


def connectivity(nodes, edges) -> list[Problem]:
    """R18: every public room, public connector and entrance node must share one component over public edges."""
    parent = list(range(len(nodes) + 1))

    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    for e in edges:
        if e["access"] == "public":
            parent[find(e["from_node"])] = find(e["to_node"])
    comps = defaultdict(list)
    for n in nodes:
        comps[find(n["node_id"])].append(n)
    targeted = sorted((c for c in comps.values() if any(n.get("target") for n in c)),
                      key=lambda c: (-sum(bool(n.get("target")) for n in c), c[0]["node_id"]))
    if len(targeted) < 2:
        return []
    main = targeted[0]
    problems = []
    for c in targeted[1:]:
        gaps = [(shapely.MultiPoint([(n["x"], n["y"]) for n in c if n["floor_id"] == fl]).distance(
                     shapely.MultiPoint([(n["x"], n["y"]) for n in main if n["floor_id"] == fl])), fl)
                for fl in {n["floor_id"] for n in c} & {n["floor_id"] for n in main}]
        gap = f"closest gap {min(gaps)[0]:.2f} m on {min(gaps)[1]}" if gaps else "no shared floor"
        cut = ", ".join(n["ref_id"] for n in c if n.get("target"))
        problems.append(Problem(c[0]["file"], "", None, "R18", f"cut off from the main network: {cut}; {gap}"))
    return problems


def derive(src: Source, floors: dict, pairs: list[dict]) -> tuple[dict[str, list[dict]], list[Problem]]:
    paired = {key_of(p) for pr in pairs for p in (pr["a"], pr["b"])}
    nodes, edges, features, rooms, entrances, problems = [], [], {}, [], [], []
    for ff in src.files:
        points = sorted(
            (f for layer in POINT_LAYERS for f in ff.layers[layer] if layer != "connectors" or key_of(f) in paired),
            key=lambda f: (f.layer, f.attrs[TRACED_KEY[f.layer]], f.geom.x, f.geom.y))
        g = floor_graph(ff, floors[ff.floor], points)
        nodes += g["nodes"]
        edges += g["edges"]
        features |= g["features"]
        rooms += g["rooms"]
        entrances += g["entrances"]
        problems += g["problems"]
    crossings, connectors, p = doorways(pairs, features, edges)
    vertical_edges, links, landings = verticals(src, floors, features)
    edges, q = number(nodes, edges + crossings + vertical_edges)
    problems += p + q + connectivity(nodes, edges)
    resolve = lambda rows: [r | {"node_id": r["node"]["node_id"]} for r in rows]
    return {
        "nodes": nodes,
        "edges": edges,
        "rooms": resolve(rooms),
        "connectors": [r | {"node_a": r["node_a"]["node_id"], "node_b": r["node_b"]["node_id"]} for r in connectors],
        "vertical_links": links,
        "vertical_landings": resolve(landings),
        "entrances": resolve(entrances),
    }, problems

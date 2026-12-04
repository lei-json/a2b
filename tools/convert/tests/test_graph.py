"""VCN-3: attach, split, cluster, feature nodes, crossings, verticals, orientation, stable IDs and rejections."""
import math

import pytest
from fixtures.make_fixtures import ORIGIN, build, clean, conn, derive, entrance, hall, outdoor, package, room, rules, vert, write_root
from pyproj import Transformer

from a2b_convert.checksum import checksum

X, Y = ORIGIN


def built(tmp_path, world, **kw):
    report = build(tmp_path, world, **kw)
    assert report.problems == [], report.problems
    return package(tmp_path)


def node_at(con, x, y, floor="DOW-2", kind=None):
    rows = con.execute("SELECT * FROM nodes WHERE x = ? AND y = ? AND floor_id = ? AND (? IS NULL OR kind = ?)",
                       (round(X + x, 3), round(Y + y, 3), floor, kind, kind)).fetchall()
    assert len(rows) == 1, rows
    return rows[0]


def degree(con, node_id, *, traced=True):
    sql = "SELECT count(*) FROM edges WHERE ? IN (from_node, to_node)" + (" AND kind NOT IN ('spur', 'transition')" if traced else "")
    return con.execute(sql, (node_id,)).fetchone()[0]


# --- rejections -------------------------------------------------------------------------------------------------

def test_doorway_gap_over_one_metre_rejects(tmp_path):
    world = clean()
    world["GGBL_1"] = [hall((22.5, 0), (40, 0)), room(30, 0, "1571"), conn(22.5, 0, "DOW2-GGBL1")]
    report = build(tmp_path, world)
    assert report.stage == "VCN-3" and rules(report) == {"R11"}


def test_line_traced_twice_rejects(tmp_path):
    world = clean()
    world["DOW_2"].append(hall((10, 0), (10, 10)))
    report = build(tmp_path, world)
    assert rules(report) == {"R14"} and {p.fid for p in report.problems} <= {2, 3}


def test_cluster_chaining_rejects(tmp_path):
    world = clean()
    world["DOW_2"] += [hall((30, 10 + 0.009 * k), (35, 12 + k)) for k in range(5)]
    report = build(tmp_path, world)
    assert rules(report) == {"R16"}


def test_disconnected_rooms_reject(tmp_path):
    world = clean()
    world["DOW_2"][1] = hall((10, 0.6), (10, 10))     # misses its junction by 0.6 m: no snap warning, room 2160 cut off
    report = build(tmp_path, world)
    assert rules(report) == {"R18"} and "DOW-2160" in report.problems[0].message


# --- import once, bends, barriers -----------------------------------------------------------------------------

def test_every_feature_imported_once(tmp_path):
    world = clean()
    world["DOW_2"] += [room(12, 0, "2170"), room(15, 0, "2180", suite_members="2180A"), hall((0, 0), (0, 8), (6, 8))]
    tables = derive(write_root(tmp_path, world))
    lengths = {}
    for e in tables["edges"]:
        if e["source_line"]:
            key = (e["source_line"].file, e["source_line"].fid)
            lengths[key] = lengths.get(key, 0) + e["length_m"]
    for stem, features in world.items():
        hallways = [f for f in features if f[0] == "hallways"]
        for fid, (_, wkt, _) in enumerate(hallways, 1):
            pts = [tuple(map(float, p.split())) for p in wkt[wkt.index("(") + 1:-1].split(", ")]
            assert lengths[(f"{stem}.gpkg", fid)] == pytest.approx(sum(math.dist(a, b) for a, b in zip(pts, pts[1:])), abs=0.01)
    refs = [n["ref_id"] for n in tables["nodes"] if n["kind"] not in ("junction", "attach")]
    assert sorted(refs) == sorted(["DOW-2150", "DOW-2160", "DOW-2170", "DOW-2180", "GGBL-1571", "DOW2-GGBL1", "DOW2-GGBL1", "GGBL-E-MAIN"])


def test_bend_stays_a_shape_point(tmp_path):
    con = built(tmp_path, {"DOW_2": [hall((0, 0), (10, 0), (10, 10))]})
    (e,) = con.execute("SELECT * FROM edges").fetchall()
    assert len(e["shape"].split(";")) == 3
    assert (e["start_bearing_deg"], e["end_bearing_deg"]) == (90.0, 0.0)


def test_local_barrier_marks_only_its_stretch(tmp_path):
    world = {"DOW_2": [hall((0, 0), (10, 0)), hall((10, 0), (10.5, 0), step_free="no"), hall((10.5, 0), (20, 0)),
                       room(2, 0, "2101"), room(18, 0, "2102")]}
    con = built(tmp_path, world)
    blocked = con.execute("SELECT length_m FROM edges WHERE step_free = 0").fetchall()
    assert [r[0] for r in blocked] == [pytest.approx(0.5)]
    assert con.execute("SELECT count(*) FROM edges WHERE kind = 'corridor'").fetchone()[0] == 5


# --- nodes ------------------------------------------------------------------------------------------------------

def test_node_kinds(tmp_path):
    world = {"DOW_2": [hall((0, 0), (10, 0)), hall((10, 0), (20, 0)), hall((10, 0), (10, 10)), room(5, 0, "2101")]}
    con = built(tmp_path, world)
    junction = node_at(con, 10, 0)
    assert (junction["kind"], degree(con, junction["node_id"])) == ("junction", 3)
    end = node_at(con, 20, 0)
    assert (end["kind"], degree(con, end["node_id"])) == ("junction", 1)
    assert node_at(con, 5, 0, kind="attach")["ref_id"] is None


def test_feature_nodes(tmp_path):
    world = clean()
    world["GGBL_1"].append(entrance(20.7, 0, "GGBL-E-DOOR"))
    con = built(tmp_path, world)
    spur = con.execute("SELECT a.kind ak, b.kind bk, b.ref_id FROM edges e JOIN nodes a ON a.node_id = from_node JOIN nodes b ON b.node_id = to_node "
                       "WHERE e.kind = 'spur' AND b.ref_id = 'DOW-2150'").fetchone()
    assert tuple(spur) == ("attach", "room", "DOW-2150")
    shared = node_at(con, 20.5, 0, floor="GGBL-1", kind="attach")
    fed = con.execute("SELECT b.kind, e.transition_type FROM edges e JOIN nodes b ON b.node_id = to_node WHERE from_node = ? AND e.kind = 'transition'",
                      (shared["node_id"],)).fetchall()
    assert sorted(map(tuple, fed)) == [("connector", "connector"), ("entrance", "entrance")]


def test_cluster_boundary_merges_across_a_millimetre(tmp_path):
    con = built(tmp_path, {"DOW_2": [hall((5, 5), (10.9998, 5)), hall((11.0002, 5), (15, 5))]})
    n = node_at(con, 11, 5)
    assert degree(con, n["node_id"]) == 2


@pytest.mark.parametrize("x, attach_x", [(10.4, 10.0), (10.6, 10.6)])
def test_attach_reuses_a_vertex_within_half_a_metre(tmp_path, x, attach_x):
    con = built(tmp_path, {"DOW_2": [hall((0, 0), (10, 0), (20, 0)), room(x, 0, "2101")]})
    attach = con.execute("SELECT a.x FROM edges e JOIN nodes a ON a.node_id = from_node WHERE e.kind = 'spur'").fetchone()[0]
    assert attach == round(X + attach_x, 3)


def test_facing_rooms_share_an_attach_node(tmp_path):
    con = built(tmp_path, {"DOW_2": [hall((0, 0), (10, 0)), room(5, 0.3, "2101"), room(5.04, -0.3, "2102")]})
    froms = con.execute("SELECT DISTINCT from_node FROM edges WHERE kind = 'spur'").fetchall()
    assert len(froms) == 1 and con.execute("SELECT count(*) FROM nodes WHERE kind = 'room'").fetchone()[0] == 2


def test_second_door_is_a_second_room_node_on_one_room_row(tmp_path):
    world = clean()
    world["DOW_2"].append(room(10, 8, "2150"))
    con = built(tmp_path, world)
    doors = con.execute("SELECT node_id FROM nodes WHERE kind = 'room' AND ref_id = 'DOW-2150' ORDER BY x").fetchall()
    rows = con.execute("SELECT node_id FROM rooms WHERE room_id = 'DOW-2150'").fetchall()
    assert len(doors) == 2 and rows == [doors[0]]


def test_one_public_door_makes_the_room_public(tmp_path):
    world = {"DOW_2": [hall((0, 0), (10, 0)), hall((10, 0), (20, 0), access="private"), room(5, 0, "2101"), room(15, 0, "2101")]}
    con = built(tmp_path, world)
    assert con.execute("SELECT access FROM rooms WHERE room_id = 'DOW-2101'").fetchone()[0] == "public"


def test_same_coordinates_on_two_floors_stay_separate(tmp_path):
    world = clean()
    world["DOW_2"].append(hall((50, 50), (60, 50)))
    world["GGBL_1"].append(hall((50, 50), (60, 50)))
    con = built(tmp_path, world)
    assert tuple(con.execute("SELECT count(DISTINCT floor_id), count(*) FROM nodes WHERE x = ? AND y = ?", (X + 50, Y + 50)).fetchone()) == (2, 2)


# --- rooms ------------------------------------------------------------------------------------------------------

def test_suite_members_share_the_parent_node(tmp_path):
    world = clean()
    world["DOW_2"][2] = room(5, 0, "2150", suite_members="2149; 2150A;")
    con = built(tmp_path, world)
    rows = con.execute("SELECT room_id, node_id, suite_parent, display_name FROM rooms WHERE room_number LIKE '2149%' OR room_number LIKE '2150%' ORDER BY room_id").fetchall()
    assert [tuple(r)[0] for r in rows] == ["DOW-2149", "DOW-2150", "DOW-2150A"]
    assert len({r["node_id"] for r in rows}) == 1
    assert [r["suite_parent"] for r in rows] == ["DOW-2150", None, "DOW-2150"]


@pytest.mark.parametrize("private_stub_x, expected", [(None, "public"), (5, "public"), (10, "private")])
def test_room_at_a_private_junction_is_private(tmp_path, private_stub_x, expected):
    """Room 2101 sits on the junction at x = 10; a private stub meeting it there makes the room private."""
    world = {"DOW_2": [hall((0, 0), (5, 0), (10, 0), (20, 0)), room(10, 0, "2101"), room(15, 0, "2102")]}
    if private_stub_x is not None:
        world["DOW_2"].append(hall((private_stub_x, 0), (private_stub_x, -5), access="private"))
    con = built(tmp_path, world)
    assert dict(con.execute("SELECT room_id, access FROM rooms").fetchall()) == {"DOW-2101": expected, "DOW-2102": "public"}


def test_room_on_private_corridor_is_private(tmp_path):
    world = {"DOW_2": [hall((0, 0), (10, 0)), hall((10, 0), (10, 5), access="private"), room(10, 3, "2101"), room(5, 0, "2102")]}
    con = built(tmp_path, world)
    assert dict(con.execute("SELECT room_id, access FROM rooms").fetchall()) == {"DOW-2101": "private", "DOW-2102": "public"}


# --- crossings ----------------------------------------------------------------------------------------------------

def test_doorway_join(tmp_path):
    world = clean()
    world["GGBL_1"][0] = hall((20.6, 0), (30, 0), (40, 0))
    world["GGBL_1"][2] = conn(20.6, 0, "DOW2-GGBL1")
    con = built(tmp_path, world)
    (c,) = con.execute("SELECT * FROM edges WHERE kind = 'connector'").fetchall()
    assert c["length_m"] == pytest.approx(0.6) and c["ref_id"] == "DOW2-GGBL1"
    ends = con.execute("SELECT a.kind, b.kind FROM edges e JOIN nodes a ON a.node_id = from_node JOIN nodes b ON b.node_id = to_node "
                       "WHERE e.transition_type = 'connector'").fetchall()
    assert sorted(map(tuple, ends)) == [("attach", "connector")] * 2
    assert {c["from_node"], c["to_node"]} == {r[0] for r in con.execute("SELECT node_id FROM nodes WHERE kind = 'connector'")}


def side_wall(centreline: bool, **dow_conn):
    """Corridors 2.5 m apart either side of a side-wall doorway at x = 15, with or without stubs to the threshold."""
    dow = [hall((0, 0), (15, 0), (30, 0)), room(5, 0, "2101")]
    ggbl = [hall((0, 2.5), (15, 2.5), (30, 2.5)), room(5, 2.5, "1101")]
    if centreline:
        return {"DOW_2": dow + [conn(15, 0, "DOW2-GGBL1")], "GGBL_1": ggbl + [conn(15, 2.5, "DOW2-GGBL1")]}
    return {"DOW_2": dow + [hall((15, 0), (15, 1.05), min_clear_width_m=0.85), conn(15, 1.05, "DOW2-GGBL1", **dow_conn)],
            "GGBL_1": ggbl + [hall((15, 2.5), (15, 1.45)), conn(15, 1.45, "DOW2-GGBL1")]}


def test_side_wall_doorway_needs_stubs(tmp_path):
    assert build(tmp_path / "stubs", side_wall(False)).problems == []
    assert rules(build(tmp_path / "centre", side_wall(True))) == {"R11"}


def test_crossing_fields(tmp_path):
    con = built(tmp_path, side_wall(False, step_free="no"))
    crossing = con.execute("SELECT * FROM edges WHERE kind = 'connector' OR transition_type = 'connector'").fetchall()
    assert [r["min_clear_width_m"] for r in crossing] == [None] * 3
    assert {r["kind"]: r["step_free"] for r in crossing if r["kind"] == "connector"} == {"connector": 0}
    stub = con.execute("SELECT min_clear_width_m FROM edges WHERE min_clear_width_m IS NOT NULL").fetchall()
    assert [r[0] for r in stub] == [0.85]


def test_lobby_paths_around_a_column_pass(tmp_path):
    world = {"DOW_2": [hall((0, 0), (1, 1), (2, 0), kind="lobby"), hall((0, 0), (1, -1), (2, 0), kind="lobby")]}
    con = built(tmp_path, world)
    assert con.execute("SELECT count(*) FROM edges WHERE kind = 'lobby'").fetchone()[0] == 2


# --- vertical (synthetic) ---------------------------------------------------------------------------------------

def test_synthetic_vertical(tmp_path):
    world = {f"DOW_{k}": [hall((0, 0), (10, 0)), vert(10, 0, "DOW-STAIR-1", "stair", no_reentry="yes" if k == 2 else "no"),
                          vert(0, 0, "DOW-ELEV-1", "elevator")] for k in (1, 2, 3)}
    con = built(tmp_path, world, levels={"DOW_1": 1, "DOW_2": 2, "DOW_3": 3})
    counts = dict(con.execute("SELECT kind, count(*) FROM edges WHERE kind IN ('stair', 'elevator') GROUP BY kind").fetchall())
    assert counts == {"stair": 2, "elevator": 3}
    landings = con.execute("SELECT a.kind ak, b.kind bk, e.exit_only, b.floor_id, b.ref_id FROM edges e JOIN nodes a ON a.node_id = from_node "
                           "JOIN nodes b ON b.node_id = to_node WHERE e.kind = 'transition'").fetchall()
    assert len(landings) == 6 and {(r["ak"], r["bk"]) for r in landings} == {("attach", "vertical")}
    assert {(r["floor_id"], r["ref_id"]) for r in landings if r["exit_only"]} == {("DOW-2", "DOW-STAIR-1")}
    assert con.execute("SELECT count(*) FROM vertical_landings").fetchone()[0] == 6
    assert con.execute("SELECT count(*) FROM edges WHERE kind IN ('stair', 'elevator') AND start_bearing_deg IS NOT NULL").fetchone()[0] == 0


# --- orientation, bearings, stable IDs, coordinates -------------------------------------------------------------

def test_orientation(tmp_path):
    con = built(tmp_path, clean())
    for e in con.execute("SELECT e.*, a.x ax, a.y ay, a.kind ak FROM edges e JOIN nodes a ON a.node_id = from_node"):
        assert e["shape"].startswith(f"{e['ax']:.3f} {e['ay']:.3f};")
        assert e["ak"] == "attach" if e["kind"] in ("spur", "transition") else e["from_node"] < e["to_node"]


def test_bearings(tmp_path):
    world = {"DOW_2": [hall((0, 0), (10, 0)), hall((0, 20), (0, 30)), hall((40, 0), (39, -1), (45, -1)), room(5, 0, "2101")]}
    con = built(tmp_path, world)
    starts = {round(r[0], 6) for r in con.execute("SELECT start_bearing_deg FROM edges WHERE kind = 'corridor'")}
    assert {90.0, 0.0, 225.0} <= starts
    assert con.execute("SELECT count(*) FROM edges WHERE kind = 'spur' AND start_bearing_deg IS NULL AND end_bearing_deg IS NULL").fetchone()[0] == 1


def test_stable_ids_ignore_file_order_and_fids(tmp_path):
    built(tmp_path / "a", clean())
    reordered = {stem: features[::-1] for stem, features in reversed(clean().items())}
    built(tmp_path / "b", reordered)
    assert checksum(tmp_path / "a/build/a2b_map.sqlite") == checksum(tmp_path / "b/build/a2b_map.sqlite")


def test_utm_conversion():
    lon, lat = Transformer.from_crs("EPSG:32617", "EPSG:4326", always_xy=True).transform(500000, 0)
    assert (lat, lon) == (0.0, -81.0)


def test_entrances_land_on_north_campus(tmp_path):
    con = built(tmp_path, clean())
    lat, lon, cls, entry = con.execute("SELECT lat, lon, entrance_class, entry FROM entrances").fetchone()
    assert 42 < lat < 43 and -84 < lon < -83 and (cls, entry) == ("main", "open")


@pytest.mark.parametrize("exit_only, expected", [("yes", 1), (None, 0)])
def test_entrance_exit_only_defaults_to_no(tmp_path, exit_only, expected):
    world = clean()
    world["GGBL_1"][-1] = entrance(40, 0, "GGBL-E-MAIN", exit_only=exit_only)
    con = built(tmp_path, world)
    assert con.execute("SELECT exit_only FROM edges WHERE transition_type = 'entrance'").fetchone()[0] == expected


def test_covered_is_carried_from_the_line(tmp_path):
    """Only outdoor lines trace `covered`; an indoor line leaves it empty and its edges are covered."""
    con = built(tmp_path, outdoor())
    assert {r[0]: (r[1], r[2]) for r in con.execute("SELECT kind, min(covered), max(covered) FROM edges GROUP BY kind")} == {
        "outdoor": (0, 1), "entrance_link": (0, 0), "corridor": (1, 1), "spur": (1, 1), "transition": (1, 1), "connector": (1, 1)}


def test_loop_touching_the_network_at_one_vertex_survives(tmp_path):
    """A closed loop whose only cut is its start would collapse into one node; it must stay as edges."""
    world = clean()
    loop = ((10, 10), (14, 10), (14, 14), (10, 14), (10, 10))
    world["DOW_2"].append(hall(*loop))
    tables = derive(write_root(tmp_path, world))
    loop_edges = [e for e in tables["edges"] if e["source_line"] and e["source_line"].fid == 3]
    assert len(loop_edges) == 2 and sum(e["length_m"] for e in loop_edges) == pytest.approx(16.0)


@pytest.mark.parametrize("no_reentry, rejected", [("yes", True), ("no", False)])
def test_floor_behind_a_no_reentry_stair_is_one_way(tmp_path, no_reentry, rejected):
    """DOW 3 is joined only by a stair whose DOW 3 landing locks from the stair side, so nobody can route into it."""
    world = {"DOW_2": [hall((0, 0), (10, 0)), room(5, 0, "2101"), vert(10, 0, "DOW-STAIR-1", "stair")],
             "DOW_3": [hall((0, 0), (10, 0)), room(5, 0, "3101"), vert(10, 0, "DOW-STAIR-1", "stair", no_reentry=no_reentry)]}
    report = build(tmp_path, world, levels={"DOW_2": 2, "DOW_3": 3})
    if rejected:
        assert rules(report) == {"R18"} and "one direction" in report.problems[0].message
        assert "DOW-3101" in report.problems[0].message
    else:
        assert report.problems == []


def test_line_ending_on_its_own_middle_joins_itself(tmp_path):
    """A lollipop: the stem's end at (10, 15) lies on the stem, so it must be a three-way junction, not a dead end."""
    world = clean()
    world["DOW_2"].append(hall((10, 10), (10, 20), (14, 20), (14, 15), (10, 15)))
    con = built(tmp_path, world)
    assert degree(con, node_at(con, 10, 15)["node_id"]) == 3


def test_crossing_without_vertices_is_joined(tmp_path):
    world = clean()
    world["DOW_2"].append(hall((15, -3), (15, 3)))
    report = build(tmp_path, world)
    assert report.problems == [] and [w.rule for w in report.warnings] == ["W-cross"]
    assert degree(package(tmp_path), node_at(package(tmp_path), 15, 0)["node_id"]) == 4


def test_cut_off_gap_is_measured_to_the_corridor(tmp_path):
    """The cut-off corridor ends 0.6 m from the main corridor's line, 4 m from its nearest node."""
    world = {"DOW_2": [hall((0, 0), (20, 0)), room(2, 0, "2101"), hall((14, 0.6), (14, 10)), room(14, 5, "2102")]}
    report = build(tmp_path, world)
    assert rules(report) == {"R18"} and "closest gap 0.60 m" in report.problems[0].message

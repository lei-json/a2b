"""CX-1: the outdoor network. One broken fixture per outdoor rule, then the graph, R18 and package behaviour."""
import re

import pytest
import shapely
from fixtures.make_fixtures import BUILDINGS, ISLAND, ORIGIN, build, entrance, footprint, hall, outdoor, package, path, pin, rules, write_root

from a2b_convert import run
from a2b_convert.checksum import checksum
from a2b_convert.graph import Piece, traced_edge
from a2b_convert.load import Feature

X, Y = ORIGIN
# Positions in outdoor()["OUTDOOR"]; a hallway's fid is its position minus 1 (the two footprints come first).
GGBL_FOOTPRINT, SIDEWALK, MAIN_2, EXIT_LINE, OVER = 1, 2, 7, 12, 13
DOOR_LINES = (5, 6, 7, 12)
SIDEWALK_PTS = ((-20, -8), (10, -8), (30, -8), (50, -8), (60, -8))


def with_(*features):
    world = outdoor()
    world["OUTDOOR"] += features
    return world


def replace(i, feature):
    world = outdoor()
    world["OUTDOOR"][i] = feature
    return world


def without(i):
    world = outdoor()
    del world["OUTDOOR"][i]
    return world


def in_floor(stem, feature):
    world = outdoor()
    world[stem].append(feature)
    return world


def warning_rules(report) -> set[str]:
    return {w.rule for w in report.warnings}


GGBL_OUTLINE = ((20.25, -5), (40, -5), (40, 5), (20.25, 5))
OUT = "OUTDOOR.gpkg"
BROKEN = {
    "R17 OUTDOOR without OUT": (replace(SIDEWALK, path(*SIDEWALK_PTS, floor_label="2")), (OUT, "hallways", 1)),
    "R17 outdoor line in a floor file": (in_floor("DOW_2", hall((-5, 0), (-5, -3), kind="outdoor", covered="no")), ("DOW_2.gpkg", "hallways", 2)),
    "R17 corridor in OUTDOOR.gpkg": (replace(OVER, path((10, -8), (10, -35), kind="corridor")), (OUT, "hallways", 12)),
    "R17 entrance_link traced by hand": (replace(MAIN_2, path((40, 0), (42, 2), kind="entrance_link")), (OUT, "hallways", 6)),
    "R1 empty covered": (replace(SIDEWALK, path(*SIDEWALK_PTS, covered=None)), (OUT, "hallways", 1)),
    "R1 empty building_code": (with_(footprint(None, (100, 100), (110, 100), (110, 110))), (OUT, "footprints", 3)),
    "R20 line ending 2 cm from a door": (replace(MAIN_2, path((40, 0.02), (42, 2))), (OUT, "hallways", 6)),
    "R21 sidewalk through a door": (with_(path((40, -3), (40, 0), (40, 3))), (OUT, "hallways", 16)),
    "R22 entrance with no line": (without(EXIT_LINE), ("GGBL_1.gpkg", "entrances", 2)),
    "R23 no footprint": (without(GGBL_FOOTPRINT), (OUT, "footprints", None)),
    "R23 two footprints": (with_(footprint("GGBL", *GGBL_OUTLINE)), (OUT, "footprints", None)),
    "R23 footprint with a hole": (replace(GGBL_FOOTPRINT, footprint("GGBL", *GGBL_OUTLINE, holes=[((25, -2), (27, -2), (27, 2), (25, 2))])),
                                  (OUT, "footprints", 2)),
    "R23 entrance 3.1 m from its outline": (replace(GGBL_FOOTPRINT, footprint("GGBL", (20.25, -5), (36.9, -5), (36.9, 5), (20.25, 5))),
                                            ("GGBL_1.gpkg", "entrances", 1)),
}


@pytest.mark.parametrize("name", BROKEN)
def test_each_outdoor_rule_rejects_alone(tmp_path, name):
    world, (file, layer, fid) = BROKEN[name]
    report = build(tmp_path, world)
    assert report.stage == "VCN-1"
    assert rules(report) == {name.split()[0]}, report.problems
    assert any((p.file, p.layer, p.fid) == (file, layer, fid) for p in report.problems), report.problems


def test_line_ending_on_entrances_of_two_floors_rejects(tmp_path):
    world = outdoor() | {"GGBL_2": [hall((30, 0), (40, 0)), entrance(40, 0, "GGBL-E-UPPER")]}
    report = build(tmp_path, world, levels={"GGBL_2": 3})
    assert rules(report) == {"R21"} and "GGBL-E-MAIN, GGBL-E-UPPER" in report.problems[0].message


def test_outdoor_world_passes_with_only_the_underpass_warning(tmp_path):
    """OUTDOOR.gpkg needs no floors.csv row, warped floorplan or buildings.csv row (R3, R9, R12)."""
    report = build(tmp_path, outdoor())
    assert (report.problems, report.stage) == ([], "package")
    assert [(w.rule, w.fid) for w in report.warnings] == [("W-cross", 13)]   # the underpass, first by geometry


@pytest.mark.parametrize("damage, rule, message", [
    ("no hallways", "R1", "no outdoor lines"),
    ("no footprints layer", "R1", "required layer is missing"),
    ("unreadable", "R1", "cannot open the file"),
    ("wrong CRS", "R9", "not EPSG:32617"),
])
def test_outdoor_file_problems(tmp_path, damage, rule, message):
    from osgeo import gdal
    world = outdoor()
    if damage == "no hallways":
        world["OUTDOOR"] = world["OUTDOOR"][:2]
    root = write_root(tmp_path, world, epsg={"OUTDOOR": {"footprints": 4326}} if damage == "wrong CRS" else None)
    gpkg = root / "map/gpkg/OUTDOOR.gpkg"
    if damage == "no footprints layer":
        dataset = gdal.OpenEx(str(gpkg), gdal.OF_VECTOR | gdal.OF_UPDATE)
        dataset.DeleteLayer("footprints")
        dataset.Close()
    if damage == "unreadable":
        gpkg.write_bytes(b"not a geopackage")
    report = run(root, build=False)
    assert rules(report) == {rule} and any(p.file == "OUTDOOR.gpkg" and message in p.message for p in report.problems), report.problems


# --- R18 --------------------------------------------------------------------------------------------------------

def test_outdoor_island_rejects(tmp_path):
    report = build(tmp_path, with_(ISLAND))
    assert report.stage == "VCN-3" and rules(report) == {"R18"}
    assert "cut off" in report.problems[0].message and f"outdoor {X + 100:.3f} {Y + 100:.3f}" in report.problems[0].message


def exit_only_doors(world: dict) -> dict:
    world["DOW_2"][3] = entrance(-5, 0, "DOW-E-WEST", exit_only="yes")
    world["GGBL_1"][4] = entrance(40, 0, "GGBL-E-MAIN", exit_only="yes")
    return world


def test_only_exit_only_doors_strand_the_outdoor_network(tmp_path):
    """Indoors alone this passes R18; once outdoor nodes are targets, nobody can walk in from the sidewalk."""
    indoor = {stem: features for stem, features in exit_only_doors(outdoor()).items() if stem != "OUTDOOR"}
    assert build(tmp_path / "indoor", indoor).problems == []
    report = build(tmp_path / "outdoor", exit_only_doors(outdoor()))
    assert rules(report) == {"R18"} and "one direction" in report.problems[0].message
    assert report.problems[0].message.endswith("more")   # at most MAX_NAMED targets are listed


def test_cut_off_entrance_with_outdoor_lines_reports_instead_of_crashing(tmp_path):
    world = with_(path((25, 5), (25, 7)), path((25, 7), (25, 12)))
    world["GGBL_1"] += [hall((25, 2), (25, 5)), entrance(25, 5, "GGBL-E-NORTH")]
    report = build(tmp_path, world)
    assert rules(report) == {"R18"}
    message = report.problems[0].message
    assert "GGBL-E-NORTH" in message and f"outdoor {X + 25:.3f} {Y + 12:.3f}" in message and "closest gap 2.00 m on GGBL-1" in message


# --- graph --------------------------------------------------------------------------------------------------------

def built(tmp_path, world):
    report = build(tmp_path, world)
    assert report.problems == [], report.problems
    return package(tmp_path)


def outdoor_node(con, x, y):
    return con.execute("SELECT * FROM nodes WHERE floor_id IS NULL AND x = ? AND y = ?", (round(X + x, 3), round(Y + y, 3))).fetchall()


def degree(con, node_id):
    return con.execute("SELECT count(*) FROM edges WHERE ? IN (from_node, to_node)", (node_id,)).fetchone()[0]


def test_outdoor_nodes_are_junctions_with_no_floor(tmp_path):
    con = built(tmp_path, outdoor())
    kinds = con.execute("SELECT DISTINCT kind, level FROM nodes WHERE floor_id IS NULL").fetchall()
    assert [tuple(row) for row in kinds] == [("junction", None)]


def test_shared_vertex_joins_a_t_junction(tmp_path):
    con = built(tmp_path, outdoor())
    (node,) = outdoor_node(con, 30, -8)
    assert degree(con, node["node_id"]) == 3


def test_t_junction_without_a_shared_vertex_warns_and_does_not_join(tmp_path):
    root = write_root(tmp_path, with_(path((25, -12), (25, -8))))
    report = run(root, build=False)
    assert report.problems == [] and warning_rules(report) == {"W-cross", "W-unjoined"}
    report = run(root)
    assert rules(report) == {"R18"}   # the T-join's line is an island


def test_underpass_joins_only_its_approaches(tmp_path):
    con = built(tmp_path, outdoor())
    assert outdoor_node(con, 10, -25) == []
    for x in (0, 20):
        (end,) = outdoor_node(con, x, -25)
        assert degree(con, end["node_id"]) == 2


def test_line_ends_merge_into_the_entrance_node(tmp_path):
    con = built(tmp_path, outdoor())
    links = dict(con.execute("SELECT n.ref_id, count(*) FROM edges e JOIN nodes n ON n.node_id IN (e.from_node, e.to_node) "
                             "WHERE e.kind = 'entrance_link' AND n.kind = 'entrance' GROUP BY n.ref_id").fetchall())
    assert links == {"DOW-E-WEST": 1, "GGBL-E-MAIN": 2, "GGBL-E-EXIT": 1}
    assert outdoor_node(con, 40, 0) == [] and outdoor_node(con, -5, 0) == []
    assert con.execute("SELECT count(*) FROM edges WHERE kind = 'entrance_link'").fetchone()[0] == 4


def test_line_drawn_inwards_matches_one_drawn_outwards(tmp_path):
    reversed_lines = outdoor()
    reversed_lines["OUTDOOR"] = [(layer, re.sub(r"\((.*)\)", lambda m: f"({', '.join(m[1].split(', ')[::-1])})", wkt), attrs)
                                 if i in DOOR_LINES else (layer, wkt, attrs)
                                 for i, (layer, wkt, attrs) in enumerate(reversed_lines["OUTDOOR"])]
    built(tmp_path / "a", outdoor())
    built(tmp_path / "b", reversed_lines)
    assert checksum(tmp_path / "a/build/a2b_map.sqlite") == checksum(tmp_path / "b/build/a2b_map.sqlite")


def test_outdoor_covered_defaults_to_uncovered():
    ends = [{"x": 0.0, "y": float(k), "node_id": k} for k in (1, 2)]
    covered = lambda kind: traced_edge(Piece(Feature("F", "hallways", 1, {"kind": kind, "access": "public", "step_free": "yes"},
                                                     shapely.LineString([(0, 0), (0, 1)]), None), (0, 0), (0, 1), []),
                                       *ends)["covered"]
    assert (covered("outdoor"), covered("entrance_link"), covered("corridor")) == (0, 0, 1)


@pytest.mark.parametrize("depth, warns", [(2.01, True), (1.99, False)])
def test_inside_warning(tmp_path, depth, warns):
    report = run(write_root(tmp_path, with_(path((10, -8), (10, -5 + depth)))), build=False)
    assert report.problems == [] and warning_rules(report) == ({"W-cross", "W-inside"} if warns else {"W-cross"})


def test_overlap_warning(tmp_path):
    report = run(write_root(tmp_path, with_(path((10, -8), (30, -8)))), build=False)
    assert report.problems == [] and warning_rules(report) == {"W-cross", "W-overlap"}


# --- package ------------------------------------------------------------------------------------------------------

def test_footprints_are_closed_counter_clockwise_rings(tmp_path):
    con = built(tmp_path, outdoor())
    footprints = dict(con.execute("SELECT building_id, footprint FROM buildings").fetchall())
    for text in footprints.values():
        assert re.fullmatch(r"\d+\.\d{3} \d+\.\d{3}(;\d+\.\d{3} \d+\.\d{3})+", text)
        ring = [tuple(map(float, xy.split())) for xy in text.split(";")]
        assert ring[0] == ring[-1] and shapely.LinearRing(ring).is_ccw
    assert footprints.keys() == {"DOW", "GGBL"}   # Dow is written clockwise in the fixture


def test_indoor_node_ids_ignore_the_outdoor_file(tmp_path):
    def indoor_ids(con):
        return {(r["floor_id"], r["x"], r["y"], r["kind"], r["ref_id"]): r["node_id"]
                for r in con.execute("SELECT * FROM nodes WHERE floor_id IS NOT NULL")}
    without_outdoor = {stem: features for stem, features in outdoor().items() if stem != "OUTDOOR"}
    assert indoor_ids(built(tmp_path / "a", without_outdoor)) == indoor_ids(built(tmp_path / "b", outdoor()))


def test_outdoor_build_is_deterministic(tmp_path):
    built(tmp_path, outdoor())
    first = checksum(tmp_path / "build/a2b_map.sqlite")
    built(tmp_path, outdoor())
    assert checksum(tmp_path / "build/a2b_map.sqlite") == first


# --- CX-A2: buildings without indoor maps -----------------------------------------------------------------------

WITH_FXB = BUILDINGS | {"FXB": "Francois-Xavier Bagnoud Building"}
FXB_OUTLINE = footprint("FXB", (61, 3), (70, 3), (70, 10), (61, 10))
FXB_PIN = pin("FXB", 60, 2)   # the end shared by the north path and the east side path


def fxb(*changes):
    world = with_(FXB_OUTLINE, FXB_PIN)
    for change in changes:
        change(world["OUTDOOR"])
    return world


def test_an_unmapped_building_is_reached_at_the_node_on_its_pin(tmp_path):
    report = build(tmp_path, fxb(), buildings=WITH_FXB)
    assert (report.problems, report.stage) == ([], "package")
    con = package(tmp_path)
    row = con.execute("SELECT * FROM buildings WHERE building_id = 'FXB'").fetchone()
    node = con.execute("SELECT * FROM nodes WHERE node_id = ?", (row["destination_node_id"],)).fetchone()
    assert (row["indoor_mapped"], node["floor_id"], (node["x"], node["y"])) == (0, None, (X + 60, Y + 2))
    assert row["footprint"] is not None
    assert [tuple(r) for r in con.execute("SELECT destination_node_id FROM buildings WHERE indoor_mapped = 1")] == [(None,), (None,)]
    names = {key for (key,) in con.execute("SELECT name_key FROM building_names WHERE building_id = 'FXB'")}
    assert names == {"fxb", "francoisxavierbagnoudbuilding"}
    assert con.execute("SELECT value FROM manifest WHERE key = 'buildings'").fetchone()[0] == "DOW,GGBL"


def test_a_pin_adds_no_node_or_edge(tmp_path):
    build(tmp_path / "plain", outdoor())
    build(tmp_path / "pinned", fxb(), buildings=WITH_FXB)
    counts = lambda root: [package(root).execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0] for t in ("nodes", "edges")]
    assert counts(tmp_path / "plain") == counts(tmp_path / "pinned")


PIN_BROKEN = {
    "R24 no pin": (lambda o: o.remove(FXB_PIN), (OUT, "destinations", None)),
    "R24 two pins": (lambda o: o.append(pin("FXB", 60, -8)), (OUT, "destinations", None)),
    "R24 pin on a mapped building": (lambda o: o.append(pin("GGBL", 42, 0)), (OUT, "destinations", 2)),
    "R24 unknown code": (lambda o: o.append(pin("XYZ", 60, -8)), (OUT, "destinations", 2)),
    "R24 pin off a line end": (lambda o: o.__setitem__(o.index(FXB_PIN), pin("FXB", 55, 2)), (OUT, "destinations", 1)),
    "R24 pin on a private line": (lambda o: o.extend([path((70, 2), (75, 2), access="private"),
                                                      pin("XYZ", 75, 2)]), (OUT, "destinations", 2)),
    "R23 footprint with no CSV row": (lambda o: o.append(footprint("XYZ", (80, 80), (90, 80), (90, 90))), (OUT, "footprints", 4)),
}


@pytest.mark.parametrize("name", PIN_BROKEN)
def test_each_pin_rule_rejects(tmp_path, name):
    change, (file, layer, fid) = PIN_BROKEN[name]
    report = build(tmp_path, fxb(change), buildings=WITH_FXB)
    assert report.stage == "VCN-1"
    assert name.split()[0] in rules(report), report.problems
    assert any((p.file, p.layer, p.fid, p.rule) == (file, layer, fid, name.split()[0]) for p in report.problems), report.problems

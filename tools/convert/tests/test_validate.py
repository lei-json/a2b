"""VCN-1: one broken fixture per rule, stage gating, warnings and the allowed-value amendments."""
import pytest
from fixtures.make_fixtures import ORIGIN, build, clean, conn, hall, raw, room, rules, vert, write_root

from a2b_convert import run

X, Y = ORIGIN


def with_(stem, *features, world=None):
    world = world or clean()
    world[stem] += features
    return world


def replace(stem, i, feature):
    world = clean()
    world[stem][i] = feature
    return world


BROKEN = {
    "R1 empty step_free": (replace("DOW_2", 1, hall((10, 0), (10, 10), step_free=None)), {}, ("DOW_2.gpkg", "hallways", 2)),
    "R2 bad access": (replace("DOW_2", 1, hall((10, 0), (10, 10), access="secret")), {}, ("DOW_2.gpkg", "hallways", 2)),
    "R2 bad room number": (with_("DOW_2", room(15, 0, "21 50")), {}, ("DOW_2.gpkg", "rooms", 3)),
    "R2 bad suite member": (with_("DOW_2", room(15, 0, "2170", suite_members="2171;bad member")), {}, ("DOW_2.gpkg", "rooms", 3)),
    "R2 bad entrance id": (with_("GGBL_1", raw("entrances", f"POINT ({X + 30} {Y})", entrance_id="GGBL_Grove", step_free="yes")), {}, ("GGBL_1.gpkg", "entrances", 2)),
    "R3 floor missing from floors.csv": (clean(), {"drop_floors": ("GGBL_1",)}, ("GGBL_1.gpkg", "", None)),
    "R4 point off every line": (with_("DOW_2", room(15, 1.5, "2170")), {}, ("DOW_2.gpkg", "rooms", 3)),
    "R5 three points": (with_("DOW_2", conn(0, 0, "DOW2-GGBL1")), {}, ("DOW_2.gpkg", "connectors", 2)),
    "R6 one landing": (with_("DOW_2", vert(10, 10, "DOW-STAIR-1", "stair")), {}, ("DOW_2.gpkg", "vertical", 1)),
    "R7 repeated room": (with_("DOW_2", room(15, 0, "2150")), {}, ("DOW_2.gpkg", "rooms", 3)),
    "R7 suite member repeats a room": (with_("DOW_2", room(15, 0, "2170", suite_members="2160")), {}, ("DOW_2.gpkg", "rooms", 2)),
    "R8 zero length": (with_("DOW_2", hall((0, 5), (0, 5))), {}, ("DOW_2.gpkg", "hallways", 3)),
    "R8 one vertex": (with_("DOW_2", raw("hallways", f"LINESTRING ({X} {Y + 5})")), {}, ("DOW_2.gpkg", "hallways", 3)),
    "R9 layer CRS": (clean(), {"epsg": {"DOW_2": {"rooms": 4326}}}, ("DOW_2.gpkg", "rooms", None)),
    "R9 rotated floorplan": (clean(), {"rotated": ("DOW_2",)}, ("DOW_2.gpkg", "", None)),
    "R12 building unnamed": (clean(), {"buildings": {"DOW": "Herbert H. Dow Building", "GGBL": ""}}, ("GGBL_1.gpkg", "", None)),
    "R17 GGBL feature in DOW_2": (with_("DOW_2", room(15, 0, "2170", building="GGBL", floor_label="1")), {}, ("DOW_2.gpkg", "rooms", 3)),
    "R17 Dow floor 3 in DOW_2": (with_("DOW_2", room(15, 0, "2170", floor_label="3")),
                                 {"extra_floors": [{"building": "DOW", "floor_label": "3", "level": "3", "floor_height_m": "4.0"}]},
                                 ("DOW_2.gpkg", "rooms", 3)),
    "R19 MultiLineString": (with_("DOW_2", raw("hallways", f"MULTILINESTRING (({X} {Y + 5}, {X + 5} {Y + 5}))")), {}, ("DOW_2.gpkg", "hallways", 3)),
    "R19 empty": (with_("DOW_2", raw("hallways", "LINESTRING EMPTY")), {}, ("DOW_2.gpkg", "hallways", 3)),
    "R19 LineStringZ": (with_("DOW_2", raw("hallways", f"LINESTRING Z ({X} {Y + 5} 0, {X + 5} {Y + 5} 0)")), {}, ("DOW_2.gpkg", "hallways", 3)),
    "R19 CircularString": (with_("DOW_2", raw("hallways", f"CIRCULARSTRING ({X} {Y + 5}, {X + 2} {Y + 7}, {X + 4} {Y + 5})")), {}, ("DOW_2.gpkg", "hallways", 3)),
    "R19 null point": (with_("DOW_2", raw("rooms", None, room_number="2170")), {}, ("DOW_2.gpkg", "rooms", 3)),
}


@pytest.mark.parametrize("name", BROKEN)
def test_each_rule_rejects_alone(tmp_path, name):
    world, kw, (file, layer, fid) = BROKEN[name]
    report = build(tmp_path, world, **kw)
    rule = name.split()[0]
    assert report.stage == "VCN-1"
    assert rules(report) == {rule}, report.problems
    assert any((p.file, p.layer, p.fid) == (file, layer, fid) for p in report.problems), report.problems


def test_clean_fixture_has_no_rejections_or_warnings(tmp_path):
    report = build(tmp_path, clean())
    assert (report.problems, report.warnings, report.stage) == ([], [], "package")


def test_stage_gating_reports_only_vcn1(tmp_path):
    world = replace("DOW_2", 1, hall((10, 0), (10, 10), access="secret"))
    world["GGBL_1"] = [hall((22.5, 0), (40, 0)), room(30, 0, "1571"), conn(22.5, 0, "DOW2-GGBL1")]   # would fail R11 in VCN-3
    report = build(tmp_path, world)
    assert report.stage == "VCN-1" and rules(report) == {"R2"}


def test_warnings(tmp_path):
    world = with_("DOW_2",
                  hall((15, -3), (15, 3)),                                     # crosses fid 1 with no shared vertex
                  hall((40, 40), (45, 40)), hall((40.03, 40), (40.03, 45)),    # vertices 3 cm apart
                  hall((10, 10), (10, 16), step_free="no"))                    # 6 m barrier stretch
    report = run(write_root(tmp_path, world), build=False)
    assert not report.problems
    kinds = {(w.rule, w.fid) for w in report.warnings}
    assert {("W-cross", 1), ("W-barrier", 6)} <= kinds
    assert any(w.rule == "W-vertex" for w in report.warnings)
    assert not any(w.rule == "W-cross" and w.fid == 2 for w in report.warnings)   # the shared junction at (10, 0) is fine


def test_missed_snap_warns(tmp_path):
    report = run(write_root(tmp_path, with_("DOW_2", hall((20, 0.3), (20, 5)))), build=False)
    assert {(w.rule, w.fid) for w in report.warnings} == {("W-snap", 3), ("W-snap", 1)}   # each dangling end sees the other line


@pytest.mark.parametrize("cid, ok", [("DOW2-GGBL1", True), ("DOW2-GGBL1-B", True), ("DOW2-GGBL2", False)])
def test_connector_ids(tmp_path, cid, ok):
    world = clean()
    world["DOW_2"][-1] = conn(20, 0, cid)
    world["GGBL_1"][2] = conn(20.5, 0, cid)
    report = build(tmp_path, world)
    assert (report.problems == []) if ok else rules(report) == {"R5"}


def test_connector_in_one_building_rejects(tmp_path):
    world = clean() | {"DOW_3": [hall((0, 0), (10, 0)), conn(0, 0, "DOW2-DOW3")]}
    world["DOW_2"].append(conn(0, 0, "DOW2-DOW3"))
    report = build(tmp_path, world, levels={"DOW_3": 3})
    assert rules(report) == {"R5"}


def test_connector_to_untraced_floor_waits(tmp_path):
    report = build(tmp_path, with_("GGBL_1", conn(40, 0, "GGBL1-EECS2")))
    assert report.problems == [] and [w.rule for w in report.warnings] == ["W-deferred"]


@pytest.mark.parametrize("level, ok", [(1.5, True), (1.3, False)])
def test_half_levels(tmp_path, level, ok):
    report = build(tmp_path, clean(), levels={"DOW_2": level, "GGBL_1": level})
    assert (report.problems == []) if ok else rules(report) == {"R2"}


def test_exit_only_and_no_reentry_values_pass(tmp_path):
    world = with_("GGBL_1", raw("entrances", f"POINT ({X + 30} {Y})", entrance_id="GGBL-E-SIDE", step_free="yes", exit_only="yes"))
    assert build(tmp_path, world).problems == []

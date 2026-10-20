"""VCN-2: levels, connector pairing, join type and staged floorplans."""
from fixtures.make_fixtures import ORIGIN, build, clean, hall, package, rules


def test_connector_sides_on_different_levels_reject(tmp_path):
    report = build(tmp_path, clean(), levels={"GGBL_1": 3})
    assert report.stage == "VCN-2" and rules(report) == {"R10"}
    assert {(p.file, p.layer) for p in report.problems} == {("DOW_2.gpkg", "connectors"), ("GGBL_1.gpkg", "connectors")}


def test_bridge_lines_reject_until_bridges_are_built(tmp_path):
    world = clean()
    world["GGBL_1"].append(hall((40, 0), (45, 0), kind="connector"))
    report = build(tmp_path, world)
    assert report.stage == "VCN-2" and rules(report) == {"R15"}


def test_owning_side_and_levels(tmp_path):
    assert build(tmp_path, clean(), levels={"DOW_2": 1.5, "GGBL_1": 1.5}).problems == []
    con = package(tmp_path)
    row = con.execute("SELECT c.*, a.floor_id fa, b.floor_id fb FROM connectors c JOIN nodes a ON a.node_id = node_a JOIN nodes b ON b.node_id = node_b").fetchone()
    assert (row["join_type"], row["fa"], row["fb"], row["level"]) == ("doorway", "DOW-2", "GGBL-1", 1.5)
    assert {r[0] for r in con.execute("SELECT level FROM floors")} == {1.5}


def test_floorplans_staged_with_bounds(tmp_path):
    assert build(tmp_path, clean()).problems == []
    assert sorted(p.name for p in (tmp_path / "build/floorplans").iterdir()) == ["DOW_2.png", "GGBL_1.png"]
    left, bottom, right, top = package(tmp_path).execute("SELECT image_left, image_bottom, image_right, image_top FROM floors WHERE floor_id = 'DOW-2'").fetchone()
    assert (left, bottom, right, top) == (ORIGIN[0] - 30, ORIGIN[1] - 30, ORIGIN[0] + 130, ORIGIN[1] + 130)

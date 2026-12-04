"""The real map package: CX-1 is accepted when it builds, R18 included, with an outdoor network. Asserting outdoor edges
means a deleted or renamed OUTDOOR.gpkg cannot pass silently (its rules only run when the file exists). CI's map job
builds the package itself; this adds the outdoor check without touching the team's build/."""
from pathlib import Path

import pytest
from fixtures.make_fixtures import derive

from a2b_convert import graph, load, run
from a2b_convert.write import ACCEPTED_BUILDING_NAMES


def test_real_package_builds_with_outdoor_edges():
    root = load.find_root(Path(__file__).resolve())
    report = run(root, build=False)
    assert report.problems == [], "\n".join(map(str, report.problems))
    assert any(e["kind"] == "outdoor" for e in derive(root)["edges"])


# R18 lets a route mix indoor and outdoor edges, so it cannot show either network alone joins every room. Indoors,
# EECS 1 is its own group, because both its joins are on dropped floors. Each expected group must be exactly one
# component, so a different split into the same number of groups fails.
@pytest.mark.parametrize(("dropped", "group_of"), [({"outdoor", "entrance_link"}, lambda building: building == "EECS"),
                                                   ({"connector"}, lambda building: True)], ids=["indoors", "outdoors"])
def test_every_public_room_reaches_every_other(dropped, group_of):
    tables = derive(load.find_root(Path(__file__).resolve()))
    roots = graph.union_find_roots(max(node["node_id"] for node in tables["nodes"]) + 1, [
        (e["from_node"], e["to_node"]) for e in tables["edges"]
        if e["access"] == "public" and e["kind"] not in dropped])
    found = {(roots[room["node_id"]], group_of(room["building_id"])) for room in tables["rooms"] if room["access"] == "public"}
    assert len(found) == len({root for root, _ in found}) == len({group for _, group in found})


# Buildings without a floor file (CX-A2's directory rows) get no room aliases, so only indoor-mapped ones need names.
def test_every_indoor_building_has_accepted_names():
    src = load.load(load.find_root(Path(__file__).resolve()))
    assert {floor_file.building for floor_file in src.files} <= ACCEPTED_BUILDING_NAMES.keys()

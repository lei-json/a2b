"""The real map package: CX-1 is accepted when it builds, R18 included, with an outdoor network. Asserting outdoor edges
means a deleted or renamed OUTDOOR.gpkg cannot pass silently (its rules only run when the file exists). CI's map job
builds the package itself; this adds the outdoor check without touching the team's build/."""
from pathlib import Path

from fixtures.make_fixtures import derive

from a2b_convert import load, run


def test_real_package_builds_with_outdoor_edges():
    root = load.find_root(Path(__file__).resolve())
    report = run(root, build=False)
    assert report.problems == [], "\n".join(map(str, report.problems))
    assert any(e["kind"] == "outdoor" for e in derive(root)["edges"])

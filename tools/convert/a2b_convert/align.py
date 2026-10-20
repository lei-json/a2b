"""VCN-2: alignment. Every layer is already EPSG:32617, so this pairs and enriches rather than transforms."""
from collections import defaultdict
from pathlib import Path

from osgeo import gdal

from .load import Problem, Source, raster_path, read_raster
from .validate import number, own_floor

gdal.UseExceptions()


def floor_rows(src: Source) -> dict[tuple[str, str], dict]:
    """Package `floors` rows for every traced floor, keyed by (building, label)."""
    rows = {(r["building"], r["floor_label"]): r for r in src.floors}
    out = {}
    for ff in src.files:
        r = rows[ff.floor]
        left, bottom, right, top = read_raster(raster_path(src.root, r["floorplan_file"]))["bounds"]
        out[ff.floor] = {
            "floor_id": f"{ff.building}-{ff.label}",
            "building_id": ff.building,
            "label": ff.label,
            "level": number(r["level"]),
            "floor_height_m": number(r["floor_height_m"]),
            "floorplan_image": r["floorplan_file"],
            "image_left": left, "image_bottom": bottom, "image_right": right, "image_top": top,
        }
    return out


def connector_pairs(src: Source, floors) -> tuple[list[dict], list[Problem]]:
    """Doorway joins with both points traced; the owning side (a) is the floor named first in the id."""
    by_id = defaultdict(list)
    for ff in src.files:
        for f in ff.layers["connectors"]:
            by_id[f.attrs["connector_id"]].append(f)
    pairs, problems = [], []
    for cid, pts in sorted(by_id.items()):
        if len(pts) != 2:
            continue
        a, b = sorted(pts, key=lambda p: own_floor(p) != cid.split("-")[0])
        fa, fb = floors[(a.attrs["building"], a.attrs["floor_label"])], floors[(b.attrs["building"], b.attrs["floor_label"])]
        if fa["level"] != fb["level"]:
            problems += [Problem(p.file, p.layer, p.fid, "R10", f"{cid} joins level {fa['level']:g} to level {fb['level']:g}") for p in pts]
        pairs.append({"connector_id": cid, "a": a, "b": b, "floor_a": fa["floor_id"], "floor_b": fb["floor_id"], "level": fa["level"]})
    return pairs, problems


def bridge_problems(src: Source) -> list[Problem]:
    # Bridge chains (D1) are built with the first traced bridge; until then a connector line cannot be routed.
    return [
        Problem(f.file, f.layer, f.fid, "R15", "kind = connector lines (bridge joins) are not supported yet; Dow–GGBL is a doorway join")
        for ff in src.files for f in ff.layers["hallways"] if f.attrs.get("kind") == "connector"
    ]


def write_floorplans(src: Source, floors, out: Path) -> None:
    out.mkdir(parents=True, exist_ok=True)
    with gdal.config_options({"GDAL_PAM_ENABLED": "NO"}):
        for r in floors.values():
            gdal.Translate(str(out / r["floorplan_image"]), str(raster_path(src.root, r["floorplan_image"])), format="PNG")


def align(src: Source, stage: Path) -> tuple[dict, list[dict], list[Problem]]:
    floors = floor_rows(src)
    pairs, problems = connector_pairs(src, floors)
    problems += bridge_problems(src)
    if not problems:
        write_floorplans(src, floors, stage / "floorplans")
    return floors, pairs, problems

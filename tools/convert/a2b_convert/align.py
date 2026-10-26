"""VCN-2: alignment. Every layer is already EPSG:32617, so this stage pairs and enriches rather than transforms: floor
levels and image bounds, connector pairs and their owning side, the join-type check and the staged floorplan PNGs."""
from pathlib import Path

from osgeo import gdal

from .load import Problem, Source, connector_floors, floor_code, group_by, parse_float, raster_path, read_raster

gdal.UseExceptions()


def floor_rows(src: Source) -> dict[tuple[str, str], dict]:
    """Package `floors` rows for every traced floor, keyed by (building, label). Untraced floors.csv rows are left out:
    nothing in the package could reference them."""
    csv_rows = {(row["building"], row["floor_label"]): row for row in src.floors}
    floors = {}
    for floor_file in src.files:
        row = csv_rows[floor_file.floor]
        left, bottom, right, top = read_raster(raster_path(src.root, row["floorplan_file"]))["bounds"]
        floors[floor_file.floor] = {
            "floor_id": f"{floor_file.building}-{floor_file.label}",
            "building_id": floor_file.building,
            "label": floor_file.label,
            "level": parse_float(row["level"]),
            "floor_height_m": parse_float(row["floor_height_m"]),
            "floorplan_image": row["floorplan_file"],
            "image_left": left, "image_bottom": bottom, "image_right": right, "image_top": top,
        }
    return floors


def connector_pairs(src: Source, floors: dict) -> tuple[list[dict], list[Problem]]:
    """Doorway joins with both sides traced (one-sided joins wait, D12). The owning side `a` is the floor named first
    in the connector id. Both sides must share a level (R10)."""
    connectors = [point for floor_file in src.files for point in floor_file.layers["connectors"]]
    points_of = group_by(connectors, lambda point: point.attrs["connector_id"])
    pairs, problems = [], []
    for connector_id, points in sorted(points_of.items()):
        if len(points) != 2:
            continue
        owning_floor, _ = connector_floors(connector_id)
        owner, far = sorted(points, key=lambda point: floor_code(point) != owning_floor)
        owner_floor = floors[(owner.attrs["building"], owner.attrs["floor_label"])]
        far_floor = floors[(far.attrs["building"], far.attrs["floor_label"])]
        if owner_floor["level"] != far_floor["level"]:
            message = f"{connector_id} joins level {owner_floor['level']:g} to level {far_floor['level']:g}"
            problems += [Problem(point.file, point.layer, point.fid, "R10", message) for point in points]
        pairs.append({"connector_id": connector_id, "a": owner, "b": far, "floor_a": owner_floor["floor_id"],
                      "floor_b": far_floor["floor_id"], "level": owner_floor["level"]})
    return pairs, problems


def bridge_problems(src: Source) -> list[Problem]:
    # Bridge chains (D1) are built with the first traced bridge; until then a connector line cannot be routed safely.
    return [Problem(line.file, line.layer, line.fid, "R15",
                    "kind = connector lines (bridge joins) are not supported yet; Dow–GGBL is a doorway join")
            for floor_file in src.files for line in floor_file.layers["hallways"]
            if line.attrs.get("kind") == "connector"]


def write_floorplans(src: Source, floors: dict, out: Path) -> None:
    """The app draws each floor's PNG over the bounds in its `floors` row (4.2.1)."""
    out.mkdir(parents=True, exist_ok=True)
    # PAM off: otherwise GDAL writes a .aux.xml beside each PNG, which the app bundle does not want.
    with gdal.config_options({"GDAL_PAM_ENABLED": "NO"}):
        for floor in floors.values():
            image = floor["floorplan_image"]
            gdal.Translate(str(out / image), str(raster_path(src.root, image)), format="PNG")


def align(src: Source, stage: Path) -> tuple[dict, list[dict], list[Problem]]:
    """PNGs are written only when VCN-2 passes, so a rejected build stages nothing it will throw away."""
    floors = floor_rows(src)
    pairs, problems = connector_pairs(src, floors)
    problems += bridge_problems(src)
    if not problems:
        write_floorplans(src, floors, stage / "floorplans")
    return floors, pairs, problems

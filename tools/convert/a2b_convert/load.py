"""Read floor GeoPackages, the shared CSVs and the warped floorplans; never writes to the sources. Also holds the
vocabulary and attribute helpers every stage shares, so later stages never import from validation."""
import csv
import math
import re
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import NamedTuple

import shapely
from osgeo import gdal, ogr

gdal.UseExceptions()

# Every layer and warped floorplan must be in WGS 84 / UTM zone 17N (R9): planar metres, so lengths match QGIS.
EPSG = 32617
LAYERS = ("hallways", "rooms", "vertical", "connectors", "entrances")
POINT_LAYERS = LAYERS[1:]
GEOMETRY = ({"hallways": ogr.wkbLineString, "footprints": ogr.wkbPolygon, "destinations": ogr.wkbPoint}
            | dict.fromkeys(POINT_LAYERS, ogr.wkbPoint))
FLOOR_FILE = re.compile(r"([A-Z]+)_([A-Za-z0-9]+)\.gpkg")
# The outdoor network (CX-1) is one file with a pseudo-floor that never reaches the floors table.
OUTDOOR_FILE, OUTDOOR_FLOOR = "OUTDOOR.gpkg", ("OUTDOOR", "OUT")
OUTDOOR_LAYERS = ("hallways", "footprints", "destinations")
# CX-A2's pins; outdoor files made before CX-A2 have no such layer, and still build.
OPTIONAL_LAYERS = ("destinations",)
OUTDOOR_KINDS = ("outdoor", "entrance_link")
# Access levels from least to most strict: a crossing or stair edge takes the stricter of its two sides.
ACCESS = ("public", "private", "service")
VERTICAL_KINDS = ("stair", "elevator", "ramp")
# csv.DictReader's key for values beyond the header, which an unquoted comma creates (reported, never dropped).
EXTRA_FIELDS = "_extra_fields"


class Problem(NamedTuple):
    """One rejection (rule R1..R19) or warning (rule W-...). For floors.csv problems `fid` is the CSV line number,
    counting the header as line 1; for problems about a whole file or layer it is None."""
    file: str
    layer: str
    fid: int | None
    rule: str
    message: str

    def __str__(self) -> str:
        where = ":".join(str(part) for part in (self.file, self.layer, self.fid) if part not in ("", None))
        return f"{where}: {self.rule}: {self.message}"


@dataclass(frozen=True, slots=True)
class Feature:
    file: str
    layer: str
    fid: int
    attrs: dict
    geom: shapely.Geometry | None              # None when geometry_problem is set
    geometry_problem: tuple[str, str] | None   # (rule, message)


@dataclass(frozen=True, slots=True)
class FloorFile:
    name: str                       # 'DOW_2.gpkg'
    building: str | None            # None when the file name does not conform (R17)
    label: str | None
    layers: dict[str, list[Feature]]
    epsg: dict[str, int | None]
    missing: tuple[str, ...]
    open_error: str | None = None   # GDAL's message when the file cannot be opened at all

    @property
    def floor(self) -> tuple[str | None, str | None]:
        return self.building, self.label


@dataclass(frozen=True, slots=True)
class Source:
    root: Path
    floors: list[dict]
    buildings: list[dict]
    files: list[FloorFile]
    # Never in `files`: that keeps OUTDOOR out of building rows, alignment, the floors table and the floor checks.
    outdoor: FloorFile | None = None


def find_root(start: Path) -> Path | None:
    return next((folder for folder in (start, *start.parents) if (folder / "map/floors.csv").is_file()), None)


def read_csv(path: Path) -> list[dict]:
    """Every value as trimmed text (D5); values past the header stay under EXTRA_FIELDS for validation to report."""
    if not path.is_file():
        return []
    with path.open(newline="", encoding="utf-8-sig") as file:
        rows = csv.DictReader(file, restkey=EXTRA_FIELDS)
        return [{key.strip(): value if key == EXTRA_FIELDS else (value or "").strip() for key, value in row.items()}
                for row in rows]


def parse_float(text) -> float | None:
    try:
        value = float(text)
    except (TypeError, ValueError):
        return None
    return value if math.isfinite(value) else None


def group_by(items, key) -> dict[object, list]:
    groups = defaultdict(list)
    for item in items:
        groups[key(item)].append(item)
    return groups


def suite_members(attrs: dict) -> list[str]:
    return [member.strip() for member in (attrs.get("suite_members") or "").split(";") if member.strip()]


def floor_code(feature: Feature) -> str:
    """'DOW2': how connector ids name a floor."""
    return f"{feature.attrs['building']}{feature.attrs['floor_label']}"


def connector_floors(connector_id: str) -> tuple[str, str]:
    """('DOW2', 'GGBL1') for 'DOW2-GGBL1' or 'DOW2-GGBL1-B': the owning side's floor first."""
    owning, far = connector_id.split("-")[:2]
    return owning, far


def epsg_of(srs) -> int | None:
    """QGIS and GeoTIFF keys often store the CRS as WKT without an EPSG code; AutoIdentifyEPSG recovers it."""
    if srs is None:
        return None
    srs.AutoIdentifyEPSG()
    code = srs.GetAuthorityCode(None)
    return int(code) if code else None


def clean(value):
    """Trimmed text, with empty text as None, so every check sees one kind of "empty"."""
    return (value.strip() or None) if isinstance(value, str) else value


def geometry_problem(geom, layer: str) -> tuple[str, str] | None:
    """Checked on the OGR geometry because shapely cannot even load some bad shapes (curves, one-vertex lines)."""
    expected = GEOMETRY[layer]
    if geom is None or geom.IsEmpty():
        return "R19", "geometry is null or empty"
    if (found := geom.GetGeometryType()) != expected:
        return "R19", (f"geometry is {ogr.GeometryTypeToName(found)}; "
                       f"expected a single 2D {ogr.GeometryTypeToName(expected)}")
    if layer == "hallways" and geom.GetPointCount() < 2:
        return "R8", "line has fewer than two vertices"
    return None


def read_feature(file: str, layer: str, ogr_feature) -> Feature:
    ogr_geom = ogr_feature.GetGeometryRef()
    problem = geometry_problem(ogr_geom, layer)
    geom = None if problem else shapely.from_wkb(bytes(ogr_geom.ExportToIsoWkb()))
    attrs = {field: clean(value) for field, value in ogr_feature.items().items()}
    return Feature(file, layer, ogr_feature.GetFID(), attrs, geom, problem)


def read_floor_file(path: Path, layers: tuple[str, ...] = LAYERS,
                    floor: tuple[str, str] | None = None) -> FloorFile:
    """Read-only: the tool never edits a source file. Only the required layers are read: a floor's five
    (vertical_draft is the tracers' scratch layer, D3), or OUTDOOR.gpkg's own two with its pseudo-floor."""
    name_parts = FLOOR_FILE.fullmatch(path.name)
    building, label = floor or (name_parts and name_parts[1], name_parts and name_parts[2])
    try:
        dataset = gdal.OpenEx(str(path), gdal.OF_VECTOR | gdal.OF_READONLY)
    except RuntimeError as error:   # a corrupt or locked file is reported (R1), not a crash
        return FloorFile(path.name, building, label, dict.fromkeys(layers, []), {}, (), open_error=str(error))
    present = {dataset.GetLayer(i).GetName(): dataset.GetLayer(i) for i in range(dataset.GetLayerCount())}
    return FloorFile(
        name=path.name,
        building=building,
        label=label,
        layers={layer: [read_feature(path.name, layer, f) for f in present.get(layer, [])] for layer in layers},
        epsg={layer: epsg_of(present[layer].GetSpatialRef()) for layer in layers if layer in present},
        missing=tuple(layer for layer in layers if layer not in present and layer not in OPTIONAL_LAYERS),
    )


def read_raster(path: Path) -> dict | None:
    """CRS, north-up flag and bounds of a warped floorplan; None when the file is missing, and an `error` entry
    instead when GDAL cannot read it (both R9)."""
    if not path.is_file():
        return None
    try:
        dataset = gdal.Open(str(path))
    except RuntimeError as error:
        return {"error": str(error)}
    left, pixel_width, row_rotation, top, column_rotation, pixel_height = dataset.GetGeoTransform()
    return {
        "epsg": epsg_of(dataset.GetSpatialRef()),
        "north_up": row_rotation == 0 and column_rotation == 0 and pixel_width > 0 and pixel_height < 0,
        "bounds": (left, top + pixel_height * dataset.RasterYSize, left + pixel_width * dataset.RasterXSize, top),
    }


def raster_path(root: Path, floorplan_file: str) -> Path:
    return root / "map/plans/warped" / f"{Path(floorplan_file).stem}.tif"


def load(root: Path) -> Source:
    # _TEMPLATE.gpkg is not a floor; OUTDOOR.gpkg is read from week 4 (CX-1).
    floor_files = sorted(path for path in (root / "map/gpkg").glob("*.gpkg")
                         if not path.name.startswith("_") and path.name != OUTDOOR_FILE)
    outdoor = root / "map/gpkg" / OUTDOOR_FILE
    return Source(root, read_csv(root / "map/floors.csv"), read_csv(root / "map/buildings.csv"),
                  [read_floor_file(path) for path in floor_files],
                  read_floor_file(outdoor, OUTDOOR_LAYERS, OUTDOOR_FLOOR) if outdoor.is_file() else None)

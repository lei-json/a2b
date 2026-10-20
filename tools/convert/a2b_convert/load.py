"""Read floor GeoPackages, the shared CSVs and the warped floorplans. Never writes to the sources."""
import csv
import re
from dataclasses import dataclass
from pathlib import Path
from typing import NamedTuple

import shapely
from osgeo import gdal, ogr

gdal.UseExceptions()

LAYERS = ("hallways", "rooms", "vertical", "connectors", "entrances")
POINT_LAYERS = LAYERS[1:]
GEOMETRY = {"hallways": ogr.wkbLineString} | dict.fromkeys(POINT_LAYERS, ogr.wkbPoint)
FLOOR_FILE = re.compile(r"([A-Z]+)_([A-Za-z0-9]+)\.gpkg")


class Problem(NamedTuple):
    file: str
    layer: str
    fid: int | None
    rule: str
    message: str

    def __str__(self):
        where = ":".join(str(p) for p in (self.file, self.layer, self.fid) if p not in ("", None))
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

    @property
    def floor(self):
        return self.building, self.label


@dataclass(frozen=True, slots=True)
class Source:
    root: Path
    floors: list[dict]
    buildings: list[dict]
    files: list[FloorFile]


def find_root(start: Path) -> Path | None:
    return next((p for p in (start, *start.parents) if (p / "map/floors.csv").is_file()), None)


def read_csv(path: Path) -> list[dict]:
    if not path.is_file():
        return []
    with path.open(newline="", encoding="utf-8-sig") as f:
        return [{k.strip(): (v or "").strip() for k, v in row.items()} for row in csv.DictReader(f)]


def epsg_of(srs) -> int | None:
    if srs is None:
        return None
    srs.AutoIdentifyEPSG()
    code = srs.GetAuthorityCode(None)
    return int(code) if code else None


def clean(v):
    return (v.strip() or None) if isinstance(v, str) else v


def geometry_problem(g, layer):
    expected = GEOMETRY[layer]
    if g is None or g.IsEmpty():
        return "R19", "geometry is null or empty"
    if (t := g.GetGeometryType()) != expected:
        return "R19", f"geometry is {ogr.GeometryTypeToName(t)}; expected a single 2D {ogr.GeometryTypeToName(expected)}"
    if layer == "hallways" and g.GetPointCount() < 2:
        return "R8", "line has fewer than two vertices"
    return None


def read_feature(file, layer, f) -> Feature:
    g = f.GetGeometryRef()
    problem = geometry_problem(g, layer)
    geom = None if problem else shapely.from_wkb(bytes(g.ExportToIsoWkb()))
    return Feature(file, layer, f.GetFID(), {k: clean(v) for k, v in f.items().items()}, geom, problem)


def read_floor_file(path: Path) -> FloorFile:
    ds = gdal.OpenEx(str(path), gdal.OF_VECTOR | gdal.OF_READONLY)
    present = {ds.GetLayer(i).GetName(): ds.GetLayer(i) for i in range(ds.GetLayerCount())}
    m = FLOOR_FILE.fullmatch(path.name)
    return FloorFile(
        name=path.name,
        building=m and m[1],
        label=m and m[2],
        layers={n: [read_feature(path.name, n, f) for f in present[n]] if n in present else [] for n in LAYERS},
        epsg={n: epsg_of(present[n].GetSpatialRef()) for n in LAYERS if n in present},
        missing=tuple(n for n in LAYERS if n not in present),
    )


def read_raster(path: Path) -> dict | None:
    if not path.is_file():
        return None
    ds = gdal.Open(str(path))
    x0, dx, rx, y0, ry, dy = ds.GetGeoTransform()
    return {
        "epsg": epsg_of(ds.GetSpatialRef()),
        "north_up": rx == 0 and ry == 0 and dx > 0 and dy < 0,
        "bounds": (x0, y0 + dy * ds.RasterYSize, x0 + dx * ds.RasterXSize, y0),
    }


def raster_path(root: Path, floorplan_file: str) -> Path:
    return root / "map/plans/warped" / f"{Path(floorplan_file).stem}.tif"


def load(root: Path) -> Source:
    gpkg = sorted(p for p in (root / "map/gpkg").glob("*.gpkg") if not p.name.startswith("_") and p.name != "OUTDOOR.gpkg")
    return Source(root, read_csv(root / "map/floors.csv"), read_csv(root / "map/buildings.csv"), [read_floor_file(p) for p in gpkg])

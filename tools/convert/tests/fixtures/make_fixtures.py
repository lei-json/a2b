"""Small synthetic floor files, CSVs and rasters, so no test depends on the real tracing.

Features are written in local metres from ORIGIN (North Campus, UTM 17N). A world maps a floor-file stem
('DOW_2') to its feature specs; building and floor_label default to the file's own."""
import csv
import sqlite3
from pathlib import Path

from osgeo import gdal, ogr, osr

from a2b_convert import Report, align, graph, load, run

gdal.UseExceptions()

ORIGIN = (277000.0, 4685000.0)
TEXT, REAL = ogr.OFTString, ogr.OFTReal
TEMPLATE = {
    "hallways": (ogr.wkbLineString, {"building": TEXT, "floor_label": TEXT, "access": TEXT, "kind": TEXT, "covered": TEXT,
                                     "width_m": REAL, "name": TEXT, "step_free": TEXT, "min_clear_width_m": REAL}),
    "rooms": (ogr.wkbPoint, dict.fromkeys(("building", "floor_label", "room_number", "space_type", "access", "display_name", "aliases", "suite_members"), TEXT)),
    "vertical": (ogr.wkbPoint, dict.fromkeys(("building", "floor_label", "vlink_id", "kind", "access", "name", "no_reentry"), TEXT)),
    "connectors": (ogr.wkbPoint, dict.fromkeys(("building", "floor_label", "connector_id", "access", "step_free", "entry", "name"), TEXT)),
    "entrances": (ogr.wkbPoint, dict.fromkeys(("building", "floor_label", "entrance_id", "entrance_class", "step_free", "entry", "exit_only", "name"), TEXT)),
}
BUILDINGS = {"DOW": "Herbert H. Dow Building", "GGBL": "GG Brown Laboratory"}


def xy(x, y) -> str:
    return f"{ORIGIN[0] + x!r} {ORIGIN[1] + y!r}"


def hall(*pts, **attrs):
    return "hallways", f"LINESTRING ({', '.join(xy(*p) for p in pts)})", {"access": "public", "kind": "corridor", "step_free": "yes"} | attrs


def room(x, y, number, **attrs):
    return "rooms", f"POINT ({xy(x, y)})", {"room_number": number} | attrs


def conn(x, y, cid, **attrs):
    return "connectors", f"POINT ({xy(x, y)})", {"connector_id": cid, "access": "public", "step_free": "yes"} | attrs


def entrance(x, y, eid, **attrs):
    return "entrances", f"POINT ({xy(x, y)})", {"entrance_id": eid, "step_free": "yes"} | attrs


def vert(x, y, vid, kind, **attrs):
    return "vertical", f"POINT ({xy(x, y)})", {"vlink_id": vid, "kind": kind, "access": "public", "no_reentry": "no"} | attrs


def raw(layer, wkt, **attrs):
    """A feature with literal (absolute) WKT, for geometry-type tests."""
    return layer, wkt, ({"access": "public", "kind": "corridor", "step_free": "yes"} if layer == "hallways" else {}) | attrs


def clean() -> dict[str, list]:
    """Dow 2 and GGBL 1 joined by a 0.5 m doorway; one junction, two Dow rooms, one GGBL room and an entrance."""
    return {
        "DOW_2": [hall((0, 0), (10, 0), (20, 0)), hall((10, 0), (10, 10)), room(5, 0, "2150"), room(10, 5, "2160"), conn(20, 0, "DOW2-GGBL1")],
        "GGBL_1": [hall((20.5, 0), (30, 0), (40, 0)), room(30, 0, "1571", aliases="G.G. Brown 1571"), conn(20.5, 0, "DOW2-GGBL1"),
                   entrance(40, 0, "GGBL-E-MAIN")],
    }


def write_gpkg(path: Path, building: str, label: str, features, epsg: dict) -> None:
    ds = ogr.GetDriverByName("GPKG").CreateDataSource(str(path))
    for name, (gtype, fields) in TEMPLATE.items():
        srs = osr.SpatialReference()
        srs.ImportFromEPSG(epsg.get(name, 32617))
        lyr = ds.CreateLayer(name, srs, gtype)
        for f, t in fields.items():
            lyr.CreateField(ogr.FieldDefn(f, t))
        for layer, wkt, attrs in features:
            if layer != name:
                continue
            feat = ogr.Feature(lyr.GetLayerDefn())
            for k, v in ({"building": building, "floor_label": label} | attrs).items():
                if v is not None:
                    feat.SetField(k, v)
            if wkt:
                feat.SetGeometry(ogr.CreateGeometryFromWkt(wkt))
            lyr.CreateFeature(feat)
    ds.Close()


def write_raster(path: Path, rotated: bool) -> None:
    ds = gdal.GetDriverByName("GTiff").Create(str(path), 160, 160, 3, gdal.GDT_Byte)
    ds.SetGeoTransform((ORIGIN[0] - 30, 1.0, 0.1 if rotated else 0.0, ORIGIN[1] + 130, 0.0, -1.0))
    srs = osr.SpatialReference()
    srs.ImportFromEPSG(32617)
    ds.SetSpatialRef(srs)
    ds.Close()


def write_csv(path: Path, rows: list[dict]) -> None:
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)


def write_root(root: Path, world: dict, *, levels=None, extra_floors=(), drop_floors=(), buildings=None, epsg=None, rotated=()) -> Path:
    for d in ("map/gpkg", "map/plans/warped"):
        (root / d).mkdir(parents=True, exist_ok=True)
    floors = [{"building": s.split("_")[0], "floor_label": s.split("_")[1], "level": str((levels or {}).get(s, 2)),
               "floor_height_m": "4.0", "floorplan_file": f"{s}.png", "notes": ""} for s in world if s not in drop_floors]
    write_csv(root / "map/floors.csv", floors + [r | {"floorplan_file": f"{r['building']}_{r['floor_label']}.png", "notes": ""} for r in extra_floors])
    write_csv(root / "map/buildings.csv", [{"building_id": b, "name": n} for b, n in (BUILDINGS if buildings is None else buildings).items()])
    for stem, features in world.items():
        write_gpkg(root / f"map/gpkg/{stem}.gpkg", *stem.split("_"), features, (epsg or {}).get(stem, {}))
        write_raster(root / f"map/plans/warped/{stem}.tif", stem in rotated)
    return root


def build(root: Path, world: dict, **kw) -> Report:
    """Write the world and run the full build; a rejection must leave build/ untouched and no build.tmp/."""
    write_root(root, world, **kw)
    (root / "build").mkdir(exist_ok=True)
    (root / "build/previous").write_text("previous build")
    report = run(root)
    if report.problems:
        assert (root / "build/previous").read_text() == "previous build"
        assert not (root / "build.tmp").exists()
    return report


def derive(root: Path) -> dict:
    """VCN-3 tables in memory, with each edge's source line still attached."""
    src = load.load(root)
    floors = align.floor_rows(src)
    pairs, _ = align.connector_pairs(src, floors)
    tables, problems = graph.derive(src, floors, pairs)
    assert not problems, problems
    return tables


def package(root: Path) -> sqlite3.Connection:
    con = sqlite3.connect(root / "build/a2b_map.sqlite")
    con.row_factory = sqlite3.Row
    return con


def rules(report: Report) -> set[str]:
    return {p.rule for p in report.problems}


def make_checksum_vector(path: Path) -> None:
    """The shipped checksum_v1 test vector: schema.sql plus the rows published in the plan."""
    path.unlink(missing_ok=True)
    con = sqlite3.connect(path, isolation_level=None)
    con.executescript((Path(__file__).parents[2] / "a2b_convert/schema.sql").read_text())
    con.executescript("""
INSERT INTO buildings VALUES ('DOW','Herbert H. Dow Building',277350.125,4685310.5,NULL,1,NULL);
INSERT INTO floors VALUES ('DOW-2','DOW','2',2,4.0,'DOW_2.png',277300.0,4685250.0,277400.0,4685370.0);
INSERT INTO nodes VALUES (1,'junction','DOW-2',2,277310.0,4685300.0,NULL);
INSERT INTO nodes VALUES (2,'attach','DOW-2',2,277322.5,4685300.0,NULL);
INSERT INTO nodes VALUES (3,'room','DOW-2',2,277322.5,4685300.0,'DOW-2150');
INSERT INTO edges VALUES (1,1,2,'corridor',NULL,NULL,13.125,'public',1,NULL,'open',1,2.5,'Main hall','277310.000 4685300.000;277316.000 4685302.000;277322.500 4685300.000',71.565,107.103,0);
INSERT INTO edges VALUES (2,2,3,'spur',NULL,NULL,0.0,'public',1,NULL,'open',1,2.5,NULL,'277322.500 4685300.000;277322.500 4685300.000',NULL,NULL,0);
INSERT INTO rooms VALUES ('DOW-2150','DOW','DOW-2','2150',3,'classroom','public','Café 2150',NULL);
INSERT INTO aliases VALUES ('cafe2150','DOW-2150','traced');
""")
    con.execute("PRAGMA journal_mode=DELETE")
    con.execute("VACUUM")
    con.close()


if __name__ == "__main__":  # PYTHONPATH=. python tests/fixtures/make_fixtures.py
    make_checksum_vector(Path(__file__).parents[1] / "vectors/checksum_v1.sqlite")

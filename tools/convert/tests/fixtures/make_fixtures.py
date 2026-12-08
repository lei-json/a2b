"""Small synthetic floor files, CSVs and rasters, so no test depends on the real tracing.

Features are written in local metres from ORIGIN (North Campus, UTM 17N). A world maps a floor-file stem
('DOW_2') to its feature specs; building and floor_label default to the file's own. The key "OUTDOOR" holds
OUTDOOR.gpkg's lines and footprints instead (CX-1)."""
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


def path(*pts, **attrs):
    """An outdoor line; uncovered and step-free unless given."""
    return "hallways", f"LINESTRING ({', '.join(xy(*p) for p in pts)})", {"access": "public", "kind": "outdoor", "covered": "no", "step_free": "yes"} | attrs


def footprint(code, *pts, holes=()):
    rings = ", ".join(f"({', '.join(xy(*p) for p in (*ring, ring[0]))})" for ring in (pts, *holes))
    return "footprints", f"POLYGON ({rings})", {"building_code": code}


def pin(code, x, y):
    """A CX-A2 destination pin for a building without an indoor map."""
    return "destinations", f"POINT ({xy(x, y)})", {"building_code": code}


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


OUTDOOR_TEMPLATE = {"hallways": TEMPLATE["hallways"], "footprints": (ogr.wkbPolygon, {"building_code": TEXT}),
                    "destinations": (ogr.wkbPoint, {"building_code": TEXT})}


def outdoor() -> dict[str, list]:
    """CX-1's outdoor world: Dow 2 and GGBL 1 as in clean(), with footprints, three entrances and a path network.

    Footprints: Dow x -5..20.25 (written clockwise, as OSM gives it), GGBL x 20.25..40 (counter-clockwise), y -5..5.
    Entrances: DOW-E-WEST at (-5, 0); GGBL-E-MAIN at (40, 0) with two lines ending on it, to a landing at (42, 0) with
    steps beyond it and to a landing at (42, 2) with a step-free path; exit-only GGBL-E-EXIT at (30, -5), whose line
    T-joins the sidewalk y = -8 at a shared vertex. The path from Dow's landing west is covered. The sidewalk x = 10
    crosses over an underpass (y = -25, x 0..20) with no shared vertex, so they do not join (the world's one W-cross);
    its approaches share its two end vertices."""
    world = clean()
    world["DOW_2"] = [hall((-5, 0), (10, 0), (20, 0)), room(5, 0, "2150"), conn(20, 0, "DOW2-GGBL1"), entrance(-5, 0, "DOW-E-WEST")]
    world["GGBL_1"] = [hall((20.5, 0), (30, 0), (40, 0)), hall((30, 0), (30, -5)), room(35, 0, "1571"), conn(20.5, 0, "DOW2-GGBL1"),
                       entrance(40, 0, "GGBL-E-MAIN"), entrance(30, -5, "GGBL-E-EXIT", exit_only="yes")]
    world["OUTDOOR"] = [
        footprint("DOW", (-5, -5), (-5, 5), (20.25, 5), (20.25, -5)),
        footprint("GGBL", (20.25, -5), (40, -5), (40, 5), (20.25, 5)),
        path((-20, -8), (10, -8), (30, -8), (50, -8), (60, -8)),     # the sidewalk, with a vertex at each T-join
        path((-20, -8), (-20, 0)), path((-20, 0), (-8, 0), covered="yes"),
        path((-5, 0), (-8, 0)),
        path((40, 0), (42, 0)), path((40, 0), (42, 2)),
        path((42, 0), (45, 0), step_free="no"), path((45, 0), (60, 0)), path((42, 2), (60, 2)), path((60, -8), (60, 0), (60, 2)),
        path((30, -5), (30, -8)),
        path((10, -8), (10, -35)),                                   # passes over the underpass
        path((0, -25), (20, -25)),                                   # the underpass
        path((-20, -8), (-20, -25), (0, -25)), path((20, -25), (50, -25), (50, -8)),
    ]
    return world


ISLAND = path((100, 100), (110, 100))


def write_gpkg(path: Path, building: str, label: str, features, epsg: dict, template=TEMPLATE) -> None:
    ds = ogr.GetDriverByName("GPKG").CreateDataSource(str(path))
    for name, (gtype, fields) in template.items():
        srs = osr.SpatialReference()
        srs.ImportFromEPSG(epsg.get(name, 32617))
        lyr = ds.CreateLayer(name, srs, gtype)
        for f, t in fields.items():
            lyr.CreateField(ogr.FieldDefn(f, t))
        for layer, wkt, attrs in features:
            if layer != name:
                continue
            feat = ogr.Feature(lyr.GetLayerDefn())
            for k, v in (({"building": building, "floor_label": label} if "building" in fields else {}) | attrs).items():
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
    stems = [s for s in world if s != "OUTDOOR"]
    floors = [{"building": s.split("_")[0], "floor_label": s.split("_")[1], "level": str((levels or {}).get(s, 2)),
               "floor_height_m": "4.0", "floorplan_file": f"{s}.png", "notes": ""} for s in stems if s not in drop_floors]
    write_csv(root / "map/floors.csv", floors + [r | {"floorplan_file": f"{r['building']}_{r['floor_label']}.png", "notes": ""} for r in extra_floors])
    write_csv(root / "map/buildings.csv", [{"building_id": b, "name": n} for b, n in (BUILDINGS if buildings is None else buildings).items()])
    for stem in stems:
        write_gpkg(root / f"map/gpkg/{stem}.gpkg", *stem.split("_"), world[stem], (epsg or {}).get(stem, {}))
        write_raster(root / f"map/plans/warped/{stem}.tif", stem in rotated)
    if "OUTDOOR" in world:
        write_gpkg(root / "map/gpkg/OUTDOOR.gpkg", "OUTDOOR", "OUT", world["OUTDOOR"], (epsg or {}).get("OUTDOOR", {}), OUTDOOR_TEMPLATE)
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


def multi_floor() -> dict[str, list]:
    """IOPE-2's multi-floor world: Dow 1-5 joined by a stair and an elevator, GGBL 2 across a doorway from Dow 2.

    Stair landings alternate between x = 40 (odd floors) and x = 37 (even floors), so every flight has 3 m of
    horizontal length; the elevator lands at (0, 0) on every floor, so its edges have none. Dow 4's stairwell door
    is exit-only (no re-entry). Dow 5 reaches its stair by a 60 m public loop; the straight 40 m corridor is private,
    with private room 505 on it, cut off from public space. Dow 3 has two parallel hallways between x = 10 and 30.
    GGBL 2: side corridor y = 10 reached through a 0.8 m doorway at x = 60 or a stepped hallway at x = 80 (room 2201);
    room 2301 behind a doorway at x = 85 that is both 0.8 m and stepped; an exit-only entrance at (70, -10).

    Hand-worked costs in ms: corridor pieces at 1.3 m/s, each rounded up on its own; transitions per 4.8.1.
      DOW-101 -> DOW-201    stair: 20 m 15385 + enter 5000 + 2 half-levels up 15000 + 3 m flight 2308 + 17 m 13077
                            = 50770 (elevator: 15385 + 40000 + 5000 + 15385 = 75770)
      DOW-101 -> DOW-501    elevator: 20 m 15385 + enter 40000 + 8 half-levels 20000 + 30 m loop piece 23077 = 98462
                            (stair: 15385 + 5000 + 4 x (15000 + 2308) + 23077 = 112694): at 4 floors up the
                            elevator wins, the 4.8.1 crossover
      DOW-301 -> DOW-302    5 m 3847 + straight 20 m 15385 + 5 m 3847 = 23079 (bent 22.361 m: 3847 + 17201 + 3847
                            = 24895)
      DOW-201 -> GGBL-2201  17 m 13077 + 13 m 10000 + 2500 + 0.5 m crossing 385 + 2500 + 9.5 m 7308 + 2 m doorway 1539
                            + 8 m 6154 + 10 m 7693 = 51156
    """
    def dow(k: int) -> list:
        stair = vert(40 if k % 2 else 37, 0, "DOW-STAIR-1", "stair", no_reentry="yes" if k == 4 else "no")
        return [vert(0, 0, "DOW-ELEV-1", "elevator"), stair]

    return {
        "DOW_1": [hall((0, 0), (40, 0)), room(20, 0, "101"), *dow(1)],
        "DOW_2": [hall((0, 0), (50, 0)), room(20, 0, "201"), conn(50, 0, "DOW2-GGBL2"), *dow(2)],
        "DOW_3": [hall((0, 0), (40, 0)), hall((10, 0), (20, 5), (30, 0)), room(5, 0, "301"), room(35, 0, "302"), *dow(3)],
        "DOW_4": [hall((0, 0), (40, 0)), room(20, 0, "401"), *dow(4)],
        "DOW_5": [hall((0, 0), (0, 10), (40, 10), (40, 0)), hall((0, 0), (40, 0), access="private"), room(20, 10, "501"),
                  room(20, 0, "505"), *dow(5)],
        "GGBL_2": [hall((50.5, 0), (90, 0)), conn(50.5, 0, "DOW2-GGBL2"), entrance(90, 0, "GGBL-E-MAIN"),
                   hall((70, 0), (70, -10)), entrance(70, -10, "GGBL-E-EXIT", exit_only="yes"),
                   hall((60, 0), (60, 2), min_clear_width_m=0.8), hall((60, 2), (60, 10)), hall((60, 10), (80, 10)),
                   hall((80, 10), (80, 0), step_free="no"), room(70, 10, "2201"),
                   hall((85, 0), (85, 2), min_clear_width_m=0.8, step_free="no"), hall((85, 2), (85, 8)),
                   room(85, 8, "2301")],
    }


def write_multi_floor(root: Path) -> Path:
    """Writes the world under `root` and builds it; the package lands at root/build/a2b_map.sqlite."""
    write_root(root, multi_floor(), levels={f"DOW_{k}": k for k in range(1, 6)} | {"GGBL_2": 2})
    report = run(root)
    if report.problems:
        raise SystemExit("\n".join(map(str, report.problems)))
    return root / "build/a2b_map.sqlite"


if __name__ == "__main__":  # cd tools/convert && PYTHONPATH=.:tests python -m fixtures.make_fixtures [multi_floor DIR]
    import sys
    if sys.argv[1:2] == ["multi_floor"]:
        print(write_multi_floor(Path(sys.argv[2]).resolve()))
    else:
        make_checksum_vector(Path(__file__).parents[1] / "vectors/checksum_v1.sqlite")

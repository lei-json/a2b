"""Prepares map/a2b_tracing.qgz for tracing, so no layer is added, renamed or styled by hand. Run with QGIS closed:
    conda run -n a2b python tools/qgis/project.py setup            every floor in floors.csv, its image, the footprints, the destination pins
    conda run -n a2b python tools/qgis/project.py focus EECS 2     before tracing a floor
    conda run -n a2b python tools/qgis/project.py park EECS 2      to take an unfinished floor out of the build
setup puts untraced floors in map/gpkg/untraced/, which the converter does not read, because it rejects a floor with no
hallways (R1). focus moves that floor into map/gpkg/, where the build sees it.
"""
import copy
import csv
import sqlite3
import subprocess
import sys
import uuid
import xml.etree.ElementTree as ET
import zipfile
from contextlib import closing
from pathlib import Path

from osgeo import ogr

import new_floor

ogr.UseExceptions()
MAP = new_floor.GPKG.parent
PROJECT, UNTRACED = MAP / "a2b_tracing.qgz", new_floor.GPKG / "untraced"
TABLES = ("connectors", "entrances", "hallways", "rooms", "vertical", "vertical_draft")
# The floor file's own form settings replace the cloned layer's.
FORM = ("fieldConfiguration", "defaults", "constraints", "constraintExpressions", "reuseLastValuePolicy")
FOOTPRINT_OSM_ID = {"BBB": "82246736", "EECS": "242379149"}
OUTDOOR_DEFAULTS = {"building": "'OUTDOOR'", "floor_label": "'OUT'", "kind": "'outdoor'", "access": "'public'"}


def read_project() -> tuple[ET.Element, dict[str, bytes], str]:
    with zipfile.ZipFile(PROJECT) as archive:
        members = {name: archive.read(name) for name in archive.namelist()}
    name = next(name for name in members if name.endswith(".qgs"))
    return ET.fromstring(members[name]), members, name


def write_project(root: ET.Element, members: dict[str, bytes], name: str) -> None:
    """Written beside the project and renamed over it, so a failed run leaves the old one whole."""
    text = "<!DOCTYPE qgis PUBLIC 'http://mrcc.com/qgis.dtd' 'SYSTEM'>\n" + ET.tostring(root, encoding="unicode")
    staged = PROJECT.with_suffix(".qgz.tmp")
    with zipfile.ZipFile(staged, "w", zipfile.ZIP_DEFLATED) as archive:
        for member, data in (members | {name: text.encode()}).items():
            archive.writestr(member, data)
    staged.replace(PROJECT)


def layers(root: ET.Element) -> dict[str, ET.Element]:
    return {layer.findtext("layername"): layer for layer in root.iterfind("projectlayers/maplayer")}


def source(path: Path, table: str) -> str:
    return f"./{path.relative_to(MAP).as_posix()}|layername={table}"


def floor_path(building: str, label: str) -> Path:
    path = new_floor.GPKG / f"{building}_{label}.gpkg"
    return path if path.exists() else UNTRACED / path.name


def add_group(root: ET.Element, building: str, label: str) -> None:
    path, prefix = floor_path(building, label), f"{building}{label}"
    with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True)) as con:
        styles = {table: ET.fromstring(qml) for table, qml in con.execute("SELECT f_table_name, styleQML FROM layer_styles")}
    traced, tree = layers(root), root.find("layer-tree-group")
    group = ET.Element("layer-tree-group", {"checked": "Qt::Unchecked", "expanded": "0", "groupLayer": "",
                                            "name": f"{building}_{label}", "wms-group-request-mode": "Normal"})
    ET.SubElement(ET.SubElement(group, "customproperties"), "Option")
    for table in TABLES:
        # GGBL 1 carries the room labels and the 1 m warning ring, whose rule names its hallway layer.
        layer = ET.fromstring(ET.tostring(traced[f"GGBL1_{table}"], encoding="unicode").replace("GGBL1_", f"{prefix}_"))
        layer_id = f"{table}_{str(uuid.uuid4()).replace('-', '_')}"
        layer.find("id").text, layer.find("datasource").text = layer_id, source(path, table)
        layer.set("readOnly", "1")
        for stale in ("extent", "wgs84extent"):
            if (element := layer.find(stale)) is not None:
                layer.remove(element)
        for section in FORM:
            old, new = layer.find(section), styles[table].find(section)
            position = list(layer).index(old)
            layer.remove(old)
            layer.insert(position, copy.deepcopy(new))
        root.find("projectlayers").append(layer)
        node = ET.SubElement(group, "layer-tree-layer", {
            "checked": "Qt::Checked", "expanded": "0", "id": layer_id, "legend_exp": "", "legend_split_behavior": "0",
            "name": f"{prefix}_{table}", "patch_size": "-1,-1", "providerKey": "ogr", "source": source(path, table)})
        ET.SubElement(ET.SubElement(node, "customproperties"), "Option")
        ET.SubElement(root.find("snapping-settings/individual-layer-settings"), "layer-setting", {
            "enabled": "0", "id": layer_id, "maxScale": "0", "minScale": "0", "tolerance": "0.5", "type": "3", "units": "2"})
    tree.insert(1 + max(i for i, child in enumerate(tree) if child.tag == "layer-tree-group"), group)


def add_image(root: ET.Element, building: str, label: str) -> None:
    """The floor's clipped image, styled as GGBL 1's and kept last in its group, so focus shows and hides them together."""
    floor, tree = f"{building}_{label}", root.find("layer-tree-group")
    group = next(group for group in tree.iterfind("layer-tree-group") if group.get("name") == floor)
    datasource = f"./plans/warped/{floor}.tif"
    # The first two floors' images stay where the project has them.
    if floor in ("GGBL_1", "DOW_2") or not (MAP / datasource).exists() or floor in {node.get("name") for node in group}:
        return
    if (layer := layers(root).get(floor)) is None:
        layer = copy.deepcopy(layers(root)["GGBL_1"])
        layer.find("id").text = f"{floor}_{str(uuid.uuid4()).replace('-', '_')}"
        layer.find("datasource").text, layer.find("layername").text = datasource, floor
        for stale in ("extent", "wgs84extent"):
            layer.remove(layer.find(stale))
        root.find("projectlayers").append(layer)
    layer.find("pipe/rasterrenderer").set("opacity", "0.6")
    for node in tree.findall("layer-tree-layer"):
        if node.get("id") == layer.findtext("id"):
            tree.remove(node)
    node = ET.SubElement(group, "layer-tree-layer", {
        "checked": "Qt::Checked", "expanded": "0", "id": layer.findtext("id"), "legend_exp": "", "legend_split_behavior": "0",
        "name": floor, "patch_size": "-1,-1", "providerKey": "gdal", "source": datasource})
    ET.SubElement(ET.SubElement(node, "customproperties"), "Option")


def add_footprints() -> None:
    osm = ogr.Open(str(MAP / "plans/osm_buildings.gpkg"))
    outlines = {feature["osm_id"]: feature.GetGeometryRef().GetGeometryRef(0).Clone() for feature in osm.GetLayer("building")
                if feature["osm_id"] in FOOTPRINT_OSM_ID.values()}
    outdoor = ogr.Open(str(new_floor.GPKG / "OUTDOOR.gpkg"), 1)
    footprints = outdoor.GetLayer("footprints")
    present = {feature["building_code"] for feature in footprints}
    for code, osm_id in FOOTPRINT_OSM_ID.items():
        if code not in present:
            feature = ogr.Feature(footprints.GetLayerDefn())
            feature["building_code"] = code
            feature.SetGeometry(outlines[osm_id])
            footprints.CreateFeature(feature)
    outdoor.Close()


def add_destinations(root: ET.Element) -> None:
    """CX-A2 pins: one per building without an indoor map, at the main door its route ends at (plan 5.3)."""
    outdoor = ogr.Open(str(new_floor.GPKG / "OUTDOOR.gpkg"), 1)
    if outdoor.GetLayerByName("destinations") is None:
        pins = outdoor.CreateLayer("destinations", outdoor.GetLayer("footprints").GetSpatialRef(), ogr.wkbPoint,
                                   ["FID=fid"])
        code = ogr.FieldDefn("building_code", ogr.OFTString)
        code.SetWidth(10)
        # Enforced in the file, not only the form: R24 allows one pin per building, and an unnamed pin is useless.
        code.SetNullable(False)
        code.SetUnique(True)
        pins.CreateField(code)
    outdoor.Close()
    traced = layers(root)
    if "OUTDOOR — destinations" in traced:
        return
    footprints = traced["OUTDOOR — footprints"]
    # The footprints layer has the same two fields; the entrance marker and room labels supply point styling.
    layer = copy.deepcopy(footprints)
    layer_id = f"destinations_{str(uuid.uuid4()).replace('-', '_')}"
    layer.attrib |= {"geometry": "Point", "wkbType": "Point", "labelsEnabled": "1", "readOnly": "0"}
    layer.find("id").text, layer.find("layername").text = layer_id, "OUTDOOR — destinations"
    layer.find("datasource").text = source(new_floor.GPKG / "OUTDOOR.gpkg", "destinations")
    for stale in ("extent", "wgs84extent"):
        layer.remove(layer.find(stale))
    position = list(layer).index(layer.find("renderer-v2"))
    layer.remove(layer.find("renderer-v2"))
    renderer = copy.deepcopy(traced["GGBL1_entrances"].find("renderer-v2"))
    for option in renderer.iter("Option"):
        match option.get("name"):
            case "name" if option.get("value") == "circle": option.set("value", "star")
            case "size": option.set("value", "4")
            case "color": option.set("value", "227,26,28,255,rgb:0.8901961,0.1019608,0.1098039,1")
    labeling = copy.deepcopy(traced["GGBL1_rooms"].find("labeling"))
    labeling.find(".//text-style").set("fieldName", "building_code")
    layer.insert(position, renderer)
    layer.insert(position + 2, labeling)
    widget = next(field for field in layer.iterfind("fieldConfiguration/field")
                  if field.get("name") == "building_code").find("editWidget")
    widget.set("type", "ValueRelation")
    config = widget.find("config/Option")
    config.set("type", "Map")
    for name, kind, value in (("AllowMulti", "bool", "false"), ("AllowNull", "bool", "false"),
                              ("FilterExpression", "QString", ""), ("Key", "QString", "building_code"),
                              ("Layer", "QString", footprints.findtext("id")),
                              ("LayerName", "QString", "OUTDOOR — footprints"),
                              ("LayerProviderName", "QString", "ogr"),
                              ("LayerSource", "QString", footprints.findtext("datasource")),
                              ("NofColumns", "int", "1"), ("OrderByValue", "bool", "true"),
                              ("UseCompleter", "bool", "false"), ("Value", "QString", "building_code")):
        ET.SubElement(config, "Option", {"name": name, "type": kind, "value": value})
    next(constraint for constraint in layer.iterfind("constraints/constraint")
         if constraint.get("field") == "building_code").attrib |= {
        "constraints": "3", "notnull_strength": "1", "unique_strength": "1"}
    root.find("projectlayers").append(layer)
    tree = root.find("layer-tree-group")
    above = next(i for i, node in enumerate(tree) if node.get("id") == footprints.findtext("id"))
    node = ET.Element("layer-tree-layer", {
        "checked": "Qt::Checked", "expanded": "0", "id": layer_id, "legend_exp": "", "legend_split_behavior": "0",
        "name": "OUTDOOR — destinations", "patch_size": "-1,-1", "providerKey": "ogr",
        "source": layer.find("datasource").text})
    ET.SubElement(ET.SubElement(node, "customproperties"), "Option")
    tree.insert(above, node)
    ET.SubElement(root.find("snapping-settings/individual-layer-settings"), "layer-setting", {
        "enabled": "0", "id": layer_id, "maxScale": "0", "minScale": "0", "tolerance": "0.5", "type": "3", "units": "2"})


def setup(root: ET.Element) -> None:
    UNTRACED.mkdir(exist_ok=True)
    groups = {group.get("name") for group in root.iterfind("layer-tree-group/layer-tree-group")}
    with (MAP / "floors.csv").open(newline="") as file:
        floors = [(row["building"], row["floor_label"]) for row in csv.DictReader(file)]
    for building, label in floors:
        if not (path := floor_path(building, label)).exists():
            new_floor.create(path, building, label)
        if f"{building}_{label}" not in groups:
            add_group(root, building, label)
        add_image(root, building, label)
    for default in layers(root)["OUTDOOR — hallways"].iterfind("defaults/default"):
        if default.get("field") in OUTDOOR_DEFAULTS:
            default.set("expression", OUTDOOR_DEFAULTS[default.get("field")])
    add_footprints()
    add_destinations(root)


def repoint(root: ET.Element, prefix: str, path: Path) -> None:
    for name, layer in layers(root).items():
        if name.startswith(prefix):
            layer.find("datasource").text = source(path, name.partition("_")[2])
    for node in root.iter("layer-tree-layer"):
        if node.get("name").startswith(prefix):
            node.set("source", source(path, node.get("name").partition("_")[2]))


def park(root: ET.Element, building: str, label: str) -> None:
    """Back to untraced/, so the build skips a floor that is empty or out of scope; its layers stay, read-only."""
    floor, prefix = f"{building}_{label}", f"{building}{label}_"
    path, parked = new_floor.GPKG / f"{floor}.gpkg", UNTRACED / f"{floor}.gpkg"
    if not path.exists():
        sys.exit(f"{path} does not exist")
    if parked.exists() or any(path.with_name(path.name + suffix).exists() for suffix in ("-wal", "-shm")):
        sys.exit(f"{parked} exists, or {path.name} has an unsaved -wal/-shm beside it")
    path.rename(parked)
    repoint(root, prefix, parked)
    for name, layer in layers(root).items():
        if name.startswith(prefix) and layer.get("type") == "vector":
            layer.set("readOnly", "1")


def focus(root: ET.Element, building: str, label: str) -> None:
    """This floor is editable, visible and the only snap target (4.2.3); every other floor and OUTDOOR is read-only."""
    floor, prefix = f"{building}_{label}", f"{building}{label}_"
    if not any(group.get("name") == floor for group in root.iterfind("layer-tree-group/layer-tree-group")):
        sys.exit(f"{floor} is not in the project: run setup")
    path = new_floor.GPKG / f"{floor}.gpkg"
    if not path.exists():
        floor_path(building, label).rename(path)
    repoint(root, prefix, path)
    for name, layer in layers(root).items():
        if layer.get("type") == "vector" and (name.partition("_")[2] in TABLES or name.startswith("OUTDOOR")):
            layer.set("readOnly", str(int(not name.startswith(prefix))))
    for group in root.iterfind("layer-tree-group/layer-tree-group"):
        group.set("checked", "Qt::Checked" if group.get("name") == floor else "Qt::Unchecked")
        group.set("expanded", str(int(group.get("name") == floor)))
    hallways = layers(root)[f"{prefix}hallways"].findtext("id")
    snapping = root.find("snapping-settings")
    # Advanced configuration, vertex and segment, 0.5 map units.
    snapping.attrib |= {"enabled": "1", "mode": "3", "type": "3", "tolerance": "0.5", "unit": "2", "intersection-snapping": "1"}
    for setting in snapping.iterfind("individual-layer-settings/layer-setting"):
        setting.set("enabled", str(int(setting.get("id") == hallways)))
        if setting.get("id") == hallways:
            setting.attrib |= {"type": "3", "tolerance": "0.5", "units": "2"}


if "qgis-bin.exe" in subprocess.run(["tasklist.exe"], capture_output=True, text=True, errors="replace").stdout:
    sys.exit("QGIS is open; close it first")
root, members, name = read_project()
match sys.argv[1:]:
    case ["setup"]:
        setup(root)
    case ["focus", building, label]:
        focus(root, building, label)
    case ["park", building, label]:
        park(root, building, label)
    case _:
        sys.exit(__doc__)
write_project(root, members, name)
print("done: " + " ".join(sys.argv[1:]))

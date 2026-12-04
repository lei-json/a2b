"""Creates map/gpkg/<BUILDING>_<label>.gpkg from _TEMPLATE.gpkg with that floor's form defaults stamped into its saved
styles, because setting them by hand is six Attributes Form dialogs per floor. Run with QGIS closed:
    python3 tools/qgis/new_floor.py BBB 1
"""
import shutil
import sqlite3
import sys
import xml.etree.ElementTree as ET
from contextlib import closing
from pathlib import Path

GPKG = Path(__file__).resolve().parents[2] / "map/gpkg"
VLINK_KIND = "CASE WHEN \"vlink_id\" LIKE '%-ELEV-%' THEN 'elevator' WHEN \"vlink_id\" LIKE '%-RAMP-%' THEN 'ramp' ELSE 'stair' END"
VERTICAL = {"kind": VLINK_KIND, "vlink_id": "'{building}-STAIR-'", "access": "'public'", "no_reentry": "'no'"}
# Every default the tracer should see; a template default not listed here is cleared. An id gets only a stem its own
# constraint rejects, so a forgotten suffix cannot be saved.
DEFAULTS = {
    "hallways": {"access": "'public'", "kind": "'corridor'", "step_free": "'yes'"},
    "rooms": {},
    "vertical": VERTICAL,
    "vertical_draft": VERTICAL,
    "connectors": {"access": "'public'"},
    "entrances": {"entrance_id": "'{building}-E-'", "exit_only": "'no'"},
}
# The joins confirmed so far, owning side first (4.2.7); other floors get no default, since a wrong id would look valid.
# GGBL 2 has two: the traced point on Dow's wall (GGBL2-DOW3) is its default, so whoever traces EECS 3 also adds
# GGBL2-EECS3 on GGBL 2 by hand.
CONNECTOR_ID = {("EECS", "2"): "GGBL1-EECS2", ("DOW", "1"): "DOW1-BBB1", ("BBB", "1"): "DOW1-BBB1",
                ("DOW", "3"): "GGBL2-DOW3", ("GGBL", "2"): "GGBL2-DOW3", ("EECS", "3"): "GGBL2-EECS3"}
# Constants, and fields D11 leaves untraced.
HIDDEN = {
    "hallways": {"covered"},
    "rooms": {"space_type", "access"},
    "connectors": {"entry"},
    "entrances": {"entrance_class", "entry"},
}


def stamp(qml: str, layer: str, building: str, label: str) -> str:
    root = ET.fromstring(qml)
    defaults = {"building": f"'{building}'", "floor_label": f"'{label}'"}
    defaults |= {field: text.format(building=building) for field, text in DEFAULTS[layer].items()}
    if layer == "connectors" and (building, label) in CONNECTOR_ID:
        defaults["connector_id"] = f"'{CONNECTOR_ID[building, label]}'"
    for default in root.iterfind("defaults/default"):
        default.set("expression", defaults.get(default.get("field"), ""))
        # The kind follows the id; its constraint below refuses a mismatch.
        default.set("applyOnUpdate", str(int(defaults.get(default.get("field")) == VLINK_KIND)))
    hidden = HIDDEN.get(layer, set())
    for field in root.iterfind("fieldConfiguration/field"):
        if field.get("name") in hidden | {"building", "floor_label"}:
            widget = field.find("editWidget")
            widget.clear()
            widget.set("type", "Hidden")
            ET.SubElement(ET.SubElement(widget, "config"), "Option")
    for constraint in root.iterfind("constraints/constraint"):
        if constraint.get("field") in hidden:
            constraint.attrib |= {"constraints": "0", "notnull_strength": "0", "unique_strength": "0", "exp_strength": "0"}
    for constraint in root.iterfind("constraints/constraint") if VLINK_KIND in DEFAULTS[layer].values() else ():
        if constraint.get("field") == "kind":
            constraint.attrib |= {"constraints": "5", "exp_strength": "1"}
            rule = next(r for r in root.iterfind("constraintExpressions/constraint") if r.get("field") == "kind")
            rule.attrib |= {"exp": f'"kind" = {VLINK_KIND}', "desc": "kind must match the id: STAIR, ELEV or RAMP"}
    # A carried-over value would beat the default: one private corridor would make every later one private.
    for policy in root.iterfind("reuseLastValuePolicy/field"):
        policy.set("reuseLastValuePolicy", "NotAllowed")
    return "<!DOCTYPE qgis PUBLIC 'http://mrcc.com/qgis.dtd' 'SYSTEM'>\n" + ET.tostring(root, encoding="unicode")


def create(target: Path, building: str, label: str) -> None:
    shutil.copyfile(GPKG / "_TEMPLATE.gpkg", target)
    with closing(sqlite3.connect(target)) as con, con:
        for row_id, layer, qml in con.execute("SELECT id, f_table_name, styleQML FROM layer_styles").fetchall():
            con.execute("UPDATE layer_styles SET styleQML = ? WHERE id = ?", (stamp(qml, layer, building, label), row_id))


if __name__ == "__main__":
    floor = sys.argv[1:]
    if (path := GPKG / "{}_{}.gpkg".format(*floor)).exists():
        sys.exit(f"{path.name} already exists")
    create(path, *floor)
    print(f"created {path}")

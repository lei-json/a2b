# VCN-A1 BBB and EECS Graph Construction (plus the remaining GGBL and Dow floors): Implementation Proposal

Fourth draft · Nov 24, 2026 · @James

> **Changes from the first draft.** Confirmed: BBB joins Dow at Dow 1–BBB 1, the 12 new floors match the PNGs, and GGBL 2–EECS 3 is a fourth join. `GGBL1-EECS2` is flat; `GGBL2-EECS3` has a ramp but keeps level 3 for now (3.4). The BBB join is confirmed on BBB 1, with none on BBB 2. `DOW1-BBB1` is the enclosed passage already drawn in `OUTDOOR.gpkg` (3.5). BBB's levels, the order and the connector-id defaults follow from that.

## 1. Scope and definition of done

VCN-A1 adds BBB, EECS and every remaining in-scope floor of GGBL and Dow to the map package, with their connectors, stairs, elevators, entrances and surrounding sidewalks.

**Done when**
1. `build` passes with zero rejections on all floors, so every Graph Construction and CX-1 check holds.
2. Both sides of every connector meet within 1 m (R11).
3. Every public room in all four buildings reaches every other over indoor edges alone, and again over a graph with no connectors, through the outdoor network (two new tests, section 8).
4. Every floor has a second-person review (S2 checklist, section 6.10).
5. `swift test` passes against the new package and the app draws one level at a time (section 9).

**Out of scope:** basements (4.2.8), North Campus building destinations (CX-A2), accessibility survey beyond the required fields, a schema change. Schema v1 and the GeoPackage layers stay exactly as they are.

## 2. What already exists, and what this changes

| Checked in the repo on Nov 24 | Consequence |
|---|---|
| `validate` passes on master with 2 warnings: `GGBL1-EECS2` deferred, `GGBL_1` hallway 47 (W-barrier) | Clean starting point |
| `GGBL_1` already holds the `GGBL1-EECS2` point at `276212.362, 4685872.052` | The moment `EECS_2.gpkg` exists, R5 rejects until EECS has the matching point. Trace it first |
| OSM outlines: BBB–Dow and GGBL–EECS touch (shared walls 14.5 m and 15.0 m). Dow–EECS are 25.9 m apart, BBB–GGBL 66.1 m, BBB–EECS 77.2 m | Both expected joins are **doorways**, which are built. No bridge code is planned. If the site walk finds a bridge or tunnel, R15 rejects it until the D1 chain logic is built, so report it at once |
| `vertical` is empty; landings wait in `vertical_draft`: 6 on Dow 2, 14 on GGBL 1 (D3) | They move to `vertical` when a second floor of that building exists (section 6.7) |
| Dow 2's floorplan shows no door into BBB | Consistent with the confirmed join, Dow 1–BBB 1 (`DOW1-BBB1`), so BBB 1 is level 1 |
| Dow and GGBL were georeferenced with **Helmert**: recomputing it reproduces the stored residuals exactly (Dow 0.36–0.73 m, GGBL 0.55–0.92 m). Polynomial 1 would give 0.22–0.28 m | New Dow and GGBL floors must use Helmert too, or they will sit up to 0.9 m off the floors already traced |
| The clip to the OSM outline cut off the west end of Dow 2 (stair 2S04, restroom 2090T), which the plan draws about 3 m inside BBB's outline | Trace anything on a shared wall, above all the BBB doorway, against the unclipped `_full.tif` |
| `_TEMPLATE.gpkg` defaults are stale: `connector_id = 'DOW2-GGBL1'`, `space_type = 'classroom'`, `entrance_class = 'main'`, `entry = 'open'`, some of them required | `new_floor.py` fixes each copy (section 4) |
| `floors.csv` and `buildings.csv` have no newline at the end | Add one before appending, or the first new row joins the last line |
| `ACCEPTED_BUILDING_NAMES` (`write.py`) lists only DOW and GGBL | Without BBB and EECS entries, "BBB 1670" finds nothing. A test build gave EECS 2311 the bare alias `2311` only |
| `MapCanvas` draws every floorplan at once; `TripModel.swift:209` offers only GG Brown as a building | The app breaks visually as soon as two floors stack. Section 9 must land with the first stacked floor |

**Tested compatibility.** On a scratch copy of the real map, `new_floor.py` plus a few features produced: EECS 2 joined at the doorway (full build passes, `join_type = doorway`, level 2), and Dow 3 joined by stair 1 and elevator 2 promoted from the drafts (full build passes, elevator step-free, stair not). The expected failures also fired: R5 (no EECS connector point), R23 (no footprint), R22 (entrance with no outdoor line), R6 (lone landing), R1 (empty floor file), R18 (floor not linked).

**Not tested:** the stamped forms inside QGIS. This laptop's Application Control policy blocks PyQGIS, so section 6.2 starts with a 5-minute smoke test. The same policy may block the QuickOSM plugin (fallback in section 7.2).

## 3. Floors, levels and order

### 3.1 Floor list

BBB 1–4, Dow 1–3, GGBL 1–3 and EECS 1–4: 14 floors, 12 of them new (confirmed against the PNGs).

Levels follow from the joins: Dow 2 = GGBL 1 = EECS 2 = level 2, and Dow 1 = BBB 1 = level 1. Append to `map/floors.csv` after adding the missing newline. 4.0 m is the same placeholder height as today.

```csv
DOW,1,1,4.0,DOW_1.png,doorway join to BBB 1 (DOW1-BBB1)
DOW,3,3,4.0,DOW_3.png,
GGBL,2,3,4.0,GGBL_2.png,doorway join to EECS 3 (GGBL2-EECS3)
GGBL,3,4,4.0,GGBL_3.png,
EECS,1,1,4.0,EECS_1.png,
EECS,2,2,4.0,EECS_2.png,doorway join to GGBL 1 (GGBL1-EECS2)
EECS,3,3,4.0,EECS_3.png,
EECS,4,4,4.0,EECS_4.png,
BBB,1,1,4.0,BBB_1.png,
BBB,2,2,4.0,BBB_2.png,
BBB,3,3,4.0,BBB_3.png,
BBB,4,4,4.0,BBB_4.png,
```

These assume one level per floor label, with no mezzanine or split-level floor. `map/buildings.csv` gains:

```csv
BBB,Bob and Betty Beyster Building
EECS,Electrical Engineering and Computer Science Building
```

Rows without a floor file are ignored, so all of them can go in on day one. No floor in scope sits below level 1, so the Oct 26 renumbering worry (4.11) goes away once the walk confirms that Dow 1, BBB 1 or EECS 1 has a street-level entrance (4.2.8).

### 3.2 Site walk (before tracing; about 2 h)

- [ ] The BBB–Dow passage (3.5): the Dow doorway's position, each outer door, and where the steps on its south side are
- [ ] Any join beyond the four known (`DOW2-GGBL1`, `GGBL1-EECS2`, `GGBL2-EECS3`, `DOW1-BBB1`). One between two different levels is allowed by 4.2.8 but rejected by R10, so report it first. A second doorway between the same two floors gets the suffix `-B`
- [ ] The `GGBL2-EECS3` ramp: length and rise, so its slope can be compared with 1:12
- [ ] Posted floor label of every floor; Dow 1's street-level entrance
- [ ] Every public exterior door: side of the building, step-free or not, exit-only or not
- [ ] Every public stair and elevator: which floors it opens onto, doors that lock from the stair side (`no_reentry`)
- [ ] Every indoor step, short stair, ramp steeper than 1:12, and doorway narrower than about 0.9 m
- [ ] Open items from Oct 26: the steps on GGBL hallway 47, floor heights

### 3.3 Order

A new floor must touch the network already built, or R18 rejects it. In this order the build is green after every step:

| # | Floor | Joins through | Level |
|---|---|---|---|
| 1 | EECS 2 | `GGBL1-EECS2` | 2 |
| 2 | Dow 1 | Dow 2 stairs and elevators. Add its `DOW1-BBB1` point now; it waits with W-deferred (D12) | 1 |
| 3 | BBB 1 | `DOW1-BBB1`, with its entrances and the passage moved indoors (3.5) | 1 |
| 4 | Dow 3 | Dow 2 stairs and elevators | 3 |
| 5 | BBB 2, 3, 4 | BBB stairs and elevators | 2, 3, 4 |
| 6 | EECS 1, 3, 4 | EECS stairs and elevators. EECS 3's `GGBL2-EECS3` point waits with W-deferred | 1, 3, 4 |
| 7 | GGBL 2, 3 | GGBL stairs and elevators, and `GGBL2-EECS3` | 3, 4 |

If time runs out, stop after any row: what is traced still ships. Rows 1–3 connect all four buildings, so they come first. Rough estimate: 2–4 h per floor plus 30–60 min to georeference, and half a day outdoors. That is tight against the Dec 4 feature-complete target, so split floors across the team.

**Branching.** One tracer per floor file, claimed first. `OUTDOOR.gpkg` and `a2b_tracing.qgz` are binary and have one editor each, the Map lead; everyone else runs `git restore map/a2b_tracing.qgz` before committing. Close QGIS before every commit and build. An empty floor file fails R1, so create each one when its tracing starts and commit it when it validates.

### 3.4 `GGBL1-EECS2` and `GGBL2-EECS3`

Both join floors with different *labels* on one *level* (2 and 3), as at `DOW2-GGBL1`, so R10 passes and no code changes. Tested on a copy of the real map: both build as doorways.

- **`GGBL1-EECS2`** is flat: `step_free = yes`, as `GGBL_1`'s existing point says.
- **`GGBL2-EECS3`** has a ramp on the EECS side (`RAMP UP` north of corridor 30C0 on `EECS_3.png`, about 12 m). Both floors keep level 3 for now. Trace the ramp as its own `corridor` hallway piece ending at its top and bottom, never as a `vertical` point. Measure the slope: `step_free = no` if it is steeper than 1:12, otherwise `yes`. At `no` it warns W-barrier because it is over 2 m, which is expected. The connector's own `step_free` is about the doorway alone. The steps beside the ramp go into room 3000, so they are not traced.

### 3.5 `DOW1-BBB1`: the enclosed passage

The passage is inside BBB's outline, against Dow's wall. It is enclosed, but `OUTDOOR.gpkg` holds it as six covered outdoor lines from OSM: 120, 133 and 141–144. Left there, routes would count an indoor walk as outdoors. Move it indoors:

1. **Trace it in `BBB_1`, not `DOW_1`,** as ordinary `corridor` hallways. Its outer doors are on BBB's outline but 4–8 m from Dow's, so R23 would reject them as Dow entrances. Never use `kind = connector` (R15).
2. **The doorway is at Dow's wall,** near `276110.97, 4685859.64` (where line 144 ends). Take the exact spot from Dow 1's `_full.tif`. One `DOW1-BBB1` point per building, as in 6.6.
3. **Outer doors.** Trace each public door as an entrance. The OSM lines suggest three:

   | Suggested id | Outline crossing | Outdoor line that continues outside |
   |---|---|---|
   | `BBB-E-NORTH-1` | `276105.025, 4685871.182` | 134 |
   | `BBB-E-NORTH-2` | `276107.581, 4685871.089` | 132 |
   | `BBB-E-SOUTH-1` | `276105.060, 4685845.136` | 119 |

   Place the entrance at the real door, then move that outdoor line's end onto it with the Vertex Tool (section 7.4 settings).
4. **Line 133 is marked not step-free** for its whole 13 m. Find the actual steps: trace only those as a short `step_free = no` piece (D13). If they are really a stair between two floors, use a `vertical` link instead.
5. **Delete the six outdoor lines in the same commit** as `BBB_1` and the entrances.

**Tested on a copy of the real map:** deleting the six lines leaves today's package building. With them redrawn as BBB 1 hallways, the three entrances above and the Dow doorway, the full build passes, the doorway gap is accepted and the BBB W-inside warnings are gone.

**Routes that change on purpose:** walking north–south through the passage now passes two doors (10 s each) and counts as indoors. It is also no longer available to outdoor-only searches.

## 4. Defaults

### 4.1 What you still type

| Layer | Filled in for you | You type |
|---|---|---|
| `hallways` | building, floor_label, access `public`, kind `corridor`, step_free `yes` | **Nothing** (press Enter). Change access, kind or step_free for exceptions |
| `rooms` | building, floor_label | room_number; suite_members if any |
| `vertical`, `vertical_draft` | building, floor_label, access `public`, no_reentry `no`, vlink_id stem `BBB-STAIR-`, kind (follows the id) | The stair number. For an elevator, change `STAIR` to `ELEV` |
| `connectors` | building, floor_label, access `public`, connector_id on floors with a known join (EECS 2 and 3, GGBL 2, Dow 1, BBB 1) | step_free |
| `entrances` | building, floor_label, exit_only `no`, id stem `BBB-E-` | Side and number (`SOUTH-1`), step_free |
| OUTDOOR `hallways` | building, floor_label, kind, access (section 7.1) | covered, step_free |

Hidden because D11 leaves them untraced or they never change on a floor: building, floor_label, space_type, room access, entrance_class, entry, indoor covered. `width_m`, `min_clear_width_m` and `name` stay empty, as on Dow 2 and GGBL 1 (the tool uses 2.5 m; empty clear width means not surveyed).

**Left without a default on purpose:**
- **`step_free` on entrances and connectors.** A default would let an unchecked door count as step-free, and R1 exists to prevent that. It is one click on roughly 20 features.
- **`room_number`, and `connector_id` on floors with no known join.** A wrong guess would be a valid value.
- Id stems are safe because the form's own constraint rejects a stem with no suffix.

**One change to the old conventions:** "Reuse last entered value" was on for access and kind. It is now off, because a carried-over value beats the default: one private corridor would silently make every later one private.

### 4.2 `tools/qgis/new_floor.py`

Doing this by hand is six Attributes Form dialogs per floor. This script copies the template and edits the copy's saved styles. It needs only the Python standard library, refuses to overwrite a file, and never touches `_TEMPLATE.gpkg`, `DOW_2` or `GGBL_1`.

```python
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
CONNECTOR_ID = {("EECS", "2"): "GGBL1-EECS2", ("DOW", "1"): "DOW1-BBB1", ("BBB", "1"): "DOW1-BBB1",
                ("EECS", "3"): "GGBL2-EECS3", ("GGBL", "2"): "GGBL2-EECS3"}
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


building, label = sys.argv[1:]
target = GPKG / f"{building}_{label}.gpkg"
if target.exists():
    sys.exit(f"{target.name} already exists")
shutil.copyfile(GPKG / "_TEMPLATE.gpkg", target)
with closing(sqlite3.connect(target)) as con, con:
    for row_id, layer, qml in con.execute("SELECT id, f_table_name, styleQML FROM layer_styles").fetchall():
        con.execute("UPDATE layer_styles SET styleQML = ? WHERE id = ?", (stamp(qml, layer, building, label), row_id))
print(f"created {target}")
```

## 5. Conventions to keep

From proposal 4.2, the VCN-1–3 plan (D1–D13) and the two traced floors:

- **CRS** EPSG:32617 everywhere; one floor per file, `<BUILDING>_<label>.gpkg` (D10).
- **Hallways first.** Centre lines, a vertex only at bends, a **shared vertex at every junction**. Lobbies get 2–4 natural paths. Never draw through a room.
- **Barriers are short features.** End the line at the step, short stair or steep ramp, trace it as its own piece with `step_free = no`, and continue with a new line. A few steps within one floor are never a `vertical` point (D13). A doorway under about 0.9 m gets its own piece from 0.5 m before to 0.5 m after, with `min_clear_width_m`. Keep barrier pieces under 2 m (W-barrier).
- **Private space.** A corridor serving only private space is drawn `access = private`; rooms on it become private by themselves. Private stairs, shafts and mechanical rooms are not drawn. **So do not promote the private drafts `GGBL-ELEV-6` and `GGBL-STAIR-12`.**
- **Points sit on a hallway line of their own floor** (within 1 m; snap to segment). One point per room, outside its main door.
- **Rooms not traced** on the existing floors, so not here either: corridors (`2C01`), stairs (`2S01`), elevators (`2E01`), shafts (`2V01`), restrooms (`2054T`), janitor (`2002J`) and mechanical (`2080M`) rooms.
- **Suite rooms** get no point. List them on the parent: `2105A;2105B`, no trailing semicolon.
- **vlink_id uses the plan's own number:** `2S04` on Dow 2 is `DOW-STAIR-4`, `2E01` is `DOW-ELEV-1`. The same shaft has the same id on every floor. Check by position, not only by number.
- **entrance_id:** `<BUILDING>-E-<SIDE>-<n>`, upper case (`GGBL-E-SOUTH-2`). Public doors only; fire, service and loading doors are left out. `step_free` describes the door alone.
- **connector_id:** owning side first, identical on both points. The EECS side is `GGBL1-EECS2`, not the reverse. The others are `GGBL2-EECS3` and `DOW1-BBB1`, the same on both sides.
- **Doors aren't drawn**, and card-access doors count as open.

## 6. QGIS step by step: indoor floors

QGIS 4.2 (4.2.3 is installed). Open `C:\Users\james\a2b\map\a2b_tracing.qgz` from the Windows drive, never through `\\wsl.localhost`.

### 6.1 Project check (once, 10 min)

1. **Project ▸ Properties ▸ General:** set Ellipsoid to **None / Planimetric** (the saved project has EPSG:7030, so Measure does not read flat UTM metres). CRS tab: EPSG:32617. Save paths: Relative.
2. **Settings ▸ Options ▸ Digitizing:** leave **Suppress attribute form pop-up** unchecked. Vertex markers: **Cross**, shown on all layers. Geometry validation: QGIS.
3. `DOW2_connectors` appears twice in the Layers panel. Remove one.
4. The Dow 2 and GGBL 1 layers are read-only, and snapping is still set for CX-1 (12 pixels, GGBL entrances and outdoor paths). Section 6.4 resets it.
5. Save.

### 6.2 Smoke test (once, 5 min)

1. Close QGIS. In WSL, from the repo: `python3 tools/qgis/new_floor.py EECS 2`.
2. Open QGIS, add `EECS_2.gpkg` (section 6.4, steps 1–2), toggle editing and test each form:
   - Hallway: the form opens with public, corridor, yes. Enter saves it.
   - Vertical: the form shows `EECS-STAIR-`. OK is refused until you add a number. Change it to `EECS-ELEV-1`: kind turns to `elevator` (if it does not turn by itself, set it; the constraint refuses a mismatch).
   - Entrance: `EECS-E-` is refused until finished, and step_free is empty.
   - Room: only room_number, display_name, aliases and suite_members show.
   - In the attribute table, building and floor_label are filled.
3. Discard the edits. If a form is wrong, fix it in Layer Properties ▸ Attributes Form, then **Style ▸ Save as Default ▸ Datasource Database**, and report it so the script is corrected before the next floor.

### 6.3 Georeference one floor (30–60 min)

1. Copy the PNG unchanged to `map/plans/raw/<BUILDING>_<label>.png`.
2. Snapping toolbar: snap to `osm_buildings` **Vertex** only.
3. **Layer ▸ Georeferencer ▸ Open Raster**, choose the PNG.
4. **Control points**
   - **A floor of a building already done:** File ▸ **Load GCP Points**, choose another floor's file (`DOW_2.png.points`, `GGBL_1.png.points`). Map coordinates stay exactly as they are. With **Move GCP Point**, drag each point *on the plan* to the same building corner. If an upper floor is set back and lacks a corner, use one it does show.
   - **First floor of BBB or EECS:** Edit ▸ **Add Point** on 4–6 outer corners, spread out and not in a line, each matched **From Map Canvas** to the snapped OSM corner. Add one **tie point**: the connector doorway, matched to the same doorway on the neighbour. For EECS 2 type the map coordinates `276212.362, 4685872.052`. For BBB 1 use the doorway on Dow 1's `_full.tif` (or, once traced, the coordinates of Dow 1's connector point). Reuse the corner coordinates on later floors; the tie point is for this floor only.
5. **Settings ▸ Transformation Settings**

   | Setting | Value |
   |---|---|
   | Transformation type | **Helmert** (required for Dow and GGBL). BBB and EECS: Polynomial 1 only if Helmert cannot fit good points, and then on all that building's floors. Never Linear, Polynomial 2/3 or Thin Plate Spline |
   | Target CRS | EPSG:32617 |
   | Output | `map/plans/warped/<BUILDING>_<label>_full.tif` |
   | Resampling | Nearest neighbour |
   | Compression | LZW |
   | Use 0 for transparency when needed | checked |
   | Set target resolution | 0.05 and −0.05 |
   | Load in project when done | checked |

6. Residuals in map units: aim for a mean under 0.5 m and nothing over 1.0 m. Dow 2 (mean 0.55) and GGBL 1 (mean 0.73) are above the mean target, so on their other floors expect numbers like theirs. Sanity check: Dest. X about 276,000 and Y about 4,685,900.
7. File ▸ **Save GCP Points As** `map/plans/gcp/<BUILDING>_<label>.png.points`. Then **Start Georeferencing**.
8. **Check stacking.** Set the new raster to 60 % opacity over the floor below. Outer walls, stair shafts and elevator shafts should line up within about 0.5 m. If not, fix the points now.
9. **Clip.** Select the building in `osm_buildings`, then **Raster ▸ Extraction ▸ Clip Raster by Mask Layer**: input the `_full.tif`; mask `osm_buildings` with **Selected features only**; NoData value **0**; **Match the extent to the mask layer** and **Keep resolution of input raster** checked; profile **High Compression** (lossless; GGBL 1 is 23 MB without it); output `map/plans/warped/<BUILDING>_<label>.tif`.
10. Keep `_full` in the project until connectors and shared-wall features are traced, then remove it. Git ignores it.

### 6.4 Add the floor to the project (10 min)

1. Close QGIS, run `python3 tools/qgis/new_floor.py <BUILDING> <label>`, reopen.
2. **Layer ▸ Add Layer ▸ Add Vector Layer**, choose the file, **Select All**, tick **Add layers to a group**. Name the group `BBB_1`. Remove `layer_styles` if it was added.
3. Rename the six layers (F2) to the existing pattern: `BBB1_hallways`, `BBB1_rooms`, `BBB1_vertical`, `BBB1_vertical_draft`, `BBB1_connectors`, `BBB1_entrances`.
4. Add the clipped `.tif` under the group at 60 % opacity.
5. Room labels: right-click `GGBL1_rooms` ▸ Styles ▸ **Copy Style ▸ Labels**, then Paste on the new rooms layer. Do the same with **Symbology** from `GGBL1_vertical` for the red "more than 1 m" ring, and change `GGBL1_hallways` in its rule to the new hallway layer.
6. **Snapping toolbar:** magnet on, **Advanced Configuration**. Only this floor's `hallways` is ticked: **Vertex and Segment, 0.5, meters**. Untick everything else. **Topological Editing** and **Snapping on Intersection** on.
7. **Project ▸ Properties ▸ Data Sources:** every other floor and OUTDOOR is **Read-only**; this floor is not. Save the project.

### 6.5 Hallways

1. Toggle editing on `<floor>_hallways`, **Add Line Feature** (Ctrl+.).
2. Click down the middle of each corridor. Vertex at bends only. Right-click to finish, **Enter** to accept the form.
3. At each junction wait for the purple snap marker, so a vertex is shared.
4. Reach every stair, elevator and entrance. If a landing or door is off to one side, draw a short stub to it.
5. Set the exceptions as you draw: `lobby`, `private`, and barrier pieces with `step_free = no`.
6. **Shortcut for floors with the same layout:** finish one floor, then select its hallways, Ctrl+C, and Ctrl+V into the next floor's hallways. With the pasted lines still selected, open the Field Calculator ▸ **Update existing field** `floor_label` = `'3'`. Then check every line against the new plan, because barriers and private corridors were copied too.
7. Zoom to 1:100 and check every junction shows one marker. Save.

### 6.6 Connector (floors that have one)

1. Draw a stub from the corridor centre line to the doorway threshold. For EECS 2 its end must be exactly `276212.362, 4685872.052`: **View ▸ Panels ▸ Advanced Digitizing**, type x, Enter to lock it, then y. Do not snap to the other building's file.
2. Add one `connectors` point on the stub's end. The id is filled in; set step_free.
3. For `GGBL2-EECS3`, trace EECS 3's point first and type its coordinates for GGBL 2's stub. For `DOW1-BBB1`, place Dow 1's point while tracing Dow 1 and note its coordinates (Identify tool, or `$x`, `$y`). Use them as BBB 1's tie point and as the typed end of BBB 1's stub.

### 6.7 Stairs and elevators

**On the new floor**
1. If a neighbouring floor of the building is traced, select the landings in its `vertical` and `vertical_draft` that also serve this floor, and copy them. Skip private ones.
2. Paste into this floor's `vertical`. Field Calculator, selected features only: `floor_label` = this floor's label. A forgotten update is caught by R17.
3. With the Vertex Tool, snap each point onto this floor's hallway at its door. Set `no_reentry = yes` where the site notes say so.
4. Landings whose only other floors are untraced go in `vertical_draft` (D3). One in `vertical` alone is rejected (R6).

**On the neighbouring floor**

5. Make its `vertical` layer writable. Select in `vertical_draft` with an expression, for example `"vlink_id" IN ('DOW-STAIR-1','DOW-ELEV-2')`, copy, and paste into `vertical`. The note column is dropped, which is fine. Save, then set it read-only again.
6. Leave the drafts in place. The tool ignores them, but **never paste the same id twice** on one floor (R6).

**First floor of a building:** everything goes in `vertical_draft`, and steps 1–5 run when its second floor is traced.

### 6.8 Rooms

Add a point on the hallway outside each main door, snapped to the segment. Type the room number exactly as on the sign, then suite members. Room numbers are unique per building.

### 6.9 Entrances (last, together with section 7.4)

R22 rejects an entrance with no outdoor line, so trace a floor's entrances only when its outdoor lines can be drawn in the same sitting. Put the point just inside the door, on a hallway line, and within 3 m of the building's outline (R23).

### 6.10 Validate and review

1. Close QGIS. `cd tools/convert && conda run -n a2b python -m a2b_convert validate`, fix everything, then `build`. R11, R14, R16 and R18 only run in `build`.
2. Fix W-snap, W-vertex, W-tie and W-cross too. They are nearly always real mistakes indoors.
3. A second person checks against the raw PNG (S2):
   - [ ] Every public room has exactly one point with the right number; suites are on the parent
   - [ ] No missing corridor, no line through a wall
   - [ ] One shared vertex at every junction
   - [ ] Every barrier is its own short piece; no long corridor is `step_free = no`
   - [ ] Every public stair and elevator has the right id here and on the floor above and below
   - [ ] Three edge lengths match Measure within 0.1 m
   - [ ] `step_free` on entrances and connectors matches the site notes
4. Commit the `.gpkg`, raw PNG, `.points`, clipped `.tif` and CSV rows together.

| Rejection | Usual cause |
|---|---|
| R1 no hallway lines | File created before tracing |
| R5 | Other side of the connector missing, or id reversed |
| R6 | Landing on one floor only, or pasted twice |
| R9 | Clipped `.tif` missing or misnamed |
| R11 | Doorway points over 1 m apart: use typed coordinates |
| R17 | Pasted feature kept the old floor_label |
| R18 | Floor not linked, or a missed snap (the message gives the gap) |
| R20, R22 | Outdoor line not snapped to the entrance |
| R23 | Footprint missing, or entrance over 3 m from the outline |

## 7. QGIS step by step: outdoors (Map lead)

Do 7.1–7.2 before the first BBB or EECS entrance. If CX-A2's campus-wide import runs first, skip 7.2 and give its paths inside the 150 m area the full review.

### 7.1 Footprints and defaults (day one)

1. In `osm_buildings` select BBB and EECS. **Vector ▸ Geometry Tools ▸ Multipart to Singleparts** on the selection, then copy and paste into `OUTDOOR — footprints`. Set `building_code` to `BBB` and `EECS`. Neither has holes. A footprint with no floor file is ignored, so this is safe early.
2. `OUTDOOR — hallways` ▸ Properties ▸ Attributes Form ▸ Default value: building `'OUTDOOR'`, floor_label `'OUT'`, kind `'outdoor'`, access `'public'`. **No default for covered or step_free** (4.2.11 requires the walk to fill them). Save the project.
3. Outdoor line 84 runs 5.5 m into EECS's outline and lines 120, 133 and 141–144 into BBB's; they warn (W-inside). Check 84 on site; the BBB warnings go away when the passage moves indoors (3.5).

### 7.2 Import only the new ring

The area grows from 18.8 ha to 25.0 ha. Re-importing all of it would duplicate the 197 reviewed lines.

1. **Buffer** the DOW and GGBL footprints by 150 m, dissolved (old area), and all four footprints the same way (new area). **Vector ▸ Geoprocessing ▸ Difference**: new minus old.
2. **QuickOSM:** key `highway`, values `footway`, `path`, `pedestrian`, `steps`, `cycleway`, extent the ring layer, lines only. Note the date for the commit message. *If QuickOSM is blocked:* run the same query at overpass-turbo.eu, export GeoJSON and drag it in.
3. Delete interiors and private paths:
   ```
   coalesce("indoor", 'no') <> 'no' OR coalesce("level", '0') <> '0'
   OR "foot" IN ('private', 'no')
   OR "access" IN ('private', 'no') AND coalesce("foot", '') NOT IN ('yes', 'designated', 'permissive')
   ```
4. **Clip** to the ring, **Multipart to Singleparts**, **Reproject** to EPSG:32617. Delete clip slivers under 0.5 m.
5. Field Calculator: `building = 'OUTDOOR'`, `floor_label = 'OUT'`, `access = 'public'`, `kind = 'outdoor'`, `step_free = CASE WHEN "highway" = 'steps' THEN 'no' END`, `covered = CASE WHEN "covered" IN ('yes','arcade','colonnade') OR "tunnel" IN ('yes','building_passage') THEN 'yes' WHEN "covered" = 'no' THEN 'no' END`. Skip any column your result lacks.
6. Copy and paste into `OUTDOOR — hallways`.
7. **Join the seam.** 12 existing line ends lie on the old boundary, now inside the area. Snap each to its continuation, vertex to vertex.

### 7.3 Review on foot

Delete paths nobody walks, add missing crossings, join or delete fragments, and fill `covered` and `step_free` on every new line (the layer highlights unfilled ones). Outdoors, lines join **only where both have a vertex**.

### 7.4 Entrance lines

1. Set every floor layer **read-only**. Snap to the floor's `entrances` (Vertex) and `OUTDOOR — hallways` (Vertex and Segment) only, 0.5 m.
2. From each entrance point, draw an `outdoor` line to the landing, then to the sidewalk. End on the entrance point; never pass through it. Steps and ramps are separate lines with their own `step_free`.
3. Dow 1 gives Dow its first exterior doors, and done-when 3 depends on them.
4. `validate`; fix R20–R23, W-unjoined and W-overlap.

## 8. Converter changes

1. **`write.py`** names (confirm with the team):
   ```python
   "BBB": ["BBB", "Beyster", "Beyster Building", "Bob and Betty Beyster", "Bob and Betty Beyster Building"],
   "EECS": ["EECS", "EECS Building", "Electrical Engineering and Computer Science",
            "Electrical Engineering and Computer Science Building"],
   ```
2. **`write.py`** manifest `coverage` from `skeletal` to `mvp` when all four buildings are in, with the pattern in `tests/test_write.py`.
3. **`tests/test_real_package.py`**, the acceptance check R18 does not make, because R18 lets a route mix indoor and outdoor edges:
   ```python
   @pytest.mark.parametrize("dropped", [{"outdoor", "entrance_link"}, {"connector"}], ids=["indoors", "outdoors"])
   def test_every_public_room_reaches_every_other(dropped):
       tables = derive(load.find_root(Path(__file__).resolve()))
       roots = graph.union_find_roots(len(tables["nodes"]) + 1, [
           (e["from_node"], e["to_node"]) for e in tables["edges"]
           if e["access"] == "public" and e["kind"] not in dropped])
       assert len({roots[room["node_id"]] for room in tables["rooms"] if room["access"] == "public"}) == 1
   ```
   It needs `import pytest` and `graph` added to the `a2b_convert` import. On today's map the first case passes and the second fails (Dow has no doors), so add it when Dow 1 and its entrances are in.
4. A test that every `buildings.csv` row has `ACCEPTED_BUILDING_NAMES`.
5. `tools/convert/README.md`: counts and limitations.

No change to rules, tolerances or schema.

## 9. App and test changes (with D)

`BundledAssetTests` requires the bundled map to equal a fresh build, so **every map PR must run `sync_map_assets.sh`**, and the app sees the new floors at once.

| Item | Change | When |
|---|---|---|
| `MapCanvas.swift` floorplans | Draw only floors on the current level (4.2.1): the current step's level, level 2 otherwise | Before the first stacked floor (Dow 1). EECS 2 alone is safe |
| `MapScene.init` | It decodes every floorplan at launch. At 5 cm per pixel 14 floors need an estimated 270 MB, so decode per level | Same PR |
| `TripModel.swift:209` and its comment | Offers GGBL only. Offer buildings that have entrances | With Dow, BBB or EECS entrances |
| `CaseTests.swift:37` | Expects EECS to be unresolved: use a code that stays unmapped | EECS 2 |
| `BuildingResolutionTests.swift:110` | Expects Dow to have no entrance | Dow 1 entrances |
| `SearchSuggestionTests.swift:43–47` | Counts 4 entrances in all and none for Dow | Any new entrance |
| `MainTripScriptTests` (3:43, 1:48, 2 options, room 1540, no Dow building) and `UI_Demo_Script.md` | The start is beside EECS, so its route will probably change | EECS and Dow entrances |
| `BundledAssetTests:42`, `RouteSessionTests:24` and `:39`, `InstructionTests:15`, `RankingTests:67` | Pin the GGBL-doorway route to Dow. Re-check; a Dow 1 door plus stairs may win | Dow 1 entrances |
| Oracle test time | Pairs grow with the square of the node count. From 692 public nodes to an estimated 3,000 is about 19 times the pairs. Measure first (CX-1 decision 7), then sample if needed | After rows 1–3 |

## 10. Route test suite

No suite file is in the repo yet (S18 and M11 own the runner). VCN-A1 supplies the rows, in the 4.9.1 columns, written by someone who did not trace the floor: every new floor as origin and destination; every connector, public stair, elevator and entrance used at least once; at least 5 private-space checks; at least 5 pairs with both an all-indoor and a mostly-outdoor route (Dow 1 makes Dow–GGBL pairs possible); and the whole set again step-free.

## 11. Open questions

1. Are the passage's south steps a few steps or a full stair (3.5)?
2. Building nicknames: is "CSE" used for BBB?
3. Who takes which floors, and who reviews?

# VCN-A1 Graph Construction for BBB 1, EECS 1, Dow 1 and GGBL 2: Implementation Proposal

Sixth draft · Dec 3, 2026 · @James

> **Scope cut (Dec 3).** VCN-A1 now covers six floors: BBB 1, Dow 1–2, GGBL 1–2 and EECS 1. Dow 2 and GGBL 1 were already in, so four are new. Dow 3, GGBL 3, BBB 2–4 and EECS 2–4 are dropped. Their empty files stay in `map/gpkg/untraced/`, and their images, control points and `floors.csv` rows stay too (rows without a floor file are ignored), so a later project can pick them up. The main consequence: both of EECS's indoor joins land on dropped floors (`GGBL1-EECS2` on EECS 2, `GGBL2-EECS3` on EECS 3). Both stay W-deferred (D12), and **EECS 1 joins the network only through its entrances and the outdoor lines** (3.4). The EECS 3 ramp no longer needs measuring.
>
> **Earlier changes (from the first draft).** Confirmed: BBB joins Dow at Dow 1–BBB 1, the 12 new floors match the PNGs, and GGBL 2–EECS 3 is a fourth join. `GGBL1-EECS2` is flat; `GGBL2-EECS3` has a ramp but keeps level 3 for now (3.4). The BBB join is confirmed on BBB 1, with none on BBB 2. `DOW1-BBB1` is the enclosed passage already drawn in `OUTDOOR.gpkg` (3.5). BBB's levels, the order and the connector-id defaults follow from that. Rooms may now have several doors, one point per door (5, 6.8, 8.6, 9).

> **Decisions (Dec 4), settled: reviewers, please don't reopen these.**
> - **Accessibility values are placeholders, on purpose.** This is a proof of concept. Every new entrance, both `DOW1-BBB1` points and the new outdoor lines have `step_free`/`covered` set without the site walk or on-foot review. That knowingly overrides 4.1's "no default on doors" rule. Tests that depend on them, such as the main trip's step-free route, test the routing, not the survey. Verify them on site before any release.
> - **GG Brown 2's connector is `GGBL2-DOW3`, not `GGBL2-EECS3`.** It was traced when Dow 3 was in scope. Dow 3 and EECS 3 are both out, so it stays W-deferred and the build ignores it. Its id doesn't matter until one of those floors is traced; the `GGBL2-EECS3` notes below are kept for whoever does.
> - **Outdoor lines 120, 133 and 141–144 by BBB stay.** They are a real outdoor staircase and path over the building, not a copy of the indoor passage, so 3.5's step 5 (delete them) doesn't apply. Their W-inside warnings are expected.
> - **Rooms with two doors (R7):** an identical copy counts as a second door only on a different hallway line; a copy on the same line is a room typed twice (6.8).
> - **Map level:** outdoors the app shows the level of the next indoor step; before Go, the destination's level; with no route, level 2 (9).
> - **Demo:** the main trip's start moved to `276339.9,4685831.3`, because the old one is within 10 m of EECS. `UI_Demo_Script.md` is out of date and will be replaced by a new MVP demo script, so its times and beats aren't maintained.
> - **8.4's names test** covers buildings with floor files only. CX-A2's 17 directory-only buildings have no names yet.

## 0. Status and what to do next

**Done (Nov 24).** The QGIS project holds all 12 floors of the earlier scope: layers, form defaults, room labels and the 1 m warning ring. The CSV rows, BBB and EECS footprints and OUTDOOR form defaults are in. Every floor has control points and a georeferenced, clipped image.

**Done (Dec 1).** Dow 1, BBB 1 and GGBL 2 traced and committed as WIP (`20c5430`, fixed in `30e006a`: 16 rejections left). EECS 1 has hallways and entrances but no rooms, and is not committed.

Work down this list. Each step names its section.

- [ ] **1. Reset snapping (2 min).** QGIS closed: `conda run -n a2b python tools/qgis/project.py focus EECS 1`. The saved project still snaps to `osm_buildings`.
- [ ] **2. Fix the project's images (5 min).** Remove `EECS_2_full` (it points at `map/plans/raw/`) and `BBB_3_full`. Add `EECS_1.tif` and `EECS_1_full.tif` from `map/plans/warped/` (6.3).
- [x] **3. Move EECS 2 back (1 min).** Done Dec 3 with `project.py park EECS 2`. `map/gpkg/EECS_2.gpkg` is empty and out of scope: move it to `map/gpkg/untraced/`. That clears its R1, and `GGBL1-EECS2` goes back to W-deferred instead of R5.
- [ ] **4. Clear the Dec 1 list below** on Dow 1, BBB 1 and GGBL 2, except the entrance lines (R20, R22), which wait for step 7.
- [ ] **5. Site walk (3.2).** Needed before BBB 1's passage (3.5) and before any entrance's `step_free`. *Waived for the proof of concept (Decisions, Dec 4).*
- [ ] **6. Decide on BBB 1's alignment** before BBB 1 is reviewed. Its image comes from BBB 3's points, which are rotated 0.7° from OpenStreetMap's walls, up to about 0.5 m at the edges. Redoing them means regenerating BBB 1's image and checking its traced lines against the new one.
- [ ] **7. Outdoor import and on-foot review (7.2–7.3),** then the entrance lines for Dow 1, BBB 1, GGBL 2 and EECS 1 (6.9, 7.4). EECS 1 cannot build before this: its entrances are its only link to the network.
  Dec 3: ring imported (OSM as of Dec 3) and the seam joined. On-foot review waived for the proof of concept: the new lines' empty `step_free`/`covered` were set to `yes`/`no`, and OSM's `step_free = no` on steps and `covered = yes` on line 226 kept. Left: entrance lines for `BBB-E-EAST-1`, `DOW-E-SOUTH-1`, `DOW-E-SOUTH-2` and `GGBL-E-5`.
- [ ] **8. BBB 1's passage (3.5)** and **EECS 1's rooms (6.8).** *Dec 4: both traced and built; the OSM lines stay (Decisions).*
- [ ] **9. `validate`, `build`, second-person review, commit (6.10)** for each of the four floors.
- [ ] **10. App: draw one level at a time (9).** Needed before Dow 1 or GGBL 2 merges to master.
- [ ] **11. Converter and test changes (8),** then the app and Swift test changes (9) and route test rows (10).

**Fix before the next `validate` (Dec 1).** GGBL 2, BBB 1 and Dow 1 were committed as WIP in `20c5430` with 41 rejections:

- [x] **Dow 1 landings (R17, R6).** Fixed Dec 1 (`30e006a`): all 6 pasted landings now have `floor_label = 1`, which also cleared R6 on Dow 2's landings.
- [x] **Dow 1 entrances (R23).** Fixed Dec 1: `DOW-E-1` and `DOW-E-2` moved within 3 m of Dow's outline.
- [x] **GGBL 2 landings off the hallway (R4).** Fixed Dec 1: snapped to the hallway.
- [ ] **GGBL 2 one-sided landings (R6).** `GGBL-STAIR-12`, `-16` and `-17` have one landing each. GGBL 3 is out of scope, so a landing with no match on GGBL 1 goes to `vertical_draft` for good. `GGBL-STAIR-12` is private, so delete it (5). If a stair is on GGBL 2 twice, delete one or renumber it.
- [ ] **Entrances with no outdoor line (R22)** on all three floors. Draw their outdoor lines (7.4), or move the entrances out until then (6.9).
- [x] **OUTDOOR lines short of an entrance (R20).** Fixed Dec 3. Line 8 ends 11.4 cm from `GGBL-E-3`, line 36 ends 34.9 cm from `GGBL-E-1`. Snap each end onto its entrance with the Vertex Tool (7.4).
- [x] **EECS 2 (R1, R5).** Fixed Dec 3. Out of scope: move it back to `map/gpkg/untraced/` (status step 3).
- [ ] **Entrance ids.** BBB and Dow renamed Dec 1. `GGBL-E-1` to `-5` still lack the side: rename them per 5 (`GGBL-E-SOUTH-1`). The OUTDOOR lines don't store the id, so renaming breaks nothing.

**Not committed on purpose:** `EECS_1.gpkg` in `map/gpkg/`, until it validates (its entrances fail R22 until their outdoor lines exist). `EECS_2.gpkg` never: it is out of scope, and an empty floor in `map/gpkg/` fails R1 and R5. `map/plans/raw/` holds only floorplan PNGs; QGIS's autosaved `.points` and `_full.tif` there stay out.

## 1. Scope and definition of done

VCN-A1 adds BBB 1, EECS 1, Dow 1 and GGBL 2 to the map package, which already holds Dow 2 and GGBL 1: six floors in all, with their connector (`DOW1-BBB1`), stairs, elevators, entrances and the sidewalks around all four buildings.

**Done when**
1. `build` passes with zero rejections on all floors, so every Graph Construction and CX-1 check holds.
2. Both sides of every connector meet within 1 m (R11). The connectors with both sides in scope are `DOW2-GGBL1` and `DOW1-BBB1`.
3. Every public room on the six floors reaches every other over a graph with no connectors, through the outdoor network. Over indoor edges alone they form exactly two groups: Dow, BBB and GGBL, and EECS 1 (two new tests, section 8).
4. Every floor has a second-person review (S2 checklist, section 6.10).
5. `swift test` passes against the new package and the app draws one level at a time (section 9).

**Out of scope:** Dow 3, GGBL 3, BBB 2–4 and EECS 2–4 (cut Dec 3), and with them EECS's indoor joins `GGBL1-EECS2` and `GGBL2-EECS3`; basements (4.2.8), North Campus building destinations (CX-A2), accessibility survey beyond the required fields, a schema change. Schema v1 and the GeoPackage layers stay exactly as they are.

## 2. What already exists, and what this changes

| Checked in the repo on Nov 24 | Consequence |
|---|---|
| `validate` passes on master with 2 warnings: `GGBL1-EECS2` deferred, `GGBL_1` hallway 47 (W-barrier) | Clean starting point |
| `GGBL_1` already holds the `GGBL1-EECS2` point at `276212.362, 4685872.052` | EECS 2 is out of scope, so the point stays W-deferred (D12). If `EECS_2.gpkg` is in `map/gpkg/`, R5 rejects: keep it in `untraced/` |
| OSM outlines: BBB–Dow and GGBL–EECS touch (shared walls 14.5 m and 15.0 m). Dow–EECS are 25.9 m apart, BBB–GGBL 66.1 m, BBB–EECS 77.2 m | Both expected joins are **doorways**, which are built. No bridge code is planned. If the site walk finds a bridge or tunnel, R15 rejects it until the D1 chain logic is built, so report it at once |
| `vertical` is empty; landings wait in `vertical_draft`: 6 on Dow 2, 14 on GGBL 1 (D3) | They move to `vertical` when a second floor of that building exists (section 6.7) |
| Dow 2's floorplan shows no door into BBB | Consistent with the confirmed join, Dow 1–BBB 1 (`DOW1-BBB1`), so BBB 1 is level 1 |
| Dow and GGBL were georeferenced with **Helmert**: recomputing it reproduces the stored residuals exactly (Dow 0.36–0.73 m, GGBL 0.55–0.92 m). Polynomial 1 would give 0.22–0.28 m | New Dow and GGBL floors must use Helmert too, or they will sit up to 0.9 m off the floors already traced |
| The clip to the OSM outline cut off the west end of Dow 2 (stair 2S04, restroom 2090T), which the plan draws about 3 m inside BBB's outline | Trace anything on a shared wall, above all the BBB doorway, against the unclipped `_full.tif` |
| `_TEMPLATE.gpkg` defaults are stale: `connector_id = 'DOW2-GGBL1'`, `space_type = 'classroom'`, `entrance_class = 'main'`, `entry = 'open'`, some of them required | `new_floor.py` fixes each copy (section 4) |
| `floors.csv` and `buildings.csv` had no newline at the end | Fixed when the rows were added |
| `ACCEPTED_BUILDING_NAMES` (`write.py`) lists only DOW and GGBL | Without BBB and EECS entries, "BBB 1670" finds nothing. A test build gave EECS 2311 the bare alias `2311` only |
| `MapCanvas` draws every floorplan at once; `TripModel.swift:209` offers only GG Brown as a building | The app breaks visually as soon as two floors stack. Section 9 must land with the first stacked floor |

**Tested compatibility.** On a scratch copy of the real map, `new_floor.py` plus a few features produced: EECS 2 joined at the doorway (full build passes, `join_type = doorway`, level 2), and Dow 3 joined by stair 1 and elevator 2 promoted from the drafts (full build passes, elevator step-free, stair not). The expected failures also fired: R5 (no EECS connector point), R23 (no footprint), R22 (entrance with no outdoor line), R6 (lone landing), R1 (empty floor file), R18 (floor not linked).

**Not tested:** the stamped forms on screen. This laptop's Application Control policy blocks PyQGIS, so 6.2 is a 5-minute form test. QGIS's `qgis_process` opens the generated project and finds its layers. The policy may also block the QuickOSM plugin (fallback in 7.2).

## 3. Floors, levels and order

### 3.1 Floor list

BBB 1, Dow 1–2, GGBL 1–2 and EECS 1: six floors, four of them new. Dow 3, GGBL 3, BBB 2–4 and EECS 2–4 were dropped on Dec 3.

Levels follow from the joins, including those on dropped floors: Dow 2 = GGBL 1 = EECS 2 = level 2, Dow 1 = BBB 1 = EECS 1 = level 1, and GGBL 2 = EECS 3 = level 3. The new rows in `map/floors.csv` (the dropped floors' rows stay, ignored while they have no floor file). 4.0 m is the same placeholder height as before.

```csv
DOW,1,1,4.0,DOW_1.png,doorway join to BBB 1 (DOW1-BBB1)
GGBL,2,3,4.0,GGBL_2.png,doorway join to EECS 3 (GGBL2-EECS3)
EECS,1,1,4.0,EECS_1.png,
BBB,1,1,4.0,BBB_1.png,
```

These assume one level per floor label, with no mezzanine or split-level floor. `map/buildings.csv` has gained:

```csv
BBB,Bob and Betty Beyster Building
EECS,Electrical Engineering and Computer Science Building
```

Rows without a floor file are ignored. No floor in scope sits below level 1, so the Oct 26 renumbering worry (4.11) goes away once the walk confirms that Dow 1, BBB 1 or EECS 1 has a street-level entrance (4.2.8).

### 3.2 Site walk (before tracing; about 2 h)

- [ ] The BBB–Dow passage (3.5): the Dow doorway's position, each outer door, and where the steps on its south side are
- [ ] Any join on the six floors beyond the four known (`DOW2-GGBL1`, `GGBL1-EECS2`, `GGBL2-EECS3`, `DOW1-BBB1`). Above all, any EECS 1 door into another building, which would give EECS an indoor join. One between two different levels is allowed by 4.2.8 but rejected by R10, so report it first. A second doorway between the same two floors gets the suffix `-B`
- [ ] Posted floor label of each of the six floors; Dow 1's street-level entrance
- [ ] Every public exterior door on the six floors: side of the building, step-free or not, exit-only or not
- [ ] Every public stair and elevator on the six floors: which floors it opens onto, doors that lock from the stair side (`no_reentry`)
- [ ] Every indoor step, short stair, ramp steeper than 1:12, and doorway narrower than about 0.9 m
- [ ] Open items from Oct 26: the steps on GGBL hallway 47, floor heights

### 3.3 Order

A new floor must touch the network already built, or R18 rejects it. In this order the build is green after every step:

| # | Floor | Joins through | Level |
|---|---|---|---|
| 1 | Dow 1 (WIP) | Dow 2 stairs and elevators. Its `DOW1-BBB1` point waits with W-deferred (D12) until BBB 1 | 1 |
| 2 | BBB 1 (WIP) | `DOW1-BBB1`, with its entrances and the passage moved indoors (3.5) | 1 |
| 3 | GGBL 2 (WIP) | GGBL 1 stairs and elevators. Its `GGBL2-EECS3` point stays W-deferred | 3 |
| 4 | EECS 1 (started) | Its entrances and the outdoor network only, so 7.2–7.4 first | 1 |

If time runs out, stop after any row: what is traced still ships. Rows 1–2 join BBB to the network; row 4 is the only one that waits on outdoor work. Rough estimate: 2–4 h per floor plus half a day outdoors. That is tight against the Dec 4 feature-complete target, so split the remaining work across the team.

**Branching.** One tracer per floor file, claimed first. `OUTDOOR.gpkg` and `a2b_tracing.qgz` are binary and have one editor each, the Map lead; everyone else runs `git restore map/a2b_tracing.qgz` before committing. Close QGIS before every commit and build. An empty floor file fails R1, so untraced floors, including the seven dropped ones, wait in `map/gpkg/untraced/`, which the build does not read; `focus` moves one into `map/gpkg/`. Commit that move only when the floor validates.

### 3.4 `GGBL1-EECS2` and `GGBL2-EECS3`: deferred

Both land on dropped floors (EECS 2 and EECS 3). Their GGBL points stay where they are: each warns W-deferred (D12) and is left out of the graph, so the build passes and a later project needs only the EECS side. EECS 1 therefore has no indoor join, and every route to or from it uses an EECS entrance. Never leave an empty `EECS_2.gpkg` or `EECS_3.gpkg` in `map/gpkg/`: R1, then R5.

Kept for whoever traces EECS 2 or 3: both join floors with different *labels* on one *level*, as at `DOW2-GGBL1`, so R10 passes (tested on a copy of the real map: both build as doorways). `GGBL1-EECS2` is flat (`step_free = yes`). `GGBL2-EECS3` has a ramp on the EECS side (`RAMP UP` north of corridor 30C0 on `EECS_3.png`, about 12 m): trace it as its own `corridor` piece, `step_free = no` if steeper than 1:12.

### 3.5 `DOW1-BBB1`: the enclosed passage

*Dec 4: the passage is traced on BBB 1. Step 5 below is cancelled: the OSM lines are a real outdoor stair and path (Decisions, top).*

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
| `connectors` | building, floor_label, access `public`, connector_id on floors with a known join (Dow 1, BBB 1, GGBL 2) | step_free |
| `entrances` | building, floor_label, exit_only `no`, id stem `BBB-E-` | Side and number (`SOUTH-1`), step_free |
| OUTDOOR `hallways` | building, floor_label, kind, access (section 7.1) | covered, step_free |

Hidden because D11 leaves them untraced or they never change on a floor: building, floor_label, space_type, room access, entrance_class, entry, indoor covered. `width_m`, `min_clear_width_m` and `name` stay empty, as on Dow 2 and GGBL 1 (the tool uses 2.5 m; empty clear width means not surveyed).

**Left without a default on purpose:**
- **`step_free` on entrances and connectors.** A default would let an unchecked door count as step-free, and R1 exists to prevent that. It is one click on each of a few features.
- **`room_number`, and `connector_id` on floors with no known join.** A wrong guess would be a valid value.
- Id stems are safe because the form's own constraint rejects a stem with no suffix.

**One change to the old conventions:** "Reuse last entered value" was on for access and kind. It is now off, because a carried-over value beats the default: one private corridor would silently make every later one private.

### 4.2 The scripts in `tools/qgis/`

Run them from the repo in WSL, with QGIS closed (`project.py` refuses to run while it is open).

| Command | What it does |
|---|---|
| `conda run -n a2b python tools/qgis/project.py setup` | Creates any missing floor file, layer group and footprint, and the OUTDOOR defaults. Safe to rerun |
| `conda run -n a2b python tools/qgis/project.py focus EECS 1` | Moves the floor into `map/gpkg/`, makes it the only editable and visible floor, and makes its hallways the only snap target (vertex and segment, 0.5 m) |

`new_floor.py` holds the form defaults, which it edits into a copy of `_TEMPLATE.gpkg`. `project.py` imports it, so it is not run by hand. Neither script touches `_TEMPLATE`, `DOW_2` or `GGBL_1`.

## 5. Conventions to keep

From proposal 4.2, the VCN-1–3 plan (D1–D13) and the two traced floors:

- **CRS** EPSG:32617 everywhere; one floor per file, `<BUILDING>_<label>.gpkg` (D10).
- **Hallways first.** Centre lines, a vertex only at bends, a **shared vertex at every junction**. Lobbies get 2–4 natural paths. Never draw through a room.
- **Barriers are short features.** End the line at the step, short stair or steep ramp, trace it as its own piece with `step_free = no`, and continue with a new line. A few steps within one floor are never a `vertical` point (D13). A doorway under about 0.9 m gets its own piece from 0.5 m before to 0.5 m after, with `min_clear_width_m`. Keep barrier pieces under 2 m (W-barrier).
- **Private space.** A corridor serving only private space is drawn `access = private`; rooms on it become private by themselves. Private stairs, shafts and mechanical rooms are not drawn. **So do not promote the private drafts `GGBL-ELEV-6` and `GGBL-STAIR-12`.**
- **Points sit on a hallway line of their own floor** (within 1 m; snap to segment). One point per public door of a room, on the hallway outside it (6.8).
- **Rooms not traced** on the existing floors, so not here either: corridors (`2C01`), stairs (`2S01`), elevators (`2E01`), shafts (`2V01`), restrooms (`2054T`), janitor (`2002J`) and mechanical (`2080M`) rooms.
- **Suite rooms** get no point. List them on the parent: `2105A;2105B`, no trailing semicolon.
- **vlink_id uses the plan's own number:** `2S04` on Dow 2 is `DOW-STAIR-4`, `2E01` is `DOW-ELEV-1`. The same shaft has the same id on every floor. Check by position, not only by number.
- **entrance_id:** `<BUILDING>-E-<SIDE>-<n>`, upper case (`GGBL-E-SOUTH-2`). Public doors only; fire, service and loading doors are left out. `step_free` describes the door alone.
- **connector_id:** owning side first, identical on both points. The EECS side is `GGBL1-EECS2`, not the reverse. The others are `GGBL2-EECS3` and `DOW1-BBB1`, the same on both sides.
- **Doors aren't drawn**, and card-access doors count as open.

## 6. QGIS step by step: indoor floors

QGIS 4.2 (4.2.3 is installed). Open `C:\Users\james\a2b\map\a2b_tracing.qgz` from the Windows drive, never through `\\wsl.localhost`.

### 6.1 Project check (once, 10 min)

1. Done: Ellipsoid None / Planimetric, the duplicate `DOW2_connectors` removed.
2. **Settings ▸ Options ▸ Digitizing:** leave **Suppress attribute form pop-up** unchecked. Vertex markers: **Cross**, shown on all layers. Geometry validation: QGIS. These are per laptop.

### 6.2 Smoke test (once, 5 min)

All four new floors were traced through these forms, so this is only needed after a change to `new_floor.py`.

1. Run `focus` on a floor (4.2).
2. Open QGIS, toggle editing on its layers and test each form:
   - Hallway: the form opens with public, corridor, yes. Enter saves it.
   - Vertical: the form shows `<BUILDING>-STAIR-`. OK is refused until you add a number. Change it to `<BUILDING>-ELEV-1`: kind turns to `elevator` (if it does not turn by itself, set it; the constraint refuses a mismatch).
   - Connector (Dow 1, BBB 1, GGBL 2): the id is filled in, and step_free is empty.
   - Entrance: `<BUILDING>-E-` is refused until finished, and step_free is empty.
   - Room: only room_number, display_name, aliases and suite_members show (and perhaps fid).
   - In the attribute table, building and floor_label are filled.
3. Discard the edits. If a form is wrong, fix it in Layer Properties ▸ Attributes Form, then **Style ▸ Save as Default ▸ Datasource Database**, and report it so the script is corrected before the next floor.

### 6.3 Georeferencing (done; steps kept for a redo)

| Floors | Points | Residual mean / max | Note |
|---|---|---|---|
| Dow 1, 3 | Dow 2's, same canvas | 0.55 / 0.73 m | Match Dow 2 within 0.06 m |
| GGBL 2, 3 | Picked by hand | 0.73 / 0.89 and 0.73 / 0.86 m | |
| BBB 3 | Picked by hand | 0.72 / 0.92 m | Rotation −2.93°, OSM walls −2.20° |
| BBB 1, 2, 4 | From BBB 3 by image matching | as BBB 3 | 2 and 4 match within 0.06 m; BBB 1 within about 0.2 m, from only 12 patches, so check it |
| EECS 2 | Picked by hand | 0.82 / 0.93 m | Rotation −1.49°, OSM walls −2.06°; the door is 0.42 m from the GGBL point, so type the connector's coordinates |
| EECS 1, 3, 4 | From EECS 2 by image matching | as EECS 2 | EECS 1 replaced its hand-picked points |

Only Dow 1, GGBL 2, BBB 1 and EECS 1 are in scope, but BBB 1 and EECS 1 derive from BBB 3's and EECS 2's points, so those stay.

Trace against `map/plans/warped/<floor>.tif`, or `_full.tif` near shared walls (the clip removes up to about 3 m). `_full.tif` files are git-ignored. **Do not use QGIS's "Use 0 for transparency" on BBB or EECS:** their PNGs are grayscale or paletted, and it hides dark lines. The committed images were converted to RGB first. To redo a floor, save only its `.points` in `map/plans/gcp/` and have the image rebuilt; redoing BBB 3 or EECS 2 changes the floors derived from it.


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
   | Use 0 for transparency when needed | checked for Dow and GGBL only |
   | Set target resolution | 0.05 and −0.05 |
   | Load in project when done | checked |

6. Residuals in map units: aim for a mean under 0.5 m and nothing over 1.0 m. Dow 2 (mean 0.55) and GGBL 1 (mean 0.73) are above the mean target, so on their other floors expect numbers like theirs. Sanity check: Dest. X about 276,000 and Y about 4,685,900.
7. File ▸ **Save GCP Points As** `map/plans/gcp/<BUILDING>_<label>.png.points`. Then **Start Georeferencing**.
8. **Check stacking.** Set the new raster to 60 % opacity over the floor below. Outer walls, stair shafts and elevator shafts should line up within about 0.5 m. If not, fix the points now.
9. **Clip.** Select the building in `osm_buildings`, then **Raster ▸ Extraction ▸ Clip Raster by Mask Layer**: input the `_full.tif`; mask `osm_buildings` with **Selected features only**; NoData value **0**; **Match the extent to the mask layer** and **Keep resolution of input raster** checked; profile **High Compression** (lossless; GGBL 1 is 23 MB without it); output `map/plans/warped/<BUILDING>_<label>.tif`.
10. Keep `_full` in the project until connectors and shared-wall features are traced, then remove it. Git ignores it.

### 6.4 Focus the floor (2 min)

1. Close QGIS and run `conda run -n a2b python tools/qgis/project.py focus <BUILDING> <label>`.
2. Reopen. Only this floor is editable and visible, and only its hallways snap. Every other floor and OUTDOOR is read-only.
3. Add the floor's `.tif` from `map/plans/warped/` under its group, at 60 % opacity.

### 6.5 Hallways

1. Toggle editing on `<floor>_hallways`, **Add Line Feature** (Ctrl+.).
2. Click down the middle of each corridor. Vertex at bends only. Right-click to finish, **Enter** to accept the form.
3. At each junction wait for the purple snap marker, so a vertex is shared.
4. Reach every stair, elevator and entrance. If a landing or door is off to one side, draw a short stub to it.
5. Set the exceptions as you draw: `lobby`, `private`, and barrier pieces with `step_free = no`.
6. **Shortcut for floors with the same layout:** finish one floor, then select its hallways, Ctrl+C, and Ctrl+V into the next floor's hallways. With the pasted lines still selected, open the Field Calculator ▸ **Update existing field** `floor_label` = `'3'`. Then check every line against the new plan, because barriers and private corridors were copied too.
7. Zoom to 1:100 and check every junction shows one marker. Save.

### 6.6 Connector (floors that have one)

1. Draw a stub from the corridor centre line to the doorway threshold. On the second side of a join its end must be exactly the first side's coordinates: **View ▸ Panels ▸ Advanced Digitizing**, type x, Enter to lock it, then y. Do not snap to the other building's file.
2. Add one `connectors` point on the stub's end. The id is filled in; set step_free.
3. GGBL 2's `GGBL2-EECS3` point stays at the doorway on GGBL 2's plan and waits W-deferred (3.4). For `DOW1-BBB1`, place Dow 1's point while tracing Dow 1 and note its coordinates (Identify tool, or `$x`, `$y`). Use them as BBB 1's tie point and as the typed end of BBB 1's stub.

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

**A room with more than one public door** (lecture halls, labs opening onto two corridors) gets one point per door. Select the room's point, Ctrl+C, Ctrl+V into the same `rooms` layer, then move the copy onto the other corridor with the Vertex Tool, snapped to the segment. The copies must match in every field: R7 reads points with the same number but any other difference (display_name, aliases, suite_members, floor) as two rooms sharing a number. Each copy must also sit on a different hallway line: a copy on a line the room already has a door on is read as the room typed twice. If both doors open onto one traced line, split the line at a junction between them. Doors on a different floor are not supported. Rooms already traced on Dow 2 and GGBL 1 can gain doors the same way, with nothing else to redo.

The router reaches the room through whichever door is nearer. The room is public when any of its doors is on a public corridor (D11 per door).

### 6.9 Entrances (last, together with section 7.4)

R22 rejects an entrance with no outdoor line, so trace a floor's entrances only when its outdoor lines can be drawn in the same sitting. EECS 1 has no indoor join, so without entrance lines R18 rejects all of it. Put the point just inside the door, on a hallway line, and within 3 m of the building's outline (R23).

### 6.10 Validate and review

1. Close QGIS. `cd tools/convert && conda run -n a2b python -m a2b_convert validate`, fix everything, then `build`. R11, R14, R16 and R18 only run in `build`.
2. Fix W-snap, W-vertex, W-tie and W-cross too. They are nearly always real mistakes indoors.
3. A second person checks against the raw PNG (S2):
   - [ ] Every public room has one point per public door, all with the right number and identical fields; suites are on the parent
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
| R7 | A second door's point differs from the first in some field, or two rooms share a number |
| R9 | Clipped `.tif` missing or misnamed |
| R11 | Doorway points over 1 m apart: use typed coordinates |
| R17 | Pasted feature kept the old floor_label |
| R18 | Floor not linked, or a missed snap (the message gives the gap) |
| R20, R22 | Outdoor line not snapped to the entrance |
| R23 | Footprint missing, or entrance over 3 m from the outline |

## 7. QGIS step by step: outdoors (Map lead)

Do 7.2 before the first BBB, EECS or Dow 1 entrance. If CX-A2's campus-wide import runs first, skip 7.2 and give its paths inside the 150 m area the full review.

### 7.1 Footprints and defaults (done)

1. Done: BBB and EECS footprints, and the OUTDOOR form defaults. `covered` and `step_free` have no default (4.2.11 requires the walk to fill them).
2. To edit OUTDOOR, untick its **Read-only** box in Project ▸ Properties ▸ Data Sources, because `focus` sets it.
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

*Waived Dec 3 for the proof of concept (status step 7); do it before any release.* Delete paths nobody walks, add missing crossings, join or delete fragments, and fill `covered` and `step_free` on every new line (the layer highlights unfilled ones). Outdoors, lines join **only where both have a vertex**.

### 7.4 Entrance lines

1. Set every floor layer **read-only**. Snap to the floor's `entrances` (Vertex) and `OUTDOOR — hallways` (Vertex and Segment) only, 0.5 m.
2. From each entrance point, draw an `outdoor` line to the landing, then to the sidewalk. End on the entrance point; never pass through it. Steps and ramps are separate lines with their own `step_free`.
3. Dow 1 gives Dow its first exterior doors, and EECS 1's entrances are EECS's only link. Done-when 3 depends on both.
4. `validate`; fix R20–R23, W-unjoined and W-overlap.

## 8. Converter changes

1. **`write.py`** names (confirm with the team):
   ```python
   "BBB": ["BBB", "Beyster", "Beyster Building", "Bob and Betty Beyster", "Bob and Betty Beyster Building"],
   "EECS": ["EECS", "EECS Building", "Electrical Engineering and Computer Science",
            "Electrical Engineering and Computer Science Building"],
   ```
2. **`write.py`** manifest `coverage` from `skeletal` to `mvp` when all six floors are in, with the pattern in `tests/test_write.py`.
3. **`tests/test_real_package.py`**, the acceptance check R18 does not make, because R18 lets a route mix indoor and outdoor edges. Indoors, EECS 1 is its own group, because both its joins are on dropped floors:
   ```python
   @pytest.mark.parametrize(("dropped", "groups"), [({"outdoor", "entrance_link"}, 2), ({"connector"}, 1)], ids=["indoors", "outdoors"])
   def test_every_public_room_reaches_every_other(dropped, groups):
       tables = derive(load.find_root(Path(__file__).resolve()))
       roots = graph.union_find_roots(len(tables["nodes"]) + 1, [
           (e["from_node"], e["to_node"]) for e in tables["edges"]
           if e["access"] == "public" and e["kind"] not in dropped])
       assert len({roots[room["node_id"]] for room in tables["rooms"] if room["access"] == "public"}) == groups
   ```
   It needs `import pytest` and `graph` added to the `a2b_convert` import. On today's map the first case finds one group and the second fails (Dow has no doors), so add it when EECS 1 and Dow 1's entrances are in.
4. A test that every `buildings.csv` row has `ACCEPTED_BUILDING_NAMES`.
5. `tools/convert/README.md`: counts and limitations.
6. **Rooms with several doors (done, Dec 1).** No schema change: each door point already becomes its own `room` node whose `ref_id` is the room's `room_id`.
   - `validate.py` R7 counts a room's identical points once when each is on a different hallway line; points with the same number that differ in any field, or share a line, still reject.
   - `graph.py` `merged_doors` keeps one `rooms` row per room. `rooms.node_id` is the first door in the build's point order. `access` is `public` when any door is.
   - Tests: `test_second_door_is_a_second_room_node_on_one_room_row`, `test_one_public_door_makes_the_room_public`. The `R7 repeated room` case now repeats a number with a different `display_name`.
   - The README's consumer notes say to route to every `room` node with the room's `ref_id`.

No change to tolerances or schema. R7 is relaxed only for identical points.

## 9. App and test changes (with D)

`BundledAssetTests` requires the bundled map to equal a fresh build, so **every map PR must run `sync_map_assets.sh`**, and the app sees the new floors at once.

| Item | Change | When |
|---|---|---|
| `MapCanvas.swift` floorplans | Draw only floors on the current level (4.2.1): the current step's level, level 2 otherwise | Before the first stacked floor (Dow 1 or GGBL 2) merges to master |
| `MapScene.init` | It decodes every floorplan at launch. The estimate for 14 floors was 270 MB at 5 cm per pixel; six floors need about 6/14 of that if their images are of similar size. Measure on a phone, and decode per level only if it is too much | Same PR |
| `TripModel.swift:209` and its comment | Offers GGBL only. Offer buildings that have entrances | With Dow, BBB or EECS entrances |
| `CaseTests.swift:37` | Expects EECS to be unresolved: use a code that stays unmapped | EECS 1 |
| `BuildingResolutionTests.swift:110` | Expects Dow to have no entrance | Dow 1 entrances |
| `SearchSuggestionTests.swift:43–47` | Counts 4 entrances in all and none for Dow | Any new entrance |
| `MainTripScriptTests` (3:43, 1:48, 2 options, room 1540, no Dow building) and `UI_Demo_Script.md` | The start is beside EECS, so its route will probably change | EECS and Dow entrances |
| `BundledAssetTests:42`, `RouteSessionTests:24` and `:39`, `InstructionTests:15`, `RankingTests:67` | Pin the GGBL-doorway route to Dow. Re-check; a Dow 1 door plus stairs may win | Dow 1 entrances |
| Rooms with several doors (done, Dec 1) | `EndpointResolver.resolve(roomID:)` returns every `room` node with the room's `ref_id` as starts and goals, so the nearer door wins. `Endpoint(starts:goals:building:)` gained `isPrivateRoom`. The arrival text (`Instructions.swift`) names the room from the last node's `ref_id`, not `rooms.node_id`. Test: `roomWithTwoDoorsRoutesToTheNearerOne`. Alternatives must still end at the baseline's door (`NavigationSession.attachOptions` compares `destinationPoint`), and a reroute may switch to the other door | Done |
| Oracle test time | Pairs grow with the square of the node count: 692 public nodes today, fewer than the 3,000 estimated for 14 floors. Measure first (CX-1 decision 7), then sample if needed | After EECS 1 |

## 10. Route test suite

No suite file is in the repo yet (S18 and M11 own the runner). VCN-A1 supplies the rows, in the 4.9.1 columns, written by someone who did not trace the floor: every new floor as origin and destination; every connector, public stair, elevator and entrance used at least once; at least 5 private-space checks; at least 5 pairs with both an all-indoor and a mostly-outdoor route (Dow 1 makes Dow–GGBL pairs possible; every EECS 1 pair is mostly outdoor); and the whole set again step-free.

## 11. Open questions

1. Are the passage's south steps a few steps or a full stair (3.5)?
2. Building nicknames: is "CSE" used for BBB?
3. Who takes which floors, and who reviews?

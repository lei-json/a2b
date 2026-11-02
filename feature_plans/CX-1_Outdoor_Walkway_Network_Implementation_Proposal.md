# CX-1 Outdoor Walkway Network: Implementation Proposal

Fourth draft · Nov 2, 2026 · @James

> **Changes from the third draft (review, Nov 2).** The `import-osm` script is replaced by a QuickOSM procedure (3). Grade separation uses shared-vertex joins instead of a `layer` column, so `layer`, R24 and its range check are gone (5.3). Hand-traced `entrance_link` stubs with an `entrance_id` are replaced by outdoor lines that end on the entrance point and merge into it by position (4, 5.3), so R20–R22 are redefined. Outdoor nodes now sort after every floor's, whatever the file names (5.5). `step_free` is left empty on import, so R1 forces the walk for it as for `covered`.

## 1. What CX-1 has to deliver, and what already exists

CX-1 is the step that connects the indoor graph to the outside world. When it is done, the package has sidewalks around GGBL and Dow, every traced entrance connects to them, and the router can finally compare "through the doorway" with "out the door and along the sidewalk". **Acceptance:** every traced GGBL and Dow entrance connects to the outdoor network, and every public room can be reached from it.

> **Dow has no outdoor entrance in the skeletal package, by design.** Dow floor 2 has no exterior doors (confirmed on site, Oct 30), so there is nothing to trace. Dow is reached from outdoors through a GGBL entrance and the DOW2-GGBL1 doorway. This is not an omission; see 8.1 for what it means for S12.

Most of the downstream contract is already in place, so this is mainly converter and data work:

| Already in place | Where |
|---|---|
| The `outdoor` and `entrance_link` edge kinds, a `covered` column, nodes with a NULL `floor_id` and `level`, and `buildings.footprint` | `schema.sql`. Schema v1 already allows all of these, so **CX-1 needs no schema change** |
| `covered` read from traced lines | `graph.py:traced_edge` (its default changes for outdoor kinds, 5.3) |
| Outdoor and entrance-link cost: length ÷ 1.4 m/s | `oracle.py`, `Cost.swift` |
| GPS snapping onto outdoor edges, and the all-indoor and mostly-outdoor profiles | `Overlay.swift`, `Cost.swift`. Both are tested only on an in-memory fixture so far |
| `OUTDOOR.gpkg` reserved and explicitly skipped by the loader | `load.py` |
| OSM building outlines | `map/plans/osm_buildings.gpkg` (already used for georeferencing) |

The real gap is that the converter has no idea how to read a file that is not a floor, or how to join two files that share no floor.

## 2. Pipeline with the new pieces

```
 map/plans/osm_buildings.gpkg ──(copy GGBL + Dow, explode to Polygon, set building_code)──► OUTDOOR.gpkg : footprints
                                                                                                  │ (150 m buffer)
 QuickOSM in QGIS (procedure in 3): query paths ─► drop interiors and private ─► clip ─► explode ─► reproject
                                    ─► fill fields ─► paste into OUTDOOR.gpkg : hallways (one-shot seed)
                                                                                                  ▼
                     On-foot review in QGIS, one editor: delete/add paths, fill covered + step_free,
                     join fragments at shared vertices, end lines on entrance points (snapped),
                     GGBL layers read-only, saved in a2b_tracing.qgz
                                                                                                  ▼
 ┌───────────────────────────────────── a2b_convert build (EXTENDED) ──────────────────────────────────────┐
 │ load      reads OUTDOOR.gpkg (hallways, footprints) into Source.outdoor, never into Source.files        │
 │ VCN-1     outdoor kind rules, entrance rules (R20–R22), footprint rules (only if the file exists)       │
 │ VCN-2     unchanged (no floorplan, no level, no alignment outdoors)                                     │
 │ VCN-3     outdoor lines through floor_graph() with floor = NULL, joined only at shared vertices;       │
 │           entrance_links() merges line ends on entrance points; outdoor nodes become R18 targets        │
 │ write     buildings.footprint (oriented) filled; OSM attribution text in manifest                       │
 └──────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

**Step 0: check coverage before importing.** The import is only useful if North Campus sidewalks are mapped in OSM as their own `footway` lines. Where a road only carries `sidewalk=both`, the query finds nothing and those sidewalks have to be traced by hand. A quick look at the OSM data around GGBL and Dow decides how much of CX-1 is import and how much is tracing.

**Ordering note.** The story map lists "trace building outlines" as step 3, but the footprints have to come first, because they define the 150 m clip boundary. They are a short copy from `osm_buildings.gpkg`, so nothing is lost by doing them first.

## 3. OSM seed (QuickOSM procedure)

**Why a procedure and not a script.** The seed runs once and every path is then walked by hand, which fills `step_free` and `covered`. The import contributes only geometry, names and a first tag filter, and QuickOSM plus three standard processing tools give the same result. A script can come back with VCN-A1 or CX-A2 if importing more, lightly reviewed areas makes it pay for itself.

**Procedure** (Map lead, QGIS, once):
1. **Clip area.** Buffer `OUTDOOR.gpkg : footprints` by 150 m with *Dissolve result* on (*Vector ▸ Geoprocessing ▸ Buffer*).
2. **Query.** QuickOSM, key `highway`, values `footway`, `path`, `pedestrian`, `steps`, `cycleway`, extent: the buffer layer. Keep the lines output only; areas such as plazas come back as polygons and are left out, and reviewers draw a few lines through them instead, as in lobbies (4.2.3 rule 4). Note the query date: it is the OSM data version.
3. **Drop interiors and private paths.** Select by expression and delete:
   ```
   coalesce("indoor", 'no') <> 'no' OR coalesce("level", '0') <> '0'
   OR "foot" IN ('private', 'no')
   OR "access" IN ('private', 'no') AND coalesce("foot", '') NOT IN ('yes', 'designated', 'permissive')
   ```
   OSM sometimes maps building interiors, and those must not shadow our traced corridors.
4. **Clip, explode, reproject.** *Clip* to the buffer, *Multipart to singleparts*, *Reproject layer* to EPSG:32617. Delete pieces under 0.5 m that the clip created; keep a short way the clip left whole, since it may be a real link.
5. **Fill fields** with the field calculator: `building = 'OUTDOOR'`, `floor_label = 'OUT'`, `access = 'public'`, `kind = 'outdoor'`, `step_free = CASE WHEN "highway" = 'steps' THEN 'no' END`, `covered = CASE WHEN "covered" IN ('yes', 'arcade', 'colonnade') OR "tunnel" IN ('yes', 'building_passage') THEN 'yes' WHEN "covered" = 'no' THEN 'no' END`, `name` from OSM `name`. Everything left empty is filled in review, and R1 rejects an empty `covered` or `step_free`.
6. **Paste** the lines into a `hallways` layer in `OUTDOOR.gpkg` with the `_TEMPLATE.gpkg` hallway columns. Extra QuickOSM columns such as `osm_id` may stay for provenance; the converter ignores them.

From then on the reviewed GeoPackage is the source of truth, never regenerated by `build`.

**Licence note.** `map/plans/osm/LICENSE.md` states that the data is © OpenStreetMap contributors under the ODbL, links to openstreetmap.org/copyright, and covers `map/plans/osm_buildings.gpkg` too.

**Islands.** OSM's connectivity is not the build's, so the seed keeps every line. The build rejects islands (5.3), so review must join or delete each fragment.

## 4. On-foot review and entrance lines (QGIS)

The team walks every path in the 150 m area, so `step_free` and `covered` are surveyed values, not desk guesses. `OUTDOOR.gpkg` is a binary file that branches cannot merge, so it has **one editor**, the Map lead. Others bring field notes from their walks.

1. **Paths.** Delete paths nobody walks, and add missing links, especially road crossings, which OSM often leaves out between sidewalks. Join or delete every fragment. Fill `covered` and `step_free` on every segment, splitting a line wherever either value changes, the same barrier convention as indoors (D4). **Outdoors, lines join only where both have a vertex.** OSM ways already share nodes, and QGIS topological editing inserts the vertex on a snapped T-join. The 150 m area has no underpass or bridge; if one is traced later, it simply has no vertex where the other line passes over it (5.3).
2. **Entrance lines.** Each traced entrance gets at least one ordinary `outdoor` line that **ends on the entrance point**, snapped to it, and runs to the landing outside the door.
   - Everything beyond is ordinary outdoor lines: steps, a ramp, a covered walkway, each with its own `step_free` and `covered`. A door with steps ahead and a ramp to the side gets two lines ending on the door.
   - Only line ends may meet at a door: no line may pass through the entrance point with a vertex there.
   - Either end can be drawn first.
   - No `entrance_id` and no hand-set `entrance_link` kind: the build finds the door by position and tags the edge.
   - **Protect the floor file.** With topological editing on, snapping to a GGBL hallway would insert vertices into `GGBL_1.gpkg`. The GGBL layers are set read-only in `a2b_tracing.qgz` while outdoor lines are traced, with snapping on for the GGBL `entrances` layer and the outdoor `hallways` only.

## 5. Converter changes

### 5.1 `load.py`
- `Source` gains `outdoor: FloorFile | None`: the existing type, with `building = OUTDOOR`, `label = OUT`, and only the `hallways` and `footprints` layers read. `floor_graph`, `cluster` and `new_node` then work on it unchanged.
- `GEOMETRY` gains `footprints: wkbPolygon`.
- The outdoor `hallways` layer has the floor files' columns; no new columns.
- **Keeping `OUTDOOR.gpkg` out of `Source.files` is load-bearing.** It is what keeps OUTDOOR out of `building_rows`, `align`, the floors table, connector checks and `check_unique`. Every outdoor check is written against `Source.outdoor` explicitly.

### 5.2 `validate.py`: new and extended rules

**Rules across features run only when `OUTDOOR.gpkg` exists**, so the existing test worlds (`clean()`, `multi_floor()`), which have entrances but no outdoor file, keep passing. A real-package test asserts that the package has outdoor edges, so a deleted or renamed `OUTDOOR.gpkg` can't pass silently. Per-feature extensions (R17, R1) run on every file, since they only fire on lines that belong outdoors. A file that can't be read whole gets only its file-level R1 or R9.

| Rule | Rejects |
|---|---|
| R17 (extended) | `OUTDOOR` without `OUT` or the reverse; an `outdoor` or `entrance_link` line in a floor file; any kind other than `outdoor` in `OUTDOOR.gpkg` (the build tags `entrance_link` itself) |
| R1 (extended) | `covered` empty on an `outdoor` line, which forces the review to happen (an empty `step_free` is already R1); `building_code` empty on a footprint. For the file: a missing `hallways` or `footprints` layer, a file GDAL can't open, or an empty `hallways` layer ("no outdoor lines"), as for floor files |
| R3, R9, R12 | `OUTDOOR.gpkg` needs no floors.csv row (neither the file check nor `check_feature`'s per-feature check), no warped floorplan and no buildings.csv row. Its layers must still be EPSG:32617 (R9) |
| **R20** | An outdoor line end within 1 m (MAX) of a traced entrance but more than 1 cm (MERGE) from it, giving the gap: a missed snap that would otherwise leave the line dangling |
| **R21** | A line passing through an entrance point with a vertex there (it would put a sidewalk on the entrance node); a line end on entrances of two different floors |
| **R22** | A traced entrance with no outdoor line ending on it |
| **R23** | A building with a floor file has no footprint, or more than one; a footprint is invalid or has holes; an entrance lies more than 3 m (proposed) from the **outline** (polygon boundary) of its own building, looked up by code. Footprints for buildings with no floor file are ignored until CX-A2 |

**Warnings outdoors.** `W-snap` and `W-vertex` run on the outdoor lines as on any floor, and `W-barrier` doesn't apply, since any outdoor flight of steps over 2 m would trigger it. `W-cross` keeps its test but not its join: outdoors a vertex-free crossing is left unjoined, because it is usually a grade separation. The real package has none, so a `W-cross` there means a missed join. Three warnings are new:
- **W-unjoined:** a vertex of one outdoor line lies on another line that has no vertex there, typically a T-join snapped without topological editing. Outdoors that does not join, so without the warning it would be a silent dead end.
- **W-overlap:** two outdoor lines share a stretch longer than 1 m, measured within 1 cm (the larger of `a.intersection(b.buffer(MERGE)).length` and the reverse). A sidewalk overlapping a crossing is a typical OSM duplicate, and R14 only catches duplicates with identical shapes.
- **W-inside:** an outdoor line runs into the part of a footprint more than 2 m from its outline. A warning only, because arcades and building passages are legitimate and the on-foot review catches the rest.

`geometry.nearest` and the MERGE, ATTACH and MAX tolerances are reused unchanged. One shared definition of "attached" still holds (README 6.7).

**Footprint layer.** `footprints` is a Polygon layer in EPSG:32617 with one `building_code` column (`GGBL`, `DOW`). OSM stores the outlines as single-part MultiPolygons tagged `building = university`, so the copy explodes each one to a Polygon and sets `building_code` by hand. Neither outline has holes. GGBL and Dow share an 11.8 m wall, and Dow's hallway lines run up to 2 cm outside Dow's outline, so no footprint check may use zero tolerance.

### 5.3 `graph.py`

**Outdoor lines.** They go through `floor_graph()` with a pseudo-floor `{floor_id: None, level: None}` that never reaches the floors table:
- **Joins only at shared vertices.** Indoors, `touch_offsets` joins lines that cross and lines where a vertex of one lies on the other. Outdoors it joins only where both lines have a vertex within MERGE, and never at a vertex-free crossing. So a sidewalk passes over an underpass that has no vertex there, with no `layer` column. The real package has no underpass; only the test world has one. Floor files are unchanged.
- Clustering, bends kept as shape points and bearings all carry over. Every outdoor node is a `junction` (no points attach outdoors), with NULL floor and level.
- `traced_edge` gives `covered = 0` unless the value is `yes` for outdoor kinds, so a missing value can never make a sidewalk count as covered. The default of covered for indoor kinds is unchanged.

**`entrance_links()` (new).** This is the cross-file join, the outdoor analogue of `doorways()`, pairing by position instead of by id:

```
  OUTDOOR.gpkg (floor NULL)                     GGBL_1.gpkg (GGBL-1, level 2)

  ──sidewalk──●──steps or ramp (outdoor, own step_free)──● landing
                                                         │ outdoor line ending on the entrance point
                                                         ▼  (its edge becomes entrance_link)
                ◎ entrance node ──transition (entrance)──► ● attach ──corridor──
                  (the outdoor node on the entrance point is DROPPED; its edges are re-pointed here)
```

An outdoor node within MERGE of a traced entrance point is *merged* into the entrance node, not bridged with another zero-length edge, and every edge ending there becomes `entrance_link`. So the entrance node remains "the outside end of the door" (README orientation rule), and the router sees exactly landing → entrance_link → entrance → transition → attach. R20 and R21 guarantee only line ends meet there. `finish_edge` rebuilds the edge's shape from node coordinates, so its door-end vertex moves from the traced point onto the entrance node, the snapped attach position. That moves it by at most about 1 m (MAX plus ATTACH), and by 0 today, since all 4 GGBL entrances sit on hallway vertices. Several lines may merge into one entrance node.

**R18 connectivity, by reusing the existing check.** Every node on a public outdoor edge becomes a target `"both"`. The existing code then does the CX-1 work with no new traversal:
- `connectivity()` rejects any component holding targets outside the main network. An outdoor island is such a component, so islands are rejected.
- `one_way_problems()` checks that every target is reachable from its start target and can get back to it, following one-way edges. With outdoor nodes as targets, that **is** the acceptance check: every room, connector and two-way entrance reaches the outdoor network and back. Exit-only entrances keep `"arrive"`, as `reach_target` says.

The existing code needed three fixes before outdoor nodes could pass through it:
- `", ".join(node["ref_id"] …)` raised `TypeError` on outdoor nodes, whose `ref_id` is None. They are named by coordinates instead.
- `sorted(shared_floors)` and `min(gaps)` raised `TypeError` when a floor id was compared with None. They use a sort key that handles None.
- Messages list at most 10 targets plus a count, because an outdoor island can hold hundreds.

The main network is the component with the most targets, so with outdoor nodes counted, a whole building cut off from the sidewalks is reported as the building being cut off. That is the right way round.

### 5.4 `write.py`
- **Footprints.** `building_rows` fills `footprint` as `'x y;x y;…'`: the outer ring, closed, **explicitly oriented** counter-clockwise (OSM gives Dow's clockwise and GGBL's counter-clockwise), 3 decimals like shapes. It also drops the "waits for CX-1" note.
- **Attribution text.** A manifest key `attribution = "© OpenStreetMap contributors, ODbL — openstreetmap.org/copyright"` gives the app the exact credit string, and `schema.sql`'s manifest comment lists the key. It is written on every build, with or without an outdoor file, so neither `write.py` nor the test needs a branch; `MANIFEST_FORMAT` in `tests/test_write.py` checks the exact key set and gains it. The manifest is outside the checksum, so this costs nothing. A key alone shows nothing to users; the display requirement is handed to the app (8.6).

### 5.5 Stable ids
- **Node ids stay put.** Nodes sort with outdoor nodes (no floor) after every floor's, then by file, so every indoor node keeps its id however a future floor file is named.
- **Edge ids shift.** Edges sort by (lower id, higher id), and an entrance link's lower end is an indoor entrance node, so entrance links interleave with the GGBL edges and shift their ids. This is allowed (README section 11 says not to rely on `edge_id` across map edits). No real-package test hard-codes an id. `twoRoomsOnOneAttachNode` used to hard-code node 226, but the attach node became 225 after the tracing fix in `1c13bfd`; it now checks that both spurs hang on the node the path passes through (fixed Oct 30). `golden_path_ids.txt` only covers the multi-floor fixture and the in-memory outdoor graph, so it is unaffected.

## 6. Effects on the rest of the system

**What does not change.**
- **Schema and app:** schema v1 stays, and so do the `MapStore` loader and the `RouteFinder` search.
- **Edge ownership:** an entrance link with one NULL-floor end belongs to no building under IOPE-2's "both ends in the building" rule, which is exactly what mostly-outdoor wants.
- **Map drawing:** VCN-2 alignment and floorplan PNGs are untouched. Outdoor edges have no level, so the one-level floorplan canvas (4.2.1) needs a rule for drawing them. That is NAV-3 and IOPE-4 work, recorded here as a handoff.

**Routes that will change, on purpose.** An entrance costs 10 s, so once doors lead somewhere:
- a route between two GGBL rooms can leave by one door and re-enter by another, whenever the outside path is that much shorter
- an outdoor-to-outdoor route can cut through GGBL

Both are correct behaviour, but they are new, so spot-check a few such routes on the real package. Cutting through a building relies on the existing assumption that card-access doors are open (D11, the MCard assumption), which may not hold at night or at weekends. The existing real-package tests (`connectedBuildingsMeetAtTheDoorway`, `unresolvedEndpoints`) still hold.

## 7. Tests and acceptance
- **Converter test world.** A new outdoor world in `make_fixtures.py`, used only by the CX-1 tests (`clean()` and `multi_floor()` keep no outdoor file, so their oracles and the golden path ids don't change). It has two buildings, three entrances (one exit-only), a path network with a covered segment, steps beyond one landing, one door with two lines ending on it, and an underpass under a sidewalk with no shared vertex. An island feature is added by the R18 test. `test_covered_is_carried_from_the_line` moves its outdoor line from `DOW_2` into this world. The fixtures define their own outdoor columns, so a wrong column type in the code would be caught.
- **One failing fixture per rule:**
  - R17 and R1 extensions, including a hand-traced `entrance_link`
  - R20: a line ending 2 cm from its door
  - R21: a sidewalk passing through a door with a vertex there, and a line end on entrances of two floors
  - R22: an entrance with no line
  - every R23 case: no footprint, two footprints, a hole, and an entrance 3.1 m from its outline
  - R18: an island, and a world whose only doors are exit-only, which passes today's R18 and must fail once outdoor nodes are targets
  - the `cut_off_problem` crash: a cut-off component holding an entrance and outdoor lines
- **Positive tests:**
  - outdoor nodes are `junction` with NULL floor and level
  - a T-join with a shared vertex splits the path; one without warns `W-unjoined` and does not join
  - the underpass and the sidewalk above don't join (one `W-cross`), but the underpass joins its approaches at their shared vertices
  - two lines merge into one entrance node, and edges at doors are `entrance_link`
  - a line drawn from the sidewalk inwards works the same as one drawn outwards
  - outdoor `covered` defaults to 0
  - `W-inside` fires just above 2 m and not below; `W-overlap` fires on a shared stretch
  - footprint text is a closed, counter-clockwise ring with 3 decimals; the manifest has `attribution`
  - indoor node ids are unchanged after adding the outdoor file
  - the build is deterministic
- **Two meanings of done.** The code is done when every test world passes. CX-1 is done when the real package passes R18, which needs the Step 0 check, the seed, the walks, the entrance lines and the read-only and snapping settings saved in `a2b_tracing.qgz`. None of that comes from a coding pass.
- **Real data.** The build's R18 is the acceptance criterion, and `pytest` asserts on the real package that outdoor edges exist and that the build passes. CI's existing double build and checksum compare covers determinism.
- **Branching.** `OUTDOOR.gpkg` and the code stay on the CX-1 branch until the real package builds cleanly, so the unreviewed seed never turns master CI red for other PRs.
- **CI cost.** The oracle and `everyPairMatchesTheOracle` route every ordered pair of public nodes, so CI time grows with the square of the node count. About 500 outdoor nodes on top of today's 431 public nodes gives about 4.6× the pairs, so a local run grows from about 6 to about 30 minutes. Once the repo is public, GitHub's macOS runners are free, so this is time, not money. Record the node count and CI time after the seed. Only if the time is a problem, limit the pairs to rooms, connectors and entrances plus a fixed sample of outdoor nodes; limiting to nodes with a `ref_id` alone would drop outdoor routing from the check.
- **Router follow-ons (S18, not CX-1 itself):**
  - replace IOPE-2's in-memory outdoor fixture with real indoor-versus-outdoor pairs
  - tune the mostly-outdoor surcharge (60 s per connector transition, so 120 s per crossing), which IOPE-2 explicitly deferred to CX-1

## 8. Decisions and scope

Decided Oct 30, revised Nov 2:

1. **Dow has no exterior door on floor 2, so it has no entrance to trace.** Confirmed on site, and not an omission, so reviews need not raise it again. Outdoor-to-Dow routes go through a GGBL entrance and the DOW2-GGBL1 doorway, and the acceptance criterion still passes, because it only checks traced entrances. **Consequence for S12:** every Dow↔GGBL route uses the doorway, and the mostly-outdoor search between them returns the baseline plus the surcharge, which RANK-2 deduplicates away. At the skeletal milestone, indoor-versus-outdoor alternatives come only from GGBL↔GGBL re-entry and outdoor↔room pairs, and the S12 test pairs are chosen from those. Direct outdoor access to Dow arrives when a Dow floor with exterior doors is traced.
2. **Clip shape: the union of the footprints buffered by 150 m.**
3. **One-shot QuickOSM seed (revised Nov 2).** No committed raw extract and no import script; the reviewed `OUTDOOR.gpkg` is the source of truth, and the query date is recorded in the commit that adds the paths. Builds stay offline and reproducible from the committed GeoPackage.
4. **Review on foot; no `step_free_verified` yet.** Every path in the 150 m area is walked, so the flag would say `yes` everywhere. CX-A2 adds it, with its schema change, when it imports lightly reviewed paths beyond the 150 m area.
5. **`entrances.step_free` means the door alone.** A non-step-free approach is recorded on the outdoor lines leading to the door, where routing reads it.
6. **ODbL.** The repo will be public, so the share-alike licence applies to the OSM-derived data. CX-1 adds the licence note in `map/plans/osm/LICENSE.md` and the attribution string in the manifest. Showing that string wherever the app displays outdoor map data is an app requirement, handed to NAV-3; this plan doesn't design it. Whether the university floorplans' terms allow a public repo is a separate question for course staff.
7. **CI cost: measure first.** Oracle pairs are limited only if the measured CI time calls for it (7).
8. **No underpasses or bridges in the 150 m area: shared-vertex joins outdoors (revised Nov 2).** No `layer` column; a crossing without a shared vertex is a grade separation and warns (5.3). Only the test world has an underpass.
9. **Outdoor rules only when `OUTDOOR.gpkg` exists,** with a real-package test asserting outdoor edges exist, and the file kept on the CX-1 branch until it builds cleanly.
10. **Entrances join by position (revised Nov 2).** Outdoor lines end on the entrance point and the build merges and tags them; R20 catches a missed snap with its gap. The one diagnosis given up against `entrance_id` stubs: an entrance moved more than 1 m after outdoor tracing is reported by R22, but its orphaned line isn't named.

Out of scope: costing road crossings (waits at crosswalks), service roads without sidewalks, footprints for buildings without floor files (VCN-A1 adds BBB and EECS; CX-A2 adds the rest), and an import script for wider areas (VCN-A1 or CX-A2). Reviewers add a crossing line where people actually cross, and nothing more.

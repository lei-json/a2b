# CX-1 Outdoor Walkway Network: Implementation Proposal

Third draft · Oct 30, 2026 · @James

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
| `OUTDOOR.gpkg` reserved and explicitly skipped by the loader | `load.py:198` |
| OSM building outlines | `map/plans/osm_buildings.gpkg` (already used for georeferencing) |

The real gap is that the converter has no idea how to read a file that is not a floor, or how to join two files that share no floor.

## 2. Pipeline with the new pieces

```
 map/plans/osm_buildings.gpkg ──(copy GGBL + Dow, explode to Polygon, set building_code)──► OUTDOOR.gpkg : footprints
                                                                                                  │ (clip boundary)
 import-osm --fetch ──► map/plans/osm/  query.overpassql · paths.json (Overpass, out geom; 300 m)  ▼
                        │      ┌──────────────────── a2b_convert import-osm (one-shot) ──────────────────────────┐
                        └─────►│ tag filter → EPSG:32617 → label components (300 m) → clip to                     │
                               │ union(footprints) ⊕ 150 m → explode, drop slivers → map tags → write hallways    │
                               │ + import_area (the clip polygon)                                                │
                               └─────────────────────────────────────┬───────────────────────────────────────────┘
                                                                     ▼
                     On-foot review in QGIS, one editor: delete/add paths, fill covered + step_free,
                     join fragments, trace entrance stubs (GGBL layers read-only, saved in a2b_tracing.qgz)
                                                                     ▼
 ┌───────────────────────────────────── a2b_convert build (EXTENDED) ──────────────────────────────────────┐
 │ load      reads OUTDOOR.gpkg (hallways, footprints) into Source.outdoor, never into Source.files        │
 │ VCN-1     outdoor tag rules, link rules, entrance-has-link, footprint rules  (only if the file exists) │
 │ VCN-2     unchanged (no floorplan, no level, no alignment outdoors)                                     │
 │ VCN-3     outdoor lines through floor_graph() with floor = NULL and layer-aware touches;               │
 │           entrance_links() merge; outdoor nodes become R18 targets                                      │
 │ write     buildings.footprint (oriented) filled; OSM attribution text in manifest                       │
 └──────────────────────────────────────────────────────────────────────────────────────────────────────────┘
```

**Step 0: check coverage before importing.** The import is only useful if North Campus sidewalks are mapped in OSM as their own `footway` lines. Where a road only carries `sidewalk=both`, the filter finds nothing and those sidewalks have to be traced by hand. A quick look at the OSM data around GGBL and Dow decides how much of CX-1 is import and how much is tracing.

**Ordering note.** The story map lists "trace building outlines" as step 3, but the footprints have to come first, because they define the 150 m clip boundary. They are a short copy from `osm_buildings.gpkg`, so nothing is lost by doing them first.

## 3. OSM import (`import-osm` subcommand)

**Why a script and not QuickOSM in QGIS.** The simpler alternative is to pull paths with the QuickOSM plugin and follow a written procedure. A script in a new `osm.py` is still worth it: the tag filter, reprojection, clipping, splitting and component labelling live in one tested place, and running it again from the committed extract gives the same seed.

**Behaviour:**
- **Fetch, then import.** `import-osm --fetch` queries Overpass for every `highway` way within **300 m** of the footprints: one `way(around:300, <ring>)` clause per footprint, with each outline ring converted to latitude and longitude, unioned, and returned as JSON with `out geom;`. It posts to `https://overpass-api.de/api/interpreter` with `urllib`, since `requests` isn't in the environment. It saves the query text and response, whose `osm_base` timestamp is the data version, under `map/plans/osm/`, and the team commits them. Plain `import-osm` reads only the saved files, so the seed is reproducible offline. Lines are built in Python straight from the JSON geometry, with no GDAL OSM driver: its default config hides the tags we need inside `other_tags`. Reprojection uses `always_xy`.
- **Opens the existing file.** The footprint copy in QGIS creates `OUTDOOR.gpkg`. `import-osm` opens it in update mode and adds `hallways` and `import_area` if they're missing. It refuses to run when the file or its footprints are missing, since there is then no clip boundary.
- **Licence note.** `map/plans/osm/LICENSE.md` states that the data is © OpenStreetMap contributors under the ODbL, links to openstreetmap.org/copyright, and covers `map/plans/osm_buildings.gpkg` too.
- **Seed, then hand over.** It writes the seed into `OUTDOOR.gpkg`, creating the `hallways` columns (5.1) and an `import_area` layer holding the clip polygon. It **refuses to run if `hallways` is non-empty**. From then on the reviewed GeoPackage is the source of truth, never regenerated by `build`. VCN-A1 and CX-A2 need more paths in the same file. They will add an incremental mode that clips to the new area minus the stored `import_area` and deduplicates by `osm_id`. That mode is designed in VCN-A1; storing the clip polygon now is what makes it possible, because the footprints can be edited later.
- **Geometry.** Reproject to EPSG:32617, then label connected components on the 300 m data, so fragments that connect just outside the boundary share a label. Components are found through shared OSM node ids, and each is labelled with its smallest way id, so labels are deterministic. Then clip to the union of the footprints buffered by 150 m, split every multi-part result into single LineStrings (dropping any points), and drop pieces under 0.5 m, so nothing reaches the build that R8 or R19 would reject.

**What it keeps.** It keeps `highway ∈ {footway, path, pedestrian (lines only), steps, cycleway with foot≠no}`, which includes `footway=sidewalk` and `footway=crossing`. Ways with no `level` tag count as ground level. It drops:
- anything tagged `indoor` with any value but `no`, `highway=corridor` or `level≠0`, because OSM sometimes maps building interiors, and those must not shadow our traced corridors
- `access=private|no` and `foot=private|no`; `foot=yes|designated` overrides `access`
- closed ways tagged `area=yes`; reviewers draw a few lines through plazas, the same convention as lobbies (4.2.3 rule 4). A closed `highway=pedestrian` without `area=yes` is a line (a loop), as OSM convention says, and is kept

**Tag mapping:**

| Package field | Value |
|---|---|
| `kind`, `building`, `floor_label`, `access` | `outdoor`, `OUTDOOR`, `OUT`, `public` |
| `step_free` | `steps` gives `no`; everything else gives `yes`, to be checked in review |
| `covered` | `covered=yes|arcade|colonnade`, `tunnel=yes|building_passage` give `yes`; `covered=no` gives `no`; everything else is left **empty**, so review must fill it (R1) |
| `layer` | OSM `layer`; else −1 for `tunnel=*` and +1 for `bridge=*`; else 0. See 5.3 for why the underpass needs it |
| `name` | From OSM `name` |
| `osm_id` | Provenance. The converter ignores it; it helps reviewers |
| `component` | The import-time connected component. The converter ignores it; reviewers use it to find what needs joining. It goes stale as soon as fragments are joined, so build errors never quote it |

**Islands are kept, not dropped.** OSM's connectivity (shared node ids) is not the build's (geometric touches), so the import cannot know which fragments matter. It keeps every line and labels its component. The build rejects islands (5.3), so review must join or delete each fragment.

## 4. On-foot review and entrance stubs (QGIS)

The team walks every path in the 150 m area, so `step_free` and `covered` are surveyed values, not desk guesses. `OUTDOOR.gpkg` is a binary file that branches cannot merge, so it has **one editor**, the Map lead. Others bring field notes from their walks.

1. **Paths.** Delete paths nobody walks, and add missing links, especially road crossings, which OSM often leaves out between sidewalks. Join or delete every fragment. Fill `covered` and `step_free` on every segment, splitting a line wherever either value changes, the same barrier convention as indoors (D4). Paths that really meet share a vertex. The one underpass gets `layer = -1` on its below-grade segment, so the sidewalk above passes over it without a junction (5.3).
2. **Entrance stubs.** Each traced entrance gets at least one `entrance_link`: a **short stub** from the door to the landing outside it, where the approach begins.
   - Everything beyond the landing is an ordinary `outdoor` line: steps, a ramp, a covered walkway, each with its own `step_free` and `covered`. A door with steps ahead and a ramp to the side gets one stub to the landing, then two outdoor lines from the landing.
   - The stub ends at the traced entrance point (snapped to it) and at an `outdoor` line (snapped to it), never on another stub. It touches nothing else. Several stubs for one door may share their door end, and stubs for different doors may end at the same sidewalk point.
   - Either end can be drawn first; the end nearer the entrance counts as the door end.
   - Required fields: `building = OUTDOOR`, `floor_label = OUT`, `access`, `kind = entrance_link`, `entrance_id` (the door it serves), `covered` and `step_free`.
   - **Protect the floor file.** With topological editing on, snapping to a GGBL hallway would insert vertices into `GGBL_1.gpkg`. The GGBL layers are set read-only in `a2b_tracing.qgz` while stubs are traced, with snapping on for the GGBL `entrances` layer and the outdoor `hallways` only.

## 5. Converter changes

### 5.1 `load.py`
- `Source` gains `outdoor: FloorFile | None`: the existing type, with `building = OUTDOOR`, `label = OUT`, and only the `hallways` and `footprints` layers read. `floor_graph`, `cluster` and `new_node` then work on it unchanged.
- `GEOMETRY` gains `footprints: wkbPolygon`.
- The outdoor `hallways` layer adds four columns that floor files don't have: `entrance_id`, `layer`, `osm_id` and `component`. `import-osm` creates them.
- **Keeping `OUTDOOR.gpkg` out of `Source.files` is load-bearing.** It is what keeps OUTDOOR out of `building_rows`, `align`, the floors table, connector checks and `check_unique`. Every outdoor check is written against `Source.outdoor` explicitly.

### 5.2 `validate.py`: new and extended rules

**All outdoor rules run only when `OUTDOOR.gpkg` exists**, so the existing test worlds (`clean()`, `multi_floor()`), which have entrances but no outdoor file, keep passing. A real-package test asserts that the package has outdoor edges, so a deleted or renamed `OUTDOOR.gpkg` can't pass silently.

| Rule | Rejects |
|---|---|
| R17 (extended) | `OUTDOOR` without `OUT` or the reverse; an `outdoor` or `entrance_link` line in a floor file; any other kind in `OUTDOOR.gpkg` |
| R1 (extended) | `covered` empty on an `outdoor` or `entrance_link` line, which forces the review to happen; `entrance_id` empty on an `entrance_link`; `building_code` empty on a footprint (`REQUIRED["footprints"] = ("building_code",)`, without which `check_feature` raises `KeyError`). For the file: a missing `hallways` or `footprints` layer, a file GDAL can't open, or an empty `hallways` layer ("no outdoor lines: run import-osm"), as for floor files |
| R2 (extended) | `layer` not an integer from −5 to 5; a stub's `entrance_id` not matching the entrance-id pattern |
| R3, R9, R12 | `OUTDOOR.gpkg` needs no floors.csv row (neither the file check nor `check_feature`'s per-feature check), no warped floorplan and no buildings.csv row. Its layers must still be EPSG:32617 (R9) |
| **R20** | A stub's `entrance_id` names no traced entrance, or neither of its ends lies within 1 cm (MERGE) of that entrance's traced point |
| **R21** | A stub's outer end is not on an `outdoor` line within 1 cm, giving the gap, or lies on another stub; or the stub touches anything except at its two ends (a stub drawn across a sidewalk). Stubs for one door may share their door end |
| **R22** | A traced entrance's id appears on no stub (a set difference) |
| **R23** | A building with a floor file has no footprint, or more than one; a footprint is invalid or has holes; an entrance lies more than 3 m (proposed) from the **outline** (polygon boundary) of its own building, looked up by code. Footprints for buildings with no floor file are ignored until CX-A2 |
| **R24** | Two lines in `OUTDOOR.gpkg` on the **same** `layer` cross where **neither** has a vertex, the same test as `W-cross`. A crossing where either line has a vertex is a proper junction, as indoors. Indoors a vertex-free crossing is only a warning and gets joined; outdoors it is almost always a missed grade separation, so joining it would invent a junction |

**Warnings outdoors.** `W-snap`, `W-vertex` and `W-tie` run on the outdoor lines as on any floor. `W-cross` is replaced by R24, and `W-barrier` doesn't apply, since any outdoor flight of steps over 2 m would trigger it. Two warnings are new:
- **W-overlap:** two outdoor lines share a stretch longer than 1 m, measured within 1 cm (`a.intersection(b.buffer(MERGE)).length > 1`). A sidewalk overlapping a crossing is a typical OSM duplicate, and R14 only catches duplicates with identical shapes.
- **W-inside:** an `outdoor` line runs more than 2 m into a footprint, measured as its length inside the footprint shrunk by 2 m. Stubs are exempt, since they start at a door on the outline. A warning only, because arcades and building passages are legitimate and the on-foot review catches the rest.

`geometry.nearest` and the MERGE, ATTACH and MAX tolerances are reused unchanged. One shared definition of "attached" still holds (README 6.7).

**Footprint layer.** `footprints` is a Polygon layer in EPSG:32617 with one `building_code` column (`GGBL`, `DOW`). OSM stores the outlines as single-part MultiPolygons tagged `building = university`, so the copy explodes each one to a Polygon and sets `building_code` by hand. Neither outline has holes. GGBL and Dow share an 11.8 m wall, and Dow's hallway lines run up to 2 cm outside Dow's outline, so no footprint check may use zero tolerance.

### 5.3 `graph.py`

**Outdoor lines.** They go through `floor_graph()` with a pseudo-floor `{floor_id: None, level: None}` that never reaches the floors table:
- **Touches respect `layer`.** `touch_offsets` joins lines that cross, and lines where a vertex of one lies on the other. Between lines on *different* layers it joins only where an **end** of one meets an **end** of the other, which is where an underpass's approach meets its tunnel. Mid-line crossings and a vertex lying on the other line are skipped, so the sidewalk above the underpass passes over it. Floor files have no `layer` column, read as 0, so indoor behaviour is unchanged.
- The vertex-on-segment touch rule splits a path where a stub's outer end T-joins it. That is a `touches` relation, not `crosses`, so R24 never sees it.
- Clustering, bends kept as shape points and bearings all carry over. Every outdoor node is a `junction` (no points attach outdoors), with NULL floor and level.
- `traced_edge` gives `covered = 0` unless the value is `yes` for outdoor kinds, so a missing value can never make a sidewalk count as covered. The default of covered for indoor kinds is unchanged.

**`entrance_links()` (new).** This is the cross-file join, the outdoor analogue of `doorways()`, pairing by `entrance_id` as `doorways()` pairs by `connector_id`:

```
  OUTDOOR.gpkg (floor NULL)                     GGBL_1.gpkg (GGBL-1, level 2)

  ──sidewalk──●──steps or ramp (outdoor, own step_free)──● landing
                                                         │ entrance_link stub(s)
                                                         ▼
                ◎ entrance node ──transition (entrance)──► ● attach ──corridor──
                  (each stub's door-end node is DROPPED; its edge is re-pointed here)
```

The stub's door end is *merged* into the entrance node, not bridged with another zero-length edge. So the entrance node remains "the outside end of the door" (README orientation rule), and the router sees exactly landing → stub → entrance → transition → attach. The door end is the stub's end nearer the entrance, whichever way it was drawn. `finish_edge` rebuilds the stub's shape from node coordinates, so its door-end vertex moves from the traced point onto the entrance node, the snapped attach position. That moves it by at most about 1 m (MAX plus ATTACH) and by 0 today, since all 4 GGBL entrances sit on hallway vertices. Several stubs may merge into one entrance node.

**R18 connectivity, by reusing the existing check.** Every node on a public outdoor edge becomes a target `"both"`. The existing code then does the CX-1 work with no new traversal:
- `connectivity()` rejects any component holding targets outside the main network. An outdoor island is such a component, so islands are rejected.
- `one_way_problems()` checks that every target is reachable from its start target and can get back to it, following one-way edges. With outdoor nodes as targets, that **is** the acceptance check: every room, connector and two-way entrance reaches the outdoor network and back. Exit-only entrances keep `"arrive"`, as `reach_target` says.

The existing code needs three fixes before outdoor nodes can pass through it:
- `", ".join(node["ref_id"] …)` (`graph.py:572`, `602`) raises `TypeError` on outdoor nodes, whose `ref_id` is None. Name them by coordinates instead.
- `sorted(shared_floors)` and `min(gaps)` raise `TypeError` when a floor id is compared with None. They need a sort key that handles None.
- Messages list at most 10 targets plus a count, because an outdoor island can hold hundreds.

The main network is the component with the most targets, so with outdoor nodes counted, a whole building cut off from the sidewalks is reported as the building being cut off. That is the right way round.

### 5.4 `write.py`
- **Footprints.** `building_rows` fills `footprint` as `'x y;x y;…'`: the outer ring, closed, **explicitly oriented** counter-clockwise (OSM gives Dow's clockwise and GGBL's counter-clockwise), 3 decimals like shapes. It also drops the "waits for CX-1" note.
- **Attribution text.** A manifest key `attribution = "© OpenStreetMap contributors, ODbL — openstreetmap.org/copyright"` gives the app the exact credit string, and `schema.sql`'s manifest comment lists the key. It is written on every build, with or without an outdoor file, so neither `write.py` nor the test needs a branch; `MANIFEST_FORMAT` in `tests/test_write.py` checks the exact key set and gains it. The manifest is outside the checksum, so this costs nothing. A key alone shows nothing to users; the display requirement is handed to the app (8.6).

### 5.5 Stable ids
- **Node ids stay put.** Nodes sort by file first, and `OUTDOOR.gpkg` sorts after `DOW_2` and `GGBL_1`, so every indoor node keeps its id.
- **Edge ids shift.** Edges sort by (lower id, higher id), and a stub's lower end is an indoor entrance node, so stubs interleave with the GGBL edges and shift their ids. This is allowed (README section 11 says not to rely on `edge_id` across map edits). No real-package test hard-codes an id. `twoRoomsOnOneAttachNode` used to hard-code node 226, but the attach node became 225 after the tracing fix in `1c13bfd`; it now checks that both spurs hang on the node the path passes through (fixed Oct 30). `golden_path_ids.txt` only covers the multi-floor fixture and the in-memory outdoor graph, so it is unaffected.

## 6. Effects on the rest of the system

**What does not change.**
- **Schema and app:** schema v1 stays, and so do the `MapStore` loader and the `RouteFinder` search.
- **Edge ownership:** a stub with one NULL-floor end belongs to no building under IOPE-2's "both ends in the building" rule, which is exactly what mostly-outdoor wants.
- **Map drawing:** VCN-2 alignment and floorplan PNGs are untouched. Outdoor edges have no level, so the one-level floorplan canvas (4.2.1) needs a rule for drawing them. That is NAV-3 and IOPE-4 work, recorded here as a handoff.

**Routes that will change, on purpose.** An entrance costs 10 s, so once doors lead somewhere:
- a route between two GGBL rooms can leave by one door and re-enter by another, whenever the outside path is that much shorter
- an outdoor-to-outdoor route can cut through GGBL

Both are correct behaviour, but they are new, so spot-check a few such routes on the real package. Cutting through a building relies on the existing assumption that card-access doors are open (D11, the MCard assumption), which may not hold at night or at weekends. The existing real-package tests (`connectedBuildingsMeetAtTheDoorway`, `unresolvedEndpoints`) still hold.

## 7. Tests and acceptance
- **Converter test world.** A new outdoor world in `make_fixtures.py`, used only by the CX-1 tests (`clean()` and `multi_floor()` keep no outdoor file, so their oracles and the golden path ids don't change). It has two buildings, three entrances (one exit-only), a path network with a covered segment, steps beyond one landing, one door with two stubs, an underpass under a sidewalk, and an island. `test_covered_is_carried_from_the_line` moves its outdoor line from `DOW_2` into this world.
- **One failing fixture per rule:**
  - R17 and R1 extensions, including an empty `entrance_id`
  - R20: unknown `entrance_id`, and a stub ending 2 cm from its door
  - R21: a stub missing its path by 2 cm, a stub drawn across a sidewalk, and a stub ending on another stub
  - R22: an entrance with no stub
  - every R23 case: no footprint, two footprints, a hole, and an entrance 3.1 m from its outline
  - R24: a same-layer crossing without a vertex
  - R18: an island, and a world whose only doors are exit-only, which passes today's R18 and must fail once outdoor nodes are targets
  - the `cut_off_problem` crash: a cut-off component holding an entrance and outdoor lines
- **Positive tests:**
  - outdoor nodes are `junction` with NULL floor and level
  - a stub's outer end splits the path
  - the underpass and the sidewalk above don't join, but the underpass joins its approach at their shared end
  - two stubs merge into one entrance node
  - a stub drawn from the sidewalk inwards works the same as one drawn outwards
  - outdoor `covered` defaults to 0
  - `W-inside` fires just above 2 m and not below; `W-overlap` fires on a shared 1 m stretch
  - footprint text is a closed, counter-clockwise ring with 3 decimals; the manifest has `attribution`
  - indoor node ids are unchanged after adding the outdoor file
  - the build is deterministic
- **Import tests.** A small committed Overpass JSON sample tests the tag filter (including `indoor=no`, `foot` overriding `access`, `covered=no`), the reprojection, the 300 m component labels, the clip, the sliver drop, the `layer` mapping and the refusal on a non-empty `hallways`.
- **Two meanings of done.** The code is done when every test world passes. CX-1 is done when the real package passes R18, which needs the Step 0 check, the walks, the stub tracing and the read-only and snapping settings saved in `a2b_tracing.qgz`. None of that comes from a coding pass.
- **Real data.** The build's R18 is the acceptance criterion, and `pytest` asserts on the real package that outdoor edges exist and that the build passes. CI's existing double build and checksum compare covers determinism.
- **Branching.** `OUTDOOR.gpkg` stays on the CX-1 branch until it builds cleanly, so the unreviewed seed never turns master CI red for other PRs.
- **CI cost.** The oracle and `everyPairMatchesTheOracle` route every ordered pair of public nodes, so CI time grows with the square of the node count. About 500 outdoor nodes on top of today's 431 public nodes gives about 4.6× the pairs, so a local run grows from about 6 to about 30 minutes. Once the repo is public, GitHub's macOS runners are free, so this is time, not money. Record the node count and CI time after the import. Only if the time is a problem, limit the pairs to rooms, connectors and entrances plus a fixed sample of outdoor nodes.
- **Router follow-ons (S18, not CX-1 itself):**
  - replace IOPE-2's in-memory outdoor fixture with real indoor-versus-outdoor pairs
  - tune the mostly-outdoor surcharge (60 s per connector transition, so 120 s per crossing), which IOPE-2 explicitly deferred to CX-1

## 8. Decisions and scope

Decided Oct 30:

1. **Dow has no exterior door on floor 2, so it has no entrance to trace.** Confirmed on site, and not an omission, so reviews need not raise it again. Outdoor-to-Dow routes go through a GGBL entrance and the DOW2-GGBL1 doorway, and the acceptance criterion still passes, because it only checks traced entrances. **Consequence for S12:** every Dow↔GGBL route uses the doorway, and the mostly-outdoor search between them returns the baseline plus the surcharge, which RANK-2 deduplicates away. At the skeletal milestone, indoor-versus-outdoor alternatives come only from GGBL↔GGBL re-entry and outdoor↔room pairs, and the S12 test pairs are chosen from those. Direct outdoor access to Dow arrives when a Dow floor with exterior doors is traced.
2. **Clip shape: the union of the footprints buffered by 150 m,** stored in `import_area`. The fetch covers 300 m, so components are labelled on the wider area.
3. **Raw OSM in git.** One committed raw extract, with its query and timestamp, instead of live Overpass at build time, so builds stay offline and reproducible.
4. **Review on foot; no `step_free_verified` yet.** Every path in the 150 m area is walked, so the flag would say `yes` everywhere. CX-A2 adds it, with its schema change, when it imports lightly reviewed paths beyond the 150 m area.
5. **`entrances.step_free` means the door alone.** A non-step-free approach is recorded on the outdoor lines leading to the door, beyond the stub, where routing reads it.
6. **ODbL.** The repo will be public, so the share-alike licence applies to the OSM-derived data. CX-1 adds the licence note in `map/plans/osm/LICENSE.md` and the attribution string in the manifest. Showing that string wherever the app displays outdoor map data is an app requirement, handed to NAV-3; this plan doesn't design it. Whether the university floorplans' terms allow a public repo is a separate question for course staff.
7. **CI cost: measure first.** Oracle pairs are limited only if the measured CI time calls for it (7).
8. **One underpass, no bridges.** The `layer` field and layer-aware touches (5.3) exist for that underpass.
9. **Outdoor rules only when `OUTDOOR.gpkg` exists,** with a real-package test asserting outdoor edges exist, and the file kept on the CX-1 branch until it builds cleanly.
10. **Incremental import deferred to VCN-A1,** made possible by storing `import_area` now.

Out of scope: costing road crossings (waits at crosswalks), service roads without sidewalks, and footprints for buildings without floor files (VCN-A1 adds BBB and EECS; CX-A2 adds the rest). Reviewers add a crossing line where people actually cross, and nothing more.

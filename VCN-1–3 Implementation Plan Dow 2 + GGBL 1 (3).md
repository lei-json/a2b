# VCN-1–3 Implementation Plan: Dow 2 + GGBL 1

Oct 13, 2026 · @James

## Scope and definition of done

This plan delivers VCN-1–3 (import and validation, alignment, graph derivation) for two floors only: **Dow floor 2** and **GGBL floor 1**, which share physical level 2 and are joined by the Dow–GGBL connector. It covers proposal steps S1 to S3 (Oct 12 revision) and ends with a SQLite map package that the app team can load (S6) by the end of week 2.

**In scope**

- QGIS project, layer template, attribute forms and snapping set up identically on every team laptop, with one GeoPackage per floor (DOW\_2.gpkg, GGBL\_1.gpkg)
- Georeferenced Dow 2 and GGBL 1 floorplans in EPSG:32617
- Traced hallways, rooms, the connector pair, entrances and all physical accessibility fields (4.2.10) on both floors
- Conversion tool parts 1 to 3: read, validate, align, build nodes and edges, write the package
- pytest suite covering every rejection rule and every graph-building rule

**Out of scope for now**

- Stair and elevator edges from real data (no second floor is traced yet; the code path is built and tested on a synthetic fixture)
- Directory and alias generation (VCN-4), the versioning workflow and app-side checks (VCN-5; the manifest and checksum themselves are written now), the route test suite (S14), and bridge-chain handling (specified here, built with the first bridge connector)
- BBB, EECS and all other floors
- The outdoor network, `OUTDOOR.gpkg`, footprints and entrance links (CX-1, step S5, week 4). The tool is built so they slot in: the file-name rule, the OUTDOOR/OUT pairing, nullable outdoor levels and the `buildings.footprint` column are already in place.

**Done when** (Exhibit E-J, VCN-1–3, applied to these two floors)

1. Every conforming feature imports exactly once, and any rule violation stops the build with layer, feature number and reason.
2. The two sides of the DOW2-GGBL1 connector meet within 1 m, and both floors carry the same level.
3. Every edge length matches the QGIS measure tool within 0.1 m.
4. Every point (room, connector, entrance) sits on its own floor's network.
5. The synthetic vertical fixture produces the expected stair, elevator and transition edges.
6. Node and edge counts on one chosen hallway match a hand count.

## Review of the Oct 8 critiques

None of the 18 points is rejected. Five are adopted with a correction or a narrower scope: WAL mode, rounding, the single-tolerance rule, the bridge, and transition classification. The changes are folded into the sections below; this table records the verdicts.

| Critique | Verdict | Change made |
| --- | --- | --- |
| Barriers are local, attributes are per line | **Valid.** The tool cannot know where along a line a step or narrow door sits | Tracers end the line at each barrier and trace the barrier stretch as its own short feature (Tracing step 1, review checklist) |
| Topological editing across floors and buildings | **Valid**, though it only bites from week 3, when a second Dow floor exists. Adopted now so the habit is set before tracing starts | Edit through per-floor filtered layers; only the floor being edited is in edit mode and snappable (QGIS Step 7) |
| pyproj axis order | **Valid.** Without `always_xy=True`, EPSG:4326 output is latitude first | `always_xy=True` and a known-point test |
| Package in WAL mode | **Partly valid.** Python's sqlite3 already writes rollback-journal files, so nothing made the package WAL; but nothing prevented it either | Set `journal_mode=DELETE` explicitly, `VACUUM`, assert it in a test; the app opens the file read-only and immutable |
| Rounding node keys to 1 mm | **Valid for computed points.** Vertices QGIS snaps together are bit-identical, so traced junctions were safe; projected attach points and split ends are not | Tolerance clustering (STRtree + union-find) at 1 cm, with a 2 cm cap on cluster width so near points cannot chain (D6) |
| "One tolerance consistently" | **Partly valid.** One tolerance (1 cm) now covers touching, splitting and merging. A second, larger one (0.25 m) is kept on purpose for attach snapping, because it only slides a split along one line and never joins two lines | D6 |
| Bridge assumed to be one polyline | **Valid, with one correction:** topological editing adds vertices but never splits a feature. Multi-feature bridges, mid-bridge attachments and several connectors are real problems | `connector_id` on bridge lines; the tool walks the chain; a bridge in two GeoPackages is rejected (D1, R15) |
| Vertical nodes defined twice | **Valid**; the plan contradicted itself | Attach node stays a corridor node; the landing node is the only `vertical` node (D7) |
| Package contract unspecified | **Valid** | Full `schema.sql` in this doc, signed off by B and D in week 1; manifest writes `schema_version` and `checksum` now; Swift reads coordinates as `Double` |
| `buildings.csv` missing and unvalidated | **Valid** | Added to the tree; rule R12 |
| Dead ends have no kind | **Valid.** Proposal 4.8.13 already treats dead ends as separating events, so a distinct kind earns its place | New node kind `dead_end` (D7) |
| Node collisions | **Valid**, but narrower after D7: rooms have their own nodes and stair attaches are plain, so only connector and entrance points can collide | Rejected as R13; tracer moves one point |
| Micro-edges from near-vertex attaches | **Valid**; the old facing-rooms test used identical positions, which tracers never produce | Attach positions snap to a vertex or earlier attach within 0.25 m; test uses rooms 4 cm apart |
| Ties in nearest-line projection | **Valid but minor.** At a junction both lines give the same point; the real case is a room between two parallel corridors | Lowest (file, layer, feature id) wins; warning when tied lines give different points |
| Zero-length bearing | **Valid**; spurs are flat and zero-length, so "flat edges only" was not enough | `bearing_deg` is NULL under 1 cm and on non-flat edges |
| Edge orientation and sort ties | **Valid** | Orient from lower to higher node id, then compute shape and bearing; source feature id breaks sort ties (D8) |
| Transition fields undefined | **Valid.** Doorways are exactly where width barriers live, so connectors and entrances need a width | Defaults table for spur, transition and vertical edges; optional `min_clear_width_m` on connectors and entrances |
| IOPE cannot classify transitions | **Partly valid.** After D7, end-node kinds do identify the type, but an explicit column is cheaper and survives later node changes | `transition_type` and `ref_id` columns on edges (D8) |
| Doorway join has no connector edge | **Valid** | Crossing rule for B written into the schema notes |

## Review of the engineering critiques (Oct 8)

Of the 14 points in scope (multi-door rooms are excluded by team decision), none is rejected. Three are adopted with a correction: alias normalization follows the proposal rather than the suggested default, the ordering problem is fixed by removing the dependency rather than reordering, and CI was already named in the proposal.

| Critique | Verdict | Change made |
| --- | --- | --- |
| Checksum cannot be reproduced | **Valid.** The fix goes one step further than suggested: the hash covers each float's IEEE-754 bytes, so no float is ever formatted as text and Python and Swift cannot disagree | Byte-level spec plus a shipped test vector with its expected hash (Package contract › Checksum specification) |
| Doorway gap measured in two places | **Valid.** Points 1 m apart could each sit up to 1 m off their corridor, giving a 2–3 m edge | R11 measures between the two attach nodes after snapping, the same number stored as the edge length; the check moves from VCN-2 to VCN-3 |
| Multi-door rooms | Excluded by team decision | None: one point per room, R7 unchanged |
| Suite members have no package shape | **Valid** | Each member gets a `rooms` row sharing the parent's node, floor, `space_type` and `access`; R7 covers member numbers |
| Stair and elevator edges have no length or shape | **Valid.** Proposal 4.4.1 already says the straight-line length is near zero and cost comes from 4.8.1 | `length_m` = planar distance between the two landing nodes; `shape` = those two points; `bearing_deg` NULL |
| `building` not checked against its file | **Valid** | New rule R17 |
| Crossing lines without a shared vertex | **Valid** | Warning on any crossing that is not at a shared vertex |
| Cluster position and width undefined | **Valid**; suggested defaults adopted | Lowest-source-key traced vertex sets the position; width = maximum pairwise distance |
| Circular ordering | **Valid**, fixed differently: widths now take the minimum over adjacent edges, which needs no edge ids, and every edge gets a source key, including spurs and transitions | VCN-3 step 12, defaults table |
| Connector transition fields vague | **Valid** | Minimum over every corridor edge at both attach nodes; name = owning side's, else far side's, never joined |
| Alias format missing | **Partly valid.** Semicolons are already the proposal's separator (4.2.5). The suggested "collapsed whitespace" key conflicts with proposal 4.4.1 and 4.8.3, which remove spaces, dots and dashes; the proposal wins because IOPE-1 normalizes input the same way | `alias_key` = NFKC, lower case, spaces, dots and dashes removed ("G.G. Brown 1571" → `ggbrown1571`) |
| Manifest values have no formats | **Valid** | Format table under Package output |
| Does the build stop after VCN-1? | **Valid**, generalized | Each stage reports all its own problems; the build stops at the end of the first stage that found any |
| Environment pieces missing | **Mostly valid.** Proposal 4.1.3 already names GitHub Actions; the plan just did not repeat it | `environment.yml`, workflow file, root discovery rule |
| Inputs unspecified | **Valid** | `buildings.csv` contents; floorplan source and PDF rasterization rule |

## Review of the second engineering round (Oct 8)

Of 14 points, 12 are adopted, 1 is adopted in a different form (connectivity is checked over the whole graph, not per floor), and 1 is rejected (R14 cannot reject valid geometry, because every edge is a straight segment). The reviewer's reproduction of the checksum vector and the UTM test point confirms both.

| Critique | Verdict | Change made |
| --- | --- | --- |
| "Reuse last value" carries barrier values onto the next feature | **Valid**, and a direct contradiction of the barrier rule | Reuse turned off per field for `step_free`, `min_clear_width_m`, `width_m` and `name`; validator warns on any feature over 2 m with `step_free = no` or a `min_clear_width_m`; S1 practice checks it |
| `suite_parent` foreign key fails on insert | **Valid**; reproduced: a member that sorts before its parent fails immediately | One explicit transaction with `PRAGMA defer_foreign_keys=ON`, fixed table order; foreign keys still checked at commit (also reproduced) |
| Duplicate alias keys crash the build | **Valid** | Keys deduplicated per room after normalizing; empty keys dropped |
| PNGs written before VCN-3 can reject | **Valid** | All output staged in `build.tmp/`, moved into `build/` only after the package is final |
| Nothing checks connectivity | **Valid, adopted as a rejection, but over the whole graph, not per floor.** A floor can legitimately be split and joined through another floor's stairs. This is the proposal's own coverage report (4.9.1) moved into the build, not the full verifier proposal 3.4 rejected | R18 |
| Geometry types unchecked | **Valid** | R19: a single, non-empty, 2D LineString or Point only |
| Edge geometry source ambiguous | **Valid** | `length_m` and `shape` come from final node coordinates |
| `coverage` value for this build | **Valid** | `skeletal`, stated |
| `connectors` row `name` and `access` | **Valid** | Same rules as the transition edge |
| `connector_id` not checked against its points | **Valid**, and it hides a further gap: two doorways between the same two floors would need the same id | R5 extended: the id must name both points' building and floor label, buildings must differ, optional `-A`, `-B` suffix for a second join; regex allows letter floor labels |
| "Two vertices within 5 cm" unclear | **Valid** | Distinct vertices on the same floor, on any line, more than 0 and under 5 cm apart |
| R14 can reject two lobby paths around a column | **Rejected.** Every vertex becomes a node, so every edge is one straight segment. Two edges joining the same two nodes are therefore the same segment, traced twice; paths around a column have bends, and so different nodes | R14 simplified to "two traced edges join the same two nodes" |
| Attach snapping ignores touch points | **Valid** (rare with topological editing) | Touch points become snap targets in VCN-3 step 2 |
| `floors.csv` type detection in QGIS | **Valid** | Load with field-type detection off |

## Review of the final round (Oct 8)

Both points are valid and adopted.

| Critique | Verdict | Change made |
| --- | --- | --- |
| Corridor lines don't reach a side-wall doorway | **Valid.** Centrelines sit 1 to 1.5 m from the wall, so points on them end up 2 to 3 m apart and fail R11, while points at the threshold risk R4 | A short stub hallway on each side from the centreline to the threshold, with the connector point at its end; same advice for entrances in wide lobbies; checklist and doorway test updated |
| `shape`'s 3 decimals contradict the exact-match test | **Valid** | Node coordinates are rounded to the millimetre after clustering, and `length_m`, `bearing_deg` and `shape` use the rounded values. Checked on a million UTM-range values: writing a rounded value with three decimals and reading it back gives the identical double every time. Clusters are over 1 cm apart, so rounding can never merge two nodes |

## Changes from the proposal revision (Oct 12)

The revised proposal moves most of its scope (ranking into the skeletal milestone, indoor positioning to Stretch Goal 2), but it also rewrites the map conventions this feature implements. Twelve changes reach VCN-1–3; the plan now follows the proposal on each, and several replace earlier plan decisions.

| Proposal change (section) | Effect on this plan |
| --- | --- |
| One GeoPackage **per floor** (`DOW_2.gpkg`, `GGBL_1.gpkg`) plus `OUTDOOR.gpkg`; a feature's building and floor must match its file name (4.2.2, 4.2.9) | Files renamed; the per-floor filtered layers in QGIS are no longer needed; R17 now checks building and floor against the file name |
| Every point gets its own feature node joined to a corridor **attach** node: a spur for rooms, a transition for landings, connector ends and entrances (4.2.3) | Connector and entrance points no longer turn their attach node into a connector or entrance node. R13 (two points on one node) is removed, since each point now has its own node |
| Node kinds are `junction`, `attach`, `room`, `vertical`, `connector`, `entrance`, `stop`; **bends are shape points on an edge, not nodes** (4.4.1) | Edges become polylines. `bend` and `dead_end` are dropped; every other corridor node is a `junction`, and its degree comes from its edges (IOPE-4 already counts edges) |
| Connector crossing = attach → transition (2.5 s) → connector node → connector edge(s) → connector node → transition (2.5 s) → attach (4.2.7, 4.8.1) | D2 rewritten: the doorway gap becomes one `connector` edge between the two connector nodes, so `take_connector` now has an edge to fire on in a doorway join too |
| Transition edges always run attach node (from) → feature node (to); new `exit_only` on edges, `no_reentry` on stair landings, `exit_only` on entrances (4.2.6, 4.2.7, 4.4.1, 4.8.1) | D8 rewritten: spur and transition edges are oriented attach → feature, all others lower → higher id. New fields added to the template, forms, schema and tests |
| `min_clear_width_m` may be empty, meaning **not surveyed**, never defaulting to `width_m` (4.2.10, 4.4.1, 4.8.1) | Column made nullable; the "minimum of neighbouring edges" default is gone |
| `start_bearing_deg` and `end_bearing_deg` replace `bearing_deg` (4.4.1) | Schema, VCN-3 and tests updated |
| Levels are decimals (half-levels such as 1.5); level 1 is the lowest floor with a street-level entrance (4.2.8) | `level` is REAL everywhere; Dow 2 and GGBL 1 stay at level 2, since Dow 1 is one level below them |
| Stable IDs sort nodes by (file, layer, x, y, kind, traced key) and edges by (end ids, kind, shape hash); a leftover tie fails the import; nothing uses QGIS feature ids (4.5.1) | Numbering rewritten to the proposal's keys; R14 becomes the tie rule, so two lobby paths around a column (different shapes) pass while a line traced twice fails |
| Attach positions reuse an existing vertex within **0.5 m** (4.2.3) | ATTACH tolerance raised from 0.25 m to 0.5 m |
| A doorway narrower than about 0.9 m: split the hallway about 0.5 m either side (4.2.3, 4.2.10); a room with several doors gets one point at its main door (4.2.3); `entrance_class` loses `card_access` (4.2.7) | Tracing steps, forms and allowed values updated |
| Warped floorplans are **clipped to the building**, north-up, and Dow 2 and GGBL 1 are drawn together on one canvas (4.2.1); only affine transforms (4.2.1) | Clipping step added to georeferencing, so the two images do not overlap |

`buildings` also gains `footprint`, `indoor_mapped` and `destination_node_id` (4.5.1). They are in `schema.sql` now, empty where CX-1 or CX-A2 fills them later, so the schema does not need a version bump in week 4.

Three differences remain on purpose and should be written back into the proposal (Open items): the import rejects a disconnected network (R18) although 4.2.9 says the tool does not check connectivity; edges keep `transition_type` and `ref_id`; and the georeferencing fallback is QGIS **Polynomial 1**, which is affine, although 4.2.1 says "never polynomial". 4.2.1 also names "Linear", which in QGIS cannot rotate, so it would leave even our north-up plans 1.8° off the grid.

## Decisions this plan makes

The proposal leaves five details open or slightly inconsistent for a two-floor build. This plan settles them as below; change any of them before tracing starts, not after.

| # | Issue | Decision | Why |
| --- | --- | --- | --- |
| D1 | 4.2.7 describes only a bridge, with a corridor between the buildings | Support both. **Doorway join** (Dow–GGBL, settled Oct 8): no connector line is traced; the tool joins the two connector nodes with one `connector` edge whose length is the gap, at most 1.0 m. **Bridge join** (deferred until one is traced): one or more `kind = connector` hallway lines running from one connector point to the other, all in one floor file (4.2.7); their ends merge into the connector nodes, within 0.5 m on the owning side and 1.0 m on the far side | Every crossing has the same shape in the graph, whichever kind of join it is |
| D2 | How the crossing is costed and announced | attach → transition (2.5 s) → connector node → connector edge(s) → connector node → transition (2.5 s) → attach, exactly as 4.2.7 and 4.8.1 describe | 5 s per crossing in either direction; the far-side connector node is where the new building and floor label are announced |
| D3 | 4.2.9 rejects a `vlink_id` with one landing, but only one floor per building is traced | Leave the `vertical` layer **empty** for this build. Tracers may sketch stair and elevator positions in `vertical_draft`, which the tool ignores | Avoids weakening the rejection rule; the drafts save a site revisit later |
| D4 | Where lines are split | Tracers guarantee a **shared vertex** at every junction. The tool splits lines only where lines meet and where points attach; plain bends stay shape points on the edge (4.4.1). Tracers **do** end a line at every local barrier, because only they know where it is | No missed junction splits; barriers stay where the tracer saw them |
| D5 | Shared tables | `map/floors.csv` (level may be a half number) and `map/buildings.csv` (`building_id`, `name`), both validated | CSV diffs cleanly in git and loads in QGIS as a lookup table |
| D6 | Tolerances | **1 cm** for touching, splitting and node merging, by clustering (never by rounding); a cluster wider than 2 cm is rejected. **0.5 m** attach snap to an existing vertex or attach position (4.2.3). **1.0 m** maximum point-to-line distance (4.2.9) | Clustering has no bucket boundaries; the width cap stops near points chaining |
| D7 | Node kinds | Proposal kinds only (4.4.1). Every point gets its own feature node (`room`, `vertical`, `connector`, `entrance`) on a spur or transition from an `attach` node. Every other corridor node (line ends, meeting points, barrier boundaries) is a `junction`; whether it is a real junction is its edge count, not counting spurs and transitions, the same rule IOPE-4 uses | Matches the proposal's schema; no kind can disagree with the edge count |
| D8 | Edge type and orientation | Spur and transition edges run attach (from) → feature (to), as 4.8.1 needs for direction-dependent costs and `exit_only`. All other edges run lower → higher node id. Edges also carry `transition_type` and `ref_id` | IOPE reads the cost rule straight off the edge; shapes and bearings always follow from → to |
| D9 | The package format is described only in prose | `tools/convert/a2b_convert/schema.sql` (below) is the contract. Changing it needs B and D to agree and bumps `schema_version` | B and D build against it from week 1 |
| D10 | File layout (4.2.2) | One GeoPackage per floor, `<BUILDING>_<label>.gpkg`; each file holds one floor, so snapping and topological editing can never reach another floor | Replaces the earlier per-building files with filtered layers |

&#91;embedded content: connector join · bridge and doorway cases\]

Each side pays 2.5 s on its transition edge, so every crossing costs 5 s in either direction. Dow–GGBL uses the doorway case.

Room spur edges are always `access = public` and step-free; a private room is hidden from search by its room record, not by its spur.

## Repository layout

Everything for this feature lives under `map/` and `tools/convert/` in the team repo.

```
.github/workflows/map.yml    CI: pytest + build on map/ or tools/convert/ changes
map/
  a2b_tracing.qgz            QGIS project (relative paths)
  floors.csv                 shared floors table (D5)
  buildings.csv              building_id, name (D5)
  gpkg/
    _TEMPLATE.gpkg           empty layers + saved forms and styles
    DOW_2.gpkg               Dow floor 2: hallways, rooms, vertical, connectors, entrances
    GGBL_1.gpkg              GGBL floor 1: same five layers
    OUTDOOR.gpkg             outdoor paths, entrance links, footprints (CX-1, week 4)
  plans/
    raw/DOW_2.png            source floorplans as received, never edited (PDF kept too, if any)
    raw/GGBL_1.png
    gcp/DOW_2.png.points     Georeferencer control points
    gcp/GGBL_1.png.points
    warped/DOW_2.tif         georeferenced, clipped GeoTIFFs (EPSG:32617)
    warped/GGBL_1.tif
    osm_buildings.gpkg       building outlines for control points and clipping
tools/convert/
  environment.yml            conda-forge environment, GDAL version pinned (4.5.1)
  pyproject.toml             package metadata; tool_version lives here
  a2b_convert/
    __main__.py              CLI: python -m a2b_convert build [--root] [--build-number]
    schema.sql               package contract (D9), shared with the app team
    checksum.py              checksum_v1 reference implementation
    load.py                  read GeoPackages, CSVs, rasters
    validate.py              VCN-1 rules
    align.py                 VCN-2 levels and connector pairing
    graph.py                 VCN-3 attach, split, cluster, nodes, edges
    write.py                 SQLite package + bundled floorplan PNGs
  tests/
    fixtures/make_fixtures.py
    vectors/checksum_v1.sqlite
    vectors/checksum_v1.sha256
    test_validate.py  test_align.py  test_graph.py  test_write.py  test_checksum.py
build/                       output, git-ignored
  a2b_map.sqlite
  floorplans/DOW_2.png  GGBL_1.png
```

**Git rules for GeoPackages.** A `.gpkg` is a binary SQLite file, so git cannot merge two people's edits.

- One person edits a given floor file at a time. Claim it in the tracing schedule (4.1.1) before opening it.
- Close QGIS (or remove the layers) before committing, so the `-wal` and `-shm` side files are folded back in.
- Add `*.gpkg-wal`, `*.gpkg-shm`, `*.aux.xml` and `build/` to `.gitignore`.

## QGIS setup

Everyone uses **QGIS 4.2 LTR** and the shared project file, so forms, snapping and measurements behave the same on every laptop. 4.2 is the first 4.x long-term release; a project saved in 4.x does not open cleanly in 3.x, so do not mix versions.

Click-by-click setup and tracing steps, from a fresh install: Tracer runbook

### Step 1: Install (each person, about 15 min)

1. Install QGIS 4.2 LTR from qgis.org (Windows: the standalone LTR installer; macOS: the LTR package). Check Help › About.
2. Plugins › Manage and Install Plugins › install **QuickOSM** (used once, to fetch building outlines for control points; if it is not offered for 4.2, skip it and use the Step 3 fallback).
3. Settings › Options › Digitizing:
   - Leave **Suppress attribute form pop-up** unchecked, so the form appears after every feature.
   - Geometry validation: **QGIS**.
   - Which values carry over to the next feature is set per field in Step 6, not here, so barrier values never leak onto the next corridor.

### Step 2: Create the project (map lead, once)

1. Project › New, then Project › Properties.
2. **CRS** tab: choose **WGS 84 / UTM zone 17N (EPSG:32617)**.
3. **General** tab:
   - Save paths: **Relative**.
   - Measurements › Ellipsoid: **None / Planimetric**. This makes the Measure tool report flat UTM meters, the same numbers the conversion tool computes. Without it, the 0.1 m length check can fail for no real reason.
   - Units for distance: **Meters**.
4. Layer › Add Layer › Add Delimited Text Layer: load `map/floors.csv` with **No geometry**. Under Record and Fields Options, uncheck Detect field types, so floor\_label stays text ("2", not 2) and the dropdowns and filters match. Name the layer `floors`.
5. Save as `map/a2b_tracing.qgz`.

Starting contents of `floors.csv`. Dow floor 1 is one physical level below Dow 2 and GGBL 1, so with Dow 1 as level 1, Dow 2 and GGBL 1 are level 2 (4.2.8: level 1 is the lowest floor with a street-level entrance; half-levels such as 1.5 are allowed). Heights are placeholders:

```csv
building,floor_label,level,floor_height_m,floorplan_file,notes
DOW,2,2,4.0,DOW_2.png,doorway join to GGBL 1 (DOW2-GGBL1)
GGBL,1,2,4.0,GGBL_1.png,
```

Starting contents of `buildings.csv` (names confirmed Oct 8):

```csv
building_id,name
DOW,Herbert H. Dow Building
GGBL,GG Brown Laboratory
```

### Step 3: Basemaps for control points (map lead, once)

1. Browser panel › XYZ Tiles › double-click **OpenStreetMap**.
2. Browser panel › XYZ Tiles › right-click › New Connection. Name: `Esri World Imagery`. URL: `https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}`.
3. Zoom to Dow and GGBL. Vector › QuickOSM › QuickOSM: Key `building`, value blank, extent **Canvas Extent**, Run.
4. Right-click the result › Export › Save Features As: GeoPackage `map/plans/osm_buildings.gpkg`, CRS **EPSG:32617**. Remove the temporary layer and add the saved one. Without QuickOSM, skip steps 3 and 4 and click building corners on the Esri imagery in Step 4 instead; it is less precise, so work harder on the residuals.

The OSM outlines give exact vertices to snap control points to. They may sit 0.5 to 1 m off the true walls; that is acceptable, because agreement between the two buildings matters more than absolute position.

### Step 4: Georeference the two floorplans (map lead, about 1 h each)

Do **GGBL 1 first**, then Dow 2, so Dow can be tied to GGBL at the connector.

**Source images.** Use the PNG floorplans the proposal is built on, copied unchanged into `plans/raw/`. If Facilities sends PDFs instead, keep the PDF in `plans/raw/` and rasterize the floor's page with `pdftoppm -r 300 -png`. One pixel should cover no more than 2.5 cm of ground, which needs a DPI of about the plan's scale denominator: 300 DPI suffices down to 1:300; a 1:500 plan needs 500 DPI. A vector PDF can be rasterized at any DPI, so err high.

**North-up plans still need rotating.** All floorplans are drawn with true north up. The map grid (UTM zone 17N) is not: at North Campus, grid north sits about 1.8° from true north (grid convergence, computed for 42.29° N, 83.71° W), which is about 3 m across a 100 m building. Helmert fits that rotation from the control points, so it stays the transform. QGIS "Linear" only shifts and scales, so it would leave the plan 1.8° off. QGIS does not display the fitted rotation (the Rotation box under the GCP table only turns the view), so check the result instead: after warping, the plan's outer walls should sit on the OSM outline. Also check that Dest. X and Dest. Y read about 277,000 and 4,685,000; values near −9,318,000 and 5,205,000 mean the project is still in EPSG:3857, which also inflates the residuals by about 1.35×.

1. Turn on snapping to `osm_buildings` vertices only (Step 7 explains the snapping panel).
2. Layer › Georeferencer. File › Open Raster › `map/plans/raw/GGBL_1.png`.
3. Settings › Transformation Settings:
   - Transformation type: **Helmert** (rotation, uniform scale, shift; keeps the plan's shape)
   - Target CRS: **EPSG:32617**
   - Output raster: `map/plans/warped/GGBL_1_full.tif`
   - Resampling: **Nearest neighbour** (keeps line drawings crisp)
   - Compression: **LZW**; check **Use 0 for transparency when needed**
   - Check **Set target resolution**: 0.05 horizontal, −0.05 vertical (5 cm per pixel)
   - Check **Load in project when done**
4. Settings › Configure Georeferencer › Residual units: **Map units**.
5. Add 4 to 6 control points on exterior building corners, spread around the outline and not in a line. For each: Edit › Add Point, click the corner on the plan, choose **From Map Canvas**, click the snapped OSM corner.
6. Read the residuals in the GCP table. Target (proposed): mean under 0.5 m and no point over 1.0 m. Delete an outlier and replace it. If Helmert cannot get there with good points, the plan is unevenly scaled: switch to **Polynomial 1**, QGIS's full affine transform. Never use Polynomial 2 or 3 or thin plate spline, which bend corridors (4.2.1).
7. File › Save GCP Points As › `map/plans/gcp/GGBL_1.png.points`.
8. File › Start Georeferencing.
9. **Clip to the building** (4.2.1). In the main window, select GGBL's outline in `osm_buildings`, then Raster › Extraction › **Clip Raster by Mask Layer**: input `GGBL_1_full.tif`, mask `osm_buildings` with **Selected features only** checked, keep the source resolution, output `map/plans/warped/GGBL_1.tif`. Dow 2 and GGBL 1 are drawn together on one canvas in the app, so unclipped images would cover each other.
10. Repeat steps 2 to 9 for `DOW_2.png`, adding one extra **tie point**: the connector doorway on the Dow plan, matched to the same doorway on the warped GGBL image.
11. Check: the connector doorway lines up within 0.5 m across the two images, and one long corridor measured with the Measure tool matches a tape or laser measurement within 1% (proposed).
12. Set both clipped layers to 60% opacity (Layer Properties › Transparency) and remove the `_full` layers from the project.

Later floors of the same building use the same map coordinates for their control points, so floors stack exactly, but each PNG gets its own pixel picks (4.2.1): load that building's `.points` file and move only the image-side points.

### Step 5: Build the GeoPackage template (map lead, about 1 h)

Layer › Create Layer › New GeoPackage Layer. Database: `map/gpkg/_TEMPLATE.gpkg`. CRS: **EPSG:32617**. No Z or M. For every layer after the first, keep the same database and choose **Add New Layer** when asked (never Overwrite).

| Layer | Geometry | Fields (name · type · length) |
| --- | --- | --- |
| `hallways` | Line | building · text · 8; floor\_label · text · 8; access · text · 12; kind · text · 16; covered · text · 3; width\_m · decimal; name · text · 80; step\_free · text · 3; min\_clear\_width\_m · decimal |
| `rooms` | Point | building · text · 8; floor\_label · text · 8; room\_number · text · 10; space\_type · text · 16; access · text · 12; display\_name · text · 80; aliases · text · 200; suite\_members · text · 100 |
| `vertical` | Point | building · text · 8; floor\_label · text · 8; vlink\_id · text · 24; kind · text · 10; access · text · 12; name · text · 80; no\_reentry · text · 3 |
| `connectors` | Point | building · text · 8; floor\_label · text · 8; connector\_id · text · 24; access · text · 12; step\_free · text · 3; entry · text · 12; name · text · 80 |
| `entrances` | Point | building · text · 8; floor\_label · text · 8; entrance\_id · text · 24; entrance\_class · text · 16; step\_free · text · 3; entry · text · 12; exit\_only · text · 3; name · text · 80 |
| `vertical_draft` | Point | the same fields as vertical (building, floor\_label, vlink\_id, kind, access, name, no\_reentry) plus note · text · 120; ignored by the tool (D3), and copied into vertical unchanged once a second floor of the building is traced |

Every field above is one the proposal lists (4.2.4 to 4.2.10), apart from the scratch layer `vertical_draft` (D3). Every floor file holds the same layers, so `covered` (used only by outdoor lines) and the empty `vertical` layer stay in the indoor files too (4.2.2). A narrow doorway's width is never stored on a connector or entrance point: it goes on the short hallway segment through the door (4.2.3).

### Step 6: Attribute forms and constraints (map lead, about 1 h)

For each layer: Layer Properties › Attributes Form. Select a field, set its **Widget Type**, then its **Constraints** and **Default** as below. Check **Enforce** on every constraint so QGIS refuses to save a bad feature, rather than the tool finding it later.

| Field | Widget | Constraint (enforced) | Default |
| --- | --- | --- | --- |
| building | Value Map: BBB, DOW, GGBL, EECS | Not null | set per floor file (below) |
| floor\_label | Value Relation: layer `floors`, key and value `floor_label`, filter `"building" = current_value('building')` | Not null | set per floor file (below) |
| access | Value Map: public, private, service (rooms, connectors, vertical: public, private only) | Not null | `'public'` |
| kind (hallways) | Value Map: corridor, lobby, connector, outdoor, entrance\_link | Not null | `'corridor'` |
| kind (vertical) | Value Map: stair, elevator, ramp | Not null | none |
| connector\_id (connectors) | Text Edit | Not null; `regexp_match("connector_id", '^[A-Z]+[A-Za-z0-9]+-[A-Z]+[A-Za-z0-9]+(-[A-Z])?$')` | `'DOW2-GGBL1'` |
| covered | Value Map: yes, no, allow NULL | `"kind" NOT IN ('outdoor','entrance_link') OR "covered" IS NOT NULL` | none |
| width\_m | Range 1.0 to 20.0, step 0.5, allow NULL | none beyond the range | none (tool uses 2.5) |
| min\_clear\_width\_m (hallways only) | Range 0.6 to 20.0, allow NULL | none beyond the range | none: empty means not surveyed |
| step\_free | Value Map: yes, no | Not null | **none**: a tracer chooses on every feature; never carried over (below) |
| entry | Value Map: open, card\_access | Not null | `'open'` |
| exit\_only (entrances), no\_reentry (vertical) | Value Map: yes, no | Not null | `'no'` |
| room\_number | Text Edit | Not null; Unique; `regexp_match("room_number", '^[A-Za-z0-9-]{1,10}$')` | none |
| space\_type | Value Map: classroom, lecture\_hall, lab, office, study, restroom, dining, other | Not null | `'classroom'` |
| aliases, suite\_members | Text Edit | none | none |
| entrance\_id | Text Edit | Not null; Unique; `regexp_match("entrance_id", '^(BBB\|DOW\|GGBL\|EECS)-E-[A-Z0-9-]+$')` | none |
| entrance\_class | Value Map: main, secondary, emergency\_only, service (card access goes in `entry`) | Not null | `'main'` |
| vlink\_id | Text Edit | Not null; `regexp_match("vlink_id", '^(BBB\|DOW\|GGBL\|EECS)-(STAIR\|ELEV\|RAMP)-[A-Za-z0-9]+$')` | none |

**Carry-over, per field.** In Attributes Form, select each field and set **Reuse last entered value**: on for `building`, `floor_label`, `access`, `kind`, `space_type`, `entrance_class` and `entry`; off for `step_free`, `min_clear_width_m`, `width_m`, `name`, `room_number`, `aliases`, exit\_only, no\_reentry and every id. Otherwise a barrier stretch's `step_free = no` and 0.8 m width would silently land on the next corridor. In the S1 practice trace, check that the form after a barrier stretch shows `step_free` empty.

Then save the forms into the file: Layer Properties › Style (bottom left) › **Save as Default** › **Datasource Database**, for every layer. Remove the template layers from the project and, in your file manager, copy `_TEMPLATE.gpkg` to `DOW_2.gpkg` and `GGBL_1.gpkg`. Add each file's layers, set the defaults building = `'DOW'`, floor\_label = `'2'` (or `'GGBL'`, `'1'`) on every layer, and **Save as Default › Datasource Database** again, so each floor file carries its own defaults.

### Step 7: Snapping and topology (saved in the project)

1. **Per-floor layers.** Each GeoPackage holds exactly one floor (D10), so no filters are needed: add `DOW_2.gpkg` and `GGBL_1.gpkg` (Layer › Add Layer › Add Vector Layer, all six tables each) and rename the layers `DOW2_hallways`, `DOW2_rooms`, … `GGBL1_entrances`, because the styling expressions in Step 8 refer to these names.
2. View › Toolbars › **Snapping Toolbar**. Turn snapping on (magnet icon). Mode: **Advanced Configuration**.
3. In the layer list, make **only the hallways layer of the floor you are editing** a snap target: type **Vertex and Segment**, tolerance **0.5**, units **map units** (meters here). Every other layer is off, including the other building's hallways. When you place the far-side connector point, switch the target to that building's hallways layer.
4. Keep only the layers of that one floor in edit mode. Turn on **Topological Editing** (a line ending on another line's segment adds a shared vertex to it) and **Snapping on Intersection**.
5. `osm_buildings` is a snap target (Vertex) only while georeferencing.

### Step 8: Review styling (map lead, 30 min)

- `*_hallways`: rule-based style. Public solid dark line; private dashed red; service dotted grey; `kind = 'connector'` thick blue; `step_free = 'no'` orange.
- `*_rooms`: small dot labeled with `room_number`.
- **Live 1 m check** on every point layer: add a rule drawing a large red ring when the point is too far from a hallway. For Dow rooms: `array_length(overlay_nearest('DOW2_hallways', $id, max_distance:=1.0)) = 0`. Use the far building's hallway layer for the far-side connector point.
- Settings › Options › Digitizing › Vertex markers: **Cross**, shown on all layers, so missing junction vertices are visible.
- Save the project.

**Setup is done when** (S1) all four people have traced one test hallway and one room in a scratch copy of `_TEMPLATE.gpkg`, and `python -m a2b_convert validate` accepts it.

## Tracing Dow 2 and GGBL 1

Trace in a fixed order, hallways first, because every point must snap onto a finished hallway network. Expect about 3 to 4 hours per floor for a first-time tracer.

1. **Hallways.** Toggle editing on the floor's own layer (`DOW2_hallways` or `GGBL1_hallways`), use Add Line Feature.
   - Click down the middle of each corridor. Add a vertex only where the corridor bends; a straight run is one segment. Bends stay shape points on one edge; they never become nodes.
   - Where a corridor meets another, end on it or cross it with snapping active, so the vertex is shared. A purple snap marker means you hit it.
   - Lobbies and atria: 2 to 4 lines along the natural walking paths, joined to the corridors around them.
   - Do not draw into rooms, private stairs, shafts or mechanical rooms. A corridor serving only private space is drawn with `access = private`.
   - Fill the form each time: `kind`, `access`, `step_free`, and `min_clear_width_m` only where it was measured. Empty means not surveyed, never wide.
   - **End the line at every local barrier.** A step, short stair or ramp steeper than 1:12 gets its own short feature, about as long as the barrier is deep, tagged `step_free = no`. A doorway narrower than about 0.9 m gets its own segment from about 0.5 m before it to 0.5 m after it, with its `min_clear_width_m` (4.2.3). Continue the corridor as a new feature on the far side. Never mark a whole corridor for one barrier: it would make the entire corridor unusable for step-free routes.
2. **The connector.** Dow–GGBL is a doorway join (D1): no corridor runs between the buildings, so no connector hallway line is drawn. If the doorway is in a side wall rather than straight ahead down a corridor, draw on each side a short stub hallway (`kind = corridor`, in that floor's file) from the corridor centreline straight to the threshold, and put that side's connector point on the stub's end. Without the stubs the two points sit a corridor-width apart and fail R11.
   - Place two `connectors` points, both `connector_id = DOW2-GGBL1`: one in `DOW2_connectors`, one in `GGBL1_connectors`, on either side of the doorway threshold and no more than 1 m apart, each tagged with its own building and floor label (Dow `2`, GGBL `1`).
   - Set `entry` to `card_access` if a card reader controls it, and `step_free` honestly. If the doorway is narrower than about 0.9 m, record its width on the hallway segment through it (the stub, or the corridor's last metre), like any narrow door.
3. **Entrances.** One point per exterior door on these two floors, on the corridor just inside the door; if the door is off to one side of a wide lobby, draw a short stub hallway to it and put the point at the stub's end. Set `entrance_class` (card access goes in `entry`, not the class) and `exit_only = yes` for a door that only lets people out. A narrow door's width goes on the hallway segment just inside it. `emergency_only` and `service` doors are traced but never routed.
4. **Rooms.** One point per routable room, snapped onto the corridor directly outside its door (Snap to segment; it does not need a vertex). A room with several doors gets one point, outside the main door most people use (4.2.3).
   - `room_number` exactly as on the door sign. Suite rooms reached through another room get no point; list them in the parent's `suite_members` separated by semicolons.
   - Add `aliases` only for names people actually use, separated by semicolons ("Chrysler auditorium"); building and number variants are generated later by VCN-4.
   - Points within 0.5 m of a vertex or of each other share one attach node; each still gets its own room node, so this needs no care.
5. **Stairs and elevators (optional sketch).** Drop a point in `vertical_draft` at each public stair and elevator door, with a note ("east stairs"; "locks from stair side" where re-entry is blocked). It will be moved into `vertical` when a second floor of the building is traced.
6. **Run the validator** and fix everything it reports before asking for review.

### Second-person review checklist (S2)

The reviewer did not trace the floor and works from the raw PNG at 100% opacity, then the trace on top.

- [ ] Every public room on the plan has exactly one point, with the right number.
- [ ] No corridor on the plan is missing; no line runs through a wall or a room.
- [ ] Every junction shows a single shared vertex marker (zoom to about 1:100).
- [ ] Every point shows no red 1 m warning ring.
- [ ] Every step, short stair, steep ramp and narrow door seen on the walk is its own short feature. No long feature is marked `step_free = no` or narrow unless the whole stretch truly is.
- [ ] `access` looks right on every segment.
- [ ] Both connector points exist with `DOW2-GGBL1`, one on each side of the doorway (at the end of a stub reaching the threshold, if the doorway is in a side wall), within 1 m of each other.
- [ ] Entrance classes match the doors (main, secondary, card access, emergency only, service).
- [ ] The validator passes with zero rejections.

## Conversion tool

The tool is a Python package run on laptops and in CI. It reads every GeoPackage, `floors.csv` and the warped floorplans, and writes `build/a2b_map.sqlite` plus the bundled PNGs. It never edits the source files.

**Environment.** Python 3.11+ from conda-forge, pinned in `tools/convert/environment.yml`: `gdal`, `shapely` (2.x), `pyproj`, `pytest`. GDAL from conda-forge avoids the usual pip build failures on macOS and Windows. CI is GitHub Actions (proposal 4.1.3): `.github/workflows/map.yml` runs on `ubuntu-latest` with the same environment file, runs pytest and a full build on every push touching `map/` or `tools/convert/`, and uploads `build/` as a workflow artifact. The CLI finds the repository by walking up from the current directory to the first folder containing `map/floors.csv`; `--root` overrides that.

**Commands.**

- `python -m a2b_convert validate` runs VCN-1 only. Tracers run it before asking for review.
- `python -m a2b_convert build` runs VCN-1 to VCN-3 and writes the package. Any rejection prints every problem found, then exits with code 1 and writes nothing.

### VCN-1: Import and validation (S3)

1. Find `map/gpkg/<BUILDING>_<label>.gpkg` floor files (skip `_TEMPLATE.gpkg`; `OUTDOOR.gpkg` is read from week 4, CX-1). Open each with OGR and require the five layers `hallways`, `rooms`, `vertical`, `connectors`, `entrances`. Other layers, such as `vertical_draft`, are ignored.
2. Read `floors.csv` and `buildings.csv` with every column as text, converting types explicitly. Check that `level` is a whole or half number, `floor_height_m` is 2.5 to 8.0, every floor file has a row and its warped `plans/warped/*.tif` exists, and every building in the floor files has a named row in `buildings.csv`.
3. Check every feature against the rules below, including its geometry type (R19) and that its `building` and `floor_label` match the file name (R17). Collect all failures as (file, layer, feature id, rule, message). Feature ids appear only in messages; nothing in the package depends on them (4.5.1).
4. Also report **warnings** that do not stop the build:
   - a line end within 0.5 m of another line without touching it (a missed snap);
   - two lines crossing anywhere other than at a shared vertex (a missed junction);
   - two distinct vertices in one file, more than 0 and under 5 cm apart (shared vertices are exactly 0 apart and never warn);
   - a point equally close to two lines that project to different places (a room between parallel corridors);
   - a hallway feature longer than 2 m with `step_free = no` or a `min_clear_width_m` set (a barrier value probably applied to a whole corridor).
5. **Stage gating.** VCN-1, VCN-2 and VCN-3 each run to completion and report every rejection they find. The build stops at the end of the first stage with any rejection, exits with code 1 and leaves `build/` untouched, because later rules assume clean input.

| Rule | Rejected when | Stage | Source |
| --- | --- | --- | --- |
| R1 | A required field is empty, including `step_free` and `entry` | VCN-1 | 4.2.9, 4.2.10 |
| R2 | A value is not in its allowed list or range (including `entrance_class` without `card_access`, `kind` with `ramp` and `entrance_link`, `exit_only` and `no_reentry` yes/no) | VCN-1 | 4.2.9 |
| R3 | `floor_label` is not in `floors.csv` for that building | VCN-1 | 4.2.9 |
| R4 | A point is more than 1.0 m from every hallway line in its own floor file | VCN-1 | 4.2.9 |
| R5 | A `connector_id` is used by one point or by more than two; the two points are in the same building; or the id is not `<building><floor_label>-<building><floor_label>` naming the two points (owning side first), with an optional `-A`, `-B` … suffix when two joins link the same floors | VCN-1 | 4.2.9 |
| R6 | A `vlink_id` has only one landing | VCN-1 | 4.2.9 |
| R7 | A `room_number` or `entrance_id` repeats within a building, counting suite members listed in `suite_members` | VCN-1 | 4.2.9 |
| R8 | A hallway line has fewer than two vertices or zero length | VCN-1 | 4.2.9 |
| R9 | A layer or warped floorplan is not EPSG:32617, or a floorplan is not north-up | VCN-1 | 4.2.9, 4.2.1 |
| R12 | `buildings.csv` is missing a building used in the floor files, or a name is empty | VCN-1 | D5 |
| R17 | A feature's `building` or `floor_label` does not match its file name (`DOW_2.gpkg` holds only DOW floor 2), or OUTDOOR and OUT are not used together | VCN-1 | 4.2.9 |
| R19 | A geometry is null or empty, multipart, curved, or has Z or M values; hallways must be single 2D LineStrings and all other layers single 2D Points | VCN-1 | review |
| R10 | The two sides of a connector are on different levels | VCN-2 | D1 |
| R15 | A `kind = connector` line does not run between the two points of one connector pair; the lines of one bridge sit in two floor files; or the chain is not connected, or its ends are more than 0.5 m (owning side) or 1.0 m (far side) from the connector points | VCN-2, VCN-3 | 4.2.7 |
| R11 | Doorway join: the gap between the two connector nodes after snapping is longer than 1.0 m | VCN-3 | D1 |
| R14 | Two edges tie on every stable-ID sort key (both end nodes, kind and shape hash), so the same line was traced twice | VCN-3 | 4.5.1 |
| R16 | A node cluster is wider than 2 cm (maximum pairwise distance) | VCN-3 | D6 |
| R18 | Some public room, connector or routable entrance node cannot reach the others over public edges | VCN-3 | 4.9.1 |

R13 (two connector or entrance points on one node) was removed in the Oct 13 revision: every point now has its own feature node.

### VCN-2: Alignment (S3)

Every layer is already in EPSG:32617, so alignment is a check and an enrichment, not a transform.

1. Give every feature its `floor_id` (`DOW-2`, `GGBL-1`) and `level` from `floors.csv`.
2. Pair the connector points by `connector_id` (R5) and check that both sides share a level (R10).
3. Decide the join type (D1). If a `kind = connector` hallway line starts within 0.5 m of either point of the pair, it is a **bridge**: all its lines must be in one floor file, whose building is the owning side (R15). Otherwise it is a **doorway**, and the owning side (`node_a`) is the point in the building named first in the `connector_id` (Dow, for DOW2-GGBL1). The 1.0 m gap check (R11) runs in VCN-3, between the connector nodes, so it measures the same thing as the edge.
4. For each floor, read the clipped GeoTIFF's geotransform to get its bounds, and convert the image to `build.tmp/floorplans/<file>.png` with GDAL (staged; see Package output).

### VCN-3: Graph derivation (S3)

Three tolerances apply throughout (D6): **MERGE = 1 cm** (touching, splitting, node merging), **ATTACH = 0.5 m** (reusing a vertex or earlier attach position, 4.2.3) and **MAX = 1.0 m** (point-to-line distance, R4).

1. **Attach points.** For each room, connector, entrance and vertical point, find hallway lines in its own floor file within MAX using an STRtree, and project onto the nearest. Ties within MERGE go to the line whose geometry sorts first (its first vertex, rounded to 1 mm); if the tied lines project to points more than MERGE apart, log a warning.
2. **Snap attach positions.** First find each line's touch points, where another line's end or a shared vertex lies on it within MERGE. Then sort attach positions by distance along the line and move each to a line vertex or touch point within ATTACH, otherwise to the previous kept attach position within ATTACH. Positions only slide along the same line, so no tiny edges appear.
3. **Split lines** at every touch point, every shared vertex and every attach position (D4), and nowhere else. Each piece keeps its interior vertices as shape points (4.4.1).
4. **Cluster ends into nodes.** Per floor, group piece ends within MERGE using an STRtree and union-find. A cluster's width is its maximum pairwise distance; over 2 cm is rejected (R16). The node's position is the traced vertex whose rounded coordinates sort first; only a cluster with no traced vertex uses the mean of its computed points. Drop a piece whose two ends fall in one cluster. Different floors never merge, even at equal coordinates. Finally, round every node's x and y to the millimetre with round(v, 3); distinct clusters are more than 1 cm apart, so rounding never merges two.
5. **Corridor node kinds** (D7). A corridor node where a point attaches is `attach`; every other corridor node is `junction`.
6. **Feature nodes.** Each point gets its own node at its attach node's coordinates, with `ref_id`: a `room` node on a zero-length `spur`, or a `connector`, `entrance` or `vertical` node on a zero-length `transition` (4.2.3). Several points may share one attach node; each keeps its own feature node.
7. **Suite members.** Each number in a room's `suite_members` gets its own `rooms` row: `room_id` from the member number, and `node_id`, `building_id`, `floor_id`, `space_type` and `access` copied from the parent; `display_name` NULL; `suite_parent` = the parent's `room_id`. Members get no node and no edge, so routing to one routes to the parent's door, as 4.8.3 requires.
8. **Bridge chain** (deferred until the first bridge connector is traced, since Dow–GGBL is a doorway). The `kind = connector` pieces that start within 0.5 m of a pair's owning-side point must form one connected chain whose far end is within 1.0 m of the far-side point (R15). Both free ends merge into the two connector nodes, never into a corridor node (4.2.7), and the chain's edges get `ref_id` = that pair's `connector_id`.
9. **Doorway crossing** (D1, D2). Add one `connector` edge between the two connector nodes, `ref_id` = the `connector_id`, `length_m` = their distance; R11 rejects it if over 1.0 m. With the two transition edges this gives attach → connector node → connector node → attach, 5 s plus the gap.
10. **Stairs and elevators** (synthetic fixture only, for now). Each landing's `vertical` node sits on a transition from its attach node, with `exit_only = 1` where the landing has `no_reentry = yes`. Stair and ramp links join consecutive landings (landings − 1 edges); elevators join every pair of served floors (n(n − 1)/2 edges). Their bearings are NULL.
11. **Edge attributes.** Traced edges copy from their parent line: `kind`, `access`, `name`, `width_m` (default 2.5), `min_clear_width_m` (empty stays NULL) and `step_free`; `entry = open`, `covered = 1` indoors, `exit_only = 0`. All other edges follow the table below.
12. **Edge geometry.** `shape` is the polyline from `from_node` to `to_node`: the two node positions with the piece's interior vertices between them, all rounded to the millimetre. `length_m` is the planar length of that rounded polyline. `start_bearing_deg` and `end_bearing_deg` are the bearings of the first and last segments walking from → to, atan2(dx, dy) in degrees, 0 to under 360; both NULL for edges under MERGE long and for stair, elevator and ramp edges.
13. **Connectivity** (R18). Over public edges, spurs included, every public room node, connector node and routable entrance node must be in one connected component. The rejection lists each smaller component's nodes and its closest gap to the main one. It is the proposal's coverage report (4.9.1) moved into the build.
14. **Stable IDs** (4.5.1). Number nodes by (file name, layer, x, y, kind, traced key: room number, `vlink_id`, `connector_id` or `entrance_id`); corridor nodes use layer `hallways` and an empty key. Then orient edges (D8): spur and transition edges run attach → feature; every other edge runs lower → higher node id, reversing its shape if needed, before bearings are computed. Number edges by (lower node id, higher node id, kind, SHA-256 of the shape text). A tie left after that is a line traced twice and fails (R14). Nothing uses QGIS feature ids or file read order.
15. **Entrances.** Convert each entrance node with `Transformer.from_crs("EPSG:32617", "EPSG:4326", always_xy=True)`, which returns (longitude, latitude); store `lat` and `lon` by name, never by position.

**Defaults for edges with no traced line**

| Edge | access | step\_free | width\_m | min\_clear\_width\_m | entry | exit\_only | name |
| --- | --- | --- | --- | --- | --- | --- | --- |
| spur (attach → room) | public | 1 | smallest `width_m` of the corridor edges at the attach node | NULL | open | 0 | NULL |
| connector transition (attach → connector) | the point's | the point's | smallest `width_m` of the corridor edges at the attach node | NULL | the point's | 0 | the point's |
| doorway connector edge (connector → connector) | stricter of the two points | 1 only if both points are step-free | narrower of the two transitions' | NULL | card\_access if either point says so | 0 | owning side's `name`; if empty, the far side's |
| entrance transition (attach → entrance) | public | the point's | smallest `width_m` of the corridor edges at the attach node | NULL | the point's | the point's `exit_only` | the point's |
| stair or elevator transition (attach → landing) | the vertical point's | 0 for stair, 1 for elevator | smallest `width_m` of the corridor edges at the attach node | NULL | open | the point's `no_reentry` | the vertical point's |
| stair, elevator or ramp edge | the vertical point's | 0 for stair, 1 for elevator; ramp to be decided with the first ramp | 2.5 (placeholder) | NULL | open | 0 | the vertical point's |

"Corridor edges" means `corridor`, `lobby` and `connector` edges. The transition\_type column is set from the feature node's kind (connector, entrance, or the landing's stair, elevator or ramp). Per 4.4.1, a crossing is step-free only if both connector points are, which this table guarantees on both transitions and on the connector edge.

All of these are `covered = 1`. Entrance links (outdoor line → entrance node) arrive with the outdoor network in week 4 (CX-1, 4.2.11) and take their fields from the traced link line.

### Package output (S3, loaded by S6)

1. **Stage everything.** Every output, the package and the floorplan PNGs from VCN-2 alike, is written into `build.tmp/`. Only when the package passes every check below is the old `build/` deleted and `build.tmp/` renamed to `build/`. Any rejection deletes `build.tmp/` and leaves the previous `build/` as it was.
2. Create the SQLite file from `schema.sql`, open it with Python's `isolation_level=None` so the tool controls transactions, and run `PRAGMA journal_mode=DELETE` and `PRAGMA foreign_keys=ON`.
3. **One transaction.** `BEGIN`, then `PRAGMA defer_foreign_keys=ON` (it must be set inside the transaction), then insert tables in this order: `buildings`, `building_names`, `floors`, `nodes`, `edges`, `rooms` (parents before suite members), `aliases`, `connectors`, `vertical_links`, `vertical_landings`, `entrances`; rows within each table in primary-key order. Foreign keys are checked at `COMMIT`, so a member that sorts before its parent no longer fails, while a missing parent still does.
4. `buildings.center_x` and `center_y` are the centre of the bounding box of that building's hallway lines; names come from `buildings.csv`; `indoor_mapped = 1` for every traced building. `footprint` and `destination_node_id` stay NULL until CX-1 (week 4) and CX-A2 (MVP) fill them.
5. **`connectors` rows:** `join_type`, the owning side's connector node as `node_a`, and `access`, `step_free`, `entry` and `name` by the same rules as the doorway connector edge (defaults table).
6. **Aliases.** Split the `aliases` field on semicolons and trim each part. Key each with Unicode NFKC, lower case, then remove spaces, dots and dashes (proposal 4.4.1 and IOPE-1): "G.G. Brown 1571" → `ggbrown1571`. Drop empty keys and duplicate keys within one room. Accents are kept; folding them is a VCN-4 decision. Rows use source `traced`. `building_names` and the vertical tables stay empty for this build.
7. Write the full manifest now, not in VCN-5, because the app's `loadPackage` (4.6.1) already rejects on `schema_version` and `checksum`. This build writes `coverage = skeletal`. Formats are in the table below; the checksum follows the specification further down.
8. Run `PRAGMA foreign_key_check` and `PRAGMA integrity_check`; either failing stops the build. Then `VACUUM`.
9. A test asserts `PRAGMA journal_mode` reads `delete` on the finished file, so a WAL file can never reach the read-only app bundle. CI builds the package twice and compares checksums (4.5.1), with the GDAL version pinned in `environment.yml`.

| Manifest key | Format | Example |
| --- | --- | --- |
| `package_version` | `YYYY.MM.DD-N`, build date (UTC) plus that day's build number from `--build-number` (CI passes its run number; default 1) | `2026.10.20-1` |
| `schema_version` | decimal integer | `1` |
| `coverage` | one of `skeletal`, `mvp`, `sg1`, `sg2` | `skeletal` |
| `crs` | fixed | `EPSG:32617` |
| `buildings` | building ids, sorted, comma-separated, no spaces | `DOW,GGBL` |
| `built_at` | RFC 3339, UTC, milliseconds, `Z` suffix | `2026-10-20T18:04:11.123Z` |
| `source_commit` | full 40-character git hash; `-dirty` appended if `map/` or `tools/convert/` had uncommitted changes | `a1b2…f9-dirty` |
| `tool_version` | semantic version from `pyproject.toml` | `0.1.0` |
| `node_count`, `edge_count`, `room_count` | decimal integers equal to the table row counts | `412` |
| `checksum` | 64 lowercase hex characters | see the test vector |

The manifest is excluded from the checksum, so `built_at` and `source_commit` never break determinism.

### Package contract: schema.sql

This is the file B and D build against (D9). Booleans are INTEGER 0 or 1. Coordinates are 64-bit REAL: read them as `Double` in Swift, never `Float`, because a 32-bit float near a northing of 4,685,000 m resolves only to about 0.5 m.

```sql
-- schema_version 1
CREATE TABLE manifest (key TEXT PRIMARY KEY, value TEXT NOT NULL);
-- keys: package_version, schema_version, coverage, crs, buildings (comma-separated),
--       built_at, source_commit, tool_version, node_count, edge_count, room_count, checksum

CREATE TABLE buildings (
  building_id         TEXT PRIMARY KEY,
  name                TEXT NOT NULL,
  center_x            REAL NOT NULL,     -- bbox centre of the building's hallway lines
  center_y            REAL NOT NULL,
  footprint           TEXT,              -- outline 'x y;x y;...', filled by CX-1 (S5)
  indoor_mapped       INTEGER NOT NULL CHECK (indoor_mapped IN (0,1)),
  destination_node_id INTEGER REFERENCES nodes);   -- CX-A2 (MVP); NULL until then

CREATE TABLE building_names (
  name_key    TEXT NOT NULL,
  building_id TEXT NOT NULL REFERENCES buildings,
  PRIMARY KEY (name_key, building_id));
CREATE INDEX building_names_key ON building_names(name_key);

CREATE TABLE floors (
  floor_id        TEXT PRIMARY KEY,      -- 'DOW-2'
  building_id     TEXT NOT NULL REFERENCES buildings,
  label           TEXT NOT NULL,
  level           REAL NOT NULL CHECK (level * 2 = CAST(level * 2 AS INTEGER)),  -- whole or half
  floor_height_m  REAL NOT NULL,
  floorplan_image TEXT NOT NULL,         -- 'DOW_2.png'
  image_left REAL NOT NULL, image_bottom REAL NOT NULL,
  image_right REAL NOT NULL, image_top REAL NOT NULL,
  UNIQUE (building_id, label));
CREATE INDEX floors_level ON floors(level);

CREATE TABLE nodes (
  node_id  INTEGER PRIMARY KEY,
  kind     TEXT NOT NULL CHECK (kind IN ('junction','attach','room','vertical',
                                         'connector','entrance','stop')),
  floor_id TEXT REFERENCES floors,       -- NULL only for outdoor nodes
  level    REAL,                         -- NULL only for outdoor nodes
  x REAL NOT NULL, y REAL NOT NULL,      -- rounded to 1 mm
  ref_id   TEXT,                         -- room_id, vlink_id, connector_id or entrance_id
  CHECK ((floor_id IS NULL) = (level IS NULL)));
CREATE INDEX nodes_floor ON nodes(floor_id);
CREATE INDEX nodes_kind  ON nodes(kind);
CREATE INDEX nodes_ref   ON nodes(ref_id);

CREATE TABLE edges (
  edge_id           INTEGER PRIMARY KEY,
  from_node         INTEGER NOT NULL REFERENCES nodes,  -- attach node for spur/transition
  to_node           INTEGER NOT NULL REFERENCES nodes,  -- feature node for spur/transition
  kind              TEXT NOT NULL CHECK (kind IN ('corridor','lobby','connector','outdoor',
                      'entrance_link','spur','stair','elevator','ramp','transition')),
  transition_type   TEXT CHECK (transition_type IN ('connector','entrance','stair','elevator','ramp')),
  ref_id            TEXT,                -- connector_id, vlink_id or entrance_id
  length_m          REAL NOT NULL,
  access            TEXT NOT NULL CHECK (access IN ('public','private','service')),
  step_free         INTEGER NOT NULL CHECK (step_free IN (0,1)),
  min_clear_width_m REAL,                -- NULL = not surveyed (never "wide")
  entry             TEXT NOT NULL CHECK (entry IN ('open','card_access')),
  covered           INTEGER NOT NULL CHECK (covered IN (0,1)),
  width_m           REAL NOT NULL,
  name              TEXT,
  shape             TEXT NOT NULL,       -- 'x y;x y;...' from from_node to to_node, 3 decimals
  start_bearing_deg REAL,                -- first segment, from -> to; NULL if < 1 cm or not flat
  end_bearing_deg   REAL,                -- last segment, from -> to; same NULL rule
  exit_only         INTEGER NOT NULL DEFAULT 0 CHECK (exit_only IN (0,1)),
  CHECK ((kind = 'transition') = (transition_type IS NOT NULL)),
  CHECK (exit_only = 0 OR kind = 'transition'));
CREATE INDEX edges_from      ON edges(from_node);
CREATE INDEX edges_to        ON edges(to_node);
CREATE INDEX edges_kind      ON edges(kind);
CREATE INDEX edges_step_free ON edges(step_free);

CREATE TABLE rooms (
  room_id      TEXT PRIMARY KEY,         -- 'GGBL-1571'
  building_id  TEXT NOT NULL REFERENCES buildings,
  floor_id     TEXT NOT NULL REFERENCES floors,
  room_number  TEXT NOT NULL,
  node_id      INTEGER NOT NULL REFERENCES nodes,
  space_type   TEXT NOT NULL,
  access       TEXT NOT NULL CHECK (access IN ('public','private')),
  display_name TEXT,
  suite_parent TEXT REFERENCES rooms);
CREATE INDEX rooms_number ON rooms(building_id, room_number);
CREATE INDEX rooms_node   ON rooms(node_id);

CREATE TABLE aliases (
  alias_key TEXT NOT NULL,
  room_id   TEXT NOT NULL REFERENCES rooms,
  source    TEXT NOT NULL CHECK (source IN ('traced','generated')),
  PRIMARY KEY (alias_key, room_id));
CREATE INDEX aliases_key ON aliases(alias_key);

CREATE TABLE connectors (
  connector_id TEXT PRIMARY KEY,
  join_type    TEXT NOT NULL CHECK (join_type IN ('doorway','bridge')),
  node_a       INTEGER NOT NULL REFERENCES nodes,   -- owning side's connector node
  node_b       INTEGER NOT NULL REFERENCES nodes,   -- far side's connector node
  floor_a      TEXT NOT NULL REFERENCES floors,
  floor_b      TEXT NOT NULL REFERENCES floors,
  level        REAL NOT NULL,
  name         TEXT,
  access       TEXT NOT NULL CHECK (access IN ('public','private')),
  step_free    INTEGER NOT NULL CHECK (step_free IN (0,1)),
  entry        TEXT NOT NULL CHECK (entry IN ('open','card_access')));

CREATE TABLE vertical_links (
  vlink_id    TEXT PRIMARY KEY,
  kind        TEXT NOT NULL CHECK (kind IN ('stair','elevator','ramp')),
  building_id TEXT NOT NULL REFERENCES buildings,
  access      TEXT NOT NULL CHECK (access IN ('public','private')),
  name        TEXT);

CREATE TABLE vertical_landings (
  vlink_id TEXT NOT NULL REFERENCES vertical_links,
  node_id  INTEGER NOT NULL REFERENCES nodes,       -- the 'vertical' landing node
  level    REAL NOT NULL,
  PRIMARY KEY (vlink_id, node_id));
CREATE INDEX vertical_landings_node ON vertical_landings(node_id);

CREATE TABLE entrances (
  entrance_id    TEXT PRIMARY KEY,
  node_id        INTEGER NOT NULL REFERENCES nodes,
  entrance_class TEXT NOT NULL CHECK (entrance_class IN
                   ('main','secondary','emergency_only','service')),
  step_free      INTEGER NOT NULL CHECK (step_free IN (0,1)),
  entry          TEXT NOT NULL CHECK (entry IN ('open','card_access')),
  lat REAL NOT NULL, lon REAL NOT NULL,
  name           TEXT);
CREATE INDEX entrances_node ON entrances(node_id);
```

**Notes for the app team**

- Open the file read-only as an immutable URI (`file:a2b_map.sqlite?immutable=1` with `SQLITE_OPEN_READONLY | SQLITE_OPEN_URI`).
- Read every `level` as a `Double`: levels may be half numbers (4.2.8) and are stored as REAL even when whole.
- Edges are two-way. Spur and transition edges always run attach node (`from_node`) → feature node (`to_node`), so walking from → to is entering a stairwell, elevator, connector end or entrance (4.8.1). An edge with `exit_only = 1` may be walked from → to only. All other edges run lower → higher node id.
- `shape` is a polyline from `from_node` to `to_node`; turns compare the incoming edge's `end_bearing_deg` with the outgoing edge's `start_bearing_deg`, each reversed by 180° when the edge is walked to → from (4.4.1).
- An empty `min_clear_width_m` means not surveyed: allowed under a width constraint but listed as "width not surveyed" (4.8.1).
- The cost rule for a transition is read from `transition_type`.
- **Crossing rule for IOPE-4 (B):** a crossing is the run transition (`transition_type = 'connector'`) → one or more `kind = 'connector'` edges with that `ref_id` → transition. Announce `take_connector` on entering the first connector edge, and the new building and floor label at the far-side connector node, where `floor_id` changes (4.2.7). Doorway and bridge joins look the same.
- IOPE-4 counts junction edges without `spur` and `transition` edges; node kinds do not encode degree, so count from the edges.

### Checksum specification (checksum\_v1)

Python and Swift must produce identical bytes, so the hash is defined over binary values, never over formatted text.

1. **Tables**, in this fixed order: `buildings`, `building_names`, `floors`, `nodes`, `edges`, `rooms`, `aliases`, `connectors`, `vertical_links`, `vertical_landings`, `entrances`. `manifest` is excluded. An empty table still contributes its header.
2. **Table header:** the byte `T` (0x54), then the table name's UTF-8 bytes with a 4-byte big-endian length in front. Column names are not hashed; `schema_version` covers the layout.
3. **Rows:** `SELECT` every column in `schema.sql` declaration order, `ORDER BY` the primary-key columns in declaration order. SQLite does the sorting (BINARY collation); neither side re-sorts.
4. **Row encoding:** the byte `R` (0x52), then each value in column order, tagged by its SQLite storage class (`typeof()` in SQL, `sqlite3_column_type` in Swift):
   - NULL → `0x00`
   - INTEGER → `0x01` + 8-byte big-endian two's complement
   - REAL → `0x02` + 8-byte big-endian IEEE-754 double (Swift: `value.bitPattern.bigEndian`)
   - TEXT → `0x03` + 4-byte big-endian byte length + UTF-8 bytes
5. **Digest:** SHA-256 over all those bytes in order, written as 64 lowercase hex characters.

Reference implementation (`a2b_convert/checksum.py`):

```python
import hashlib, sqlite3, struct

TABLES = ["buildings", "building_names", "floors", "nodes", "edges", "rooms",
          "aliases", "connectors", "vertical_links", "vertical_landings", "entrances"]

def _enc(v):
    if v is None:             return b"\x00"
    if isinstance(v, int):    return b"\x01" + struct.pack(">q", v)
    if isinstance(v, float):  return b"\x02" + struct.pack(">d", v)
    b = v.encode("utf-8");    return b"\x03" + struct.pack(">I", len(b)) + b

def checksum(path):
    con, h = sqlite3.connect(path), hashlib.sha256()
    for t in TABLES:
        info = con.execute(f"PRAGMA table_info({t})").fetchall()
        cols = [r[1] for r in info]
        pk = [r[1] for r in sorted((r for r in info if r[5]), key=lambda r: r[5])]
        name = t.encode("utf-8")
        h.update(b"T" + struct.pack(">I", len(name)) + name)
        for row in con.execute(f"SELECT {', '.join(cols)} FROM {t} ORDER BY {', '.join(pk)}"):
            h.update(b"R" + b"".join(_enc(v) for v in row))
    return h.hexdigest()
```

**Test vector.** `tools/convert/tests/vectors/checksum_v1.sqlite` is built from `schema.sql` plus the rows below (every other table empty). Both pytest and XCTest open it and assert the hash `b81180dc1e90d747b51065ffcf01528d2495be107d567a0e0e6ef14051f8d355`. It covers every storage class, NULLs, a zero, a non-ASCII string, a three-point polyline and a multi-row sort. Changing any value, even one float by its last bit, changes the hash. (Rebuilt Oct 13 for the revised schema; the earlier `615cf87e…` value is retired.)

```sql
INSERT INTO buildings VALUES ('DOW','Herbert H. Dow Building',277350.125,4685310.5,NULL,1,NULL);
INSERT INTO floors VALUES ('DOW-2','DOW','2',2,4.0,'DOW_2.png',277300.0,4685250.0,277400.0,4685370.0);
INSERT INTO nodes VALUES (1,'junction','DOW-2',2,277310.0,4685300.0,NULL);
INSERT INTO nodes VALUES (2,'attach','DOW-2',2,277322.5,4685300.0,NULL);
INSERT INTO nodes VALUES (3,'room','DOW-2',2,277322.5,4685300.0,'DOW-2150');
INSERT INTO edges VALUES (1,1,2,'corridor',NULL,NULL,13.125,'public',1,NULL,'open',1,2.5,'Main hall','277310.000 4685300.000;277316.000 4685302.000;277322.500 4685300.000',71.565,107.103,0);
INSERT INTO edges VALUES (2,2,3,'spur',NULL,NULL,0.0,'public',1,NULL,'open',1,2.5,NULL,'277322.500 4685300.000;277322.500 4685300.000',NULL,NULL,0);
INSERT INTO rooms VALUES ('DOW-2150','DOW','DOW-2','2150',3,'classroom','public','Café 2150',NULL);
INSERT INTO aliases VALUES ('cafe2150','DOW-2150','traced');
```

Two traps for the Swift side: read a REAL column with `sqlite3_column_double` even when it holds a whole number such as a level of 2, and branch on `sqlite3_column_type`, never on the declared column type. The vector inserts `level` as the literal 2, and SQLite stores it as REAL 2.0 because of the column's type.

## Tests and acceptance

Tests use small GeoPackages built by `tests/fixtures/make_fixtures.py`, so no test depends on the real tracing. CI runs pytest and a full build on every push to `map/` or `tools/`.

| Test | What it checks | Covers |
| --- | --- | --- |
| One broken fixture per rule (R1 to R12, R14 to R19) | Each triggers exactly its rule, with the right layer and feature id; `build/` is unchanged | VCN-1 |
| Stage gating | A fixture failing R2 reports every VCN-1 problem and none from VCN-2 or VCN-3 | VCN-1 |
| Clean fixture | Zero rejections and zero warnings | VCN-1 |
| File name | A `GGBL` feature in `DOW_2.gpkg`, and a Dow floor 3 feature in `DOW_2.gpkg`, each reject R17 | VCN-1 |
| Geometry types | A MultiLineString, an empty geometry, a LineStringZ and a CircularString each reject R19 | VCN-1 |
| Allowed values | `entrance_class = card_access` rejects R2; `exit_only = yes` and `no_reentry = yes` pass | VCN-1 |
| Warnings | A crossing without a shared vertex, two vertices 3 cm apart, and a 6 m corridor with `step_free = no` each warn; a shared junction vertex does not | VCN-1 |
| Connector id | `DOW2-GGBL1` passes; `GGBL1-DOW2` with Dow as owning side, `DOW2-DOW3`, and `DOW2-GGBL2` (wrong label) reject R5; `DOW2-GGBL1-B` passes as a second join | VCN-1 |
| Half levels | A floor at level 1.5 builds; level 1.3 is rejected | VCN-1 |
| Every feature imported once | Each hallway's length equals the sum of its edges within 1 cm; each point maps to exactly one feature node | E-J VCN-1–3 |
| Bends stay shape points | An L-shaped corridor with no junction is one edge with a three-point shape; its start and end bearings differ by 90° | 4.4.1 |
| Local barrier | A corridor traced as three features with a 0.5 m step stretch in the middle: only that edge has `step_free = 0`, and a step-free search still reaches both ends of the corridor from each side | D4 |
| Node kinds | Three lines meeting at a shared vertex give one `junction`; a corridor end is a `junction` with one edge; a room's corridor node is `attach` | D7 |
| Feature nodes | A room gives `attach` → spur → `room`; a connector point gives `attach` → transition → `connector`; a connector and an entrance 0.2 m apart share one attach node with two feature nodes and pass | 4.2.3 |
| Cluster boundary | Two line ends 0.4 mm apart on either side of a whole millimetre become one node | D6 |
| Cluster chaining | Points spaced 9 mm apart in a row of five are rejected (R16), not merged | D6 |
| Attach reuse | A room 0.4 m from a vertex attaches at that vertex; a room 0.6 m away gets its own attach node | 4.2.3 |
| Facing rooms | Rooms 4 cm apart on opposite sides share one attach node, with two room nodes | VCN-3 |
| Suite members | Parent `DOW-2150` with member `2149` (sorting before it) and `2150A` yields three `rooms` rows on one node and inserts cleanly; a member number equal to a traced room rejects R7 | VCN-3, Package |
| Doorway join | Points whose attach nodes are 0.6 m apart give transition → `connector` edge of 0.6 m → transition; a side-wall doorway traced with stubs passes, and the same doorway with each point on its corridor centreline (2.5 m apart) rejects R11 | D1, D2 |
| Crossing fields | Points with `step_free` yes and no make the crossing not step-free; transitions and the connector edge carry NULL `min_clear_width_m`; a 0.85 m width traced on a doorway stub stays on that stub's edge, so a width-constrained route through the doorway still sees it | Defaults table |
| Bridge join | Deferred until a bridge connector exists. A bridge drawn as two features with a room halfway along is one valid chain; the same `connector_id` in two floor files rejects R15 | D1 |
| Duplicate line | The same hallway traced twice rejects R14; two lobby paths around a column joining the same two nodes (different shapes) pass | 4.5.1 |
| Connectivity | A corridor whose end misses its junction by 0.6 m (no warning) leaves rooms cut off and rejects R18, naming the cut-off nodes | VCN-3 |
| Same coordinates, two floors | Equal coordinates on different floors stay separate nodes | VCN-3 |
| Synthetic vertical | A 3-landing stair gives 2 stair edges; a 3-landing elevator gives 3; each landing has its own `vertical` node on a transition from a plain attach node; a `no_reentry` landing's transition has `exit_only = 1` | D7, step 10 |
| Orientation | Every spur and transition runs attach → feature; every other edge has `from_node < to_node`; every shape starts at `from_node`'s x and y exactly | D8 |
| Bearings | Edges heading east, north and south-west give 90°, 0° and 225°; spurs, transitions and vertical edges have NULL bearings | step 12 |
| Stable IDs | Reading the files in a different order, or after QGIS renumbers feature ids, gives the same package and checksum | 4.5.1 |
| Coordinates | UTM 17N (500000, 0) converts to latitude 0, longitude −81 exactly; every real entrance lands at latitude 42 to 43, longitude −84 to −83 | step 15 |
| Alias keys | "G.G. Brown 1571", "GG-1571" and "Chrysler  Auditorium" key to `ggbrown1571`, `gg1571` and `chryslerauditorium`; "Chrysler auditorium; Chrysler Auditorium; -" yields one row | Package |
| Staging | A fixture that fails in VCN-3 leaves no `build.tmp/` and an existing `build/` byte-for-byte unchanged | Package |
| Checksum vector | `checksum_v1.sqlite` hashes to the published value in pytest; XCTest asserts the same file and value | Package |
| Determinism | Two builds of the same input give the same checksum (also run in CI) | 4.5.1 |
| Package format | `schema.sql` applies cleanly; foreign-key and integrity checks pass; manifest counts equal table counts, `coverage` is `skeletal` and every manifest value matches its format; `journal_mode` reads `delete` | Package |

**Acceptance on the real floors** (end of S3):

- [ ] `build` passes on `DOW_2.gpkg` and `GGBL_1.gpkg` with zero rejections.
- [ ] DOW2-GGBL1 sides meet within 1 m; both floors show the same level in the package.
- [ ] Lengths of 3 hand-picked edges match the QGIS Measure tool within 0.1 m (planimetric measurement set in Step 2).
- [ ] Node and edge counts on one chosen hallway match a hand count.
- [ ] Opening the package in DB Browser for SQLite and plotting `nodes` in QGIS shows every room node on the corridors of its floor.
- [ ] Shortest-path smoke test: a 20-line NetworkX script finds a path from a Dow 2 room to a GGBL 1 room through the connector crossing. (The real A\* is IOPE-2; this only proves the graph is connected.)
- [ ] D's package loader (S6) opens the package and verifies its checksum.

## Schedule

The work fits the proposal's weeks 1 to 3 (4.1.2), which started the week of October 12. Two proposal checkpoints set the pace: a first GGBL and Dow package loads in the app at the end of week 2 (October 23), and any GGBL or Dow room routes to any other at the end of week 3 (October 30). Person A (map lead) owns it; everyone traces in week 2.

| Week | Task | Owner | Done when |
| --- | --- | --- | --- |
| 1 (Oct 12–16) | Site walk: doorway position at Dow–GGBL, floor heights, whether Dow 1 has a street-level entrance, every step, ramp and narrow door, entrance classes and exit-only doors | A + one other | Notes and photos in the repo |
| 1 | QGIS 4.2 on every laptop; project, basemaps, georeferencing with clipping, template, forms and floor files (Steps 1 to 8) | A, then all | `DOW_2.gpkg`, `GGBL_1.gpkg` and the project committed |
| 1 | Publish `schema.sql` and the checksum spec; B and D review them | A, B, D | All three sign off; `schema_version = 1` |
| 1 | Repo skeleton, conda environment with GDAL pinned, fixtures script, VCN-1 rules, checksum vector | A | Broken fixtures each trip their rule |
| 1 | Practice trace of one hallway, one barrier stretch and one room each | All | S1 done: the validator accepts all four |
| 2 (Oct 19–23) | Trace Dow 2 and GGBL 1, two people per floor file in turns | All | Validator clean on both files |
| 2 | VCN-2 alignment and the core of VCN-3 (attach, split, cluster, feature nodes, doorway crossing) and the package writer | A | **First package loads in D's app (S6)** |
| 3 (Oct 26–30) | Cross-review each floor with the checklist; fix findings | Swap pairs | S2 done |
| 3 | Rest of VCN-3 (stable IDs, R14, R16, R18, synthetic vertical) and the full test table | A | All tests pass |
| 3 | Real-floor acceptance checklist | A + reviewer | **S3 done; any Dow 2 or GGBL 1 room routes to any other** |
| 4 | Outdoor network around GGBL and Dow (CX-1, S5) | A | Out of this plan's scope |

Week 2 is tight: tracing and the first package land in the same week. To make it, the week-2 package may come from a partly reviewed trace; review fixes in week 3 only change the map, not the format. B moves A\* from the toy graph to the real package in week 2, as 4.1.2 plans.

## Open items

- [x] Dow–GGBL join type: a doorway (settled Oct 8).
- [ ] Levels: Dow 1 is one physical level below Dow 2 and GGBL 1 (confirmed Oct 13), so Dow 2 and GGBL 1 are level 2. That holds as long as Dow 1 has a street-level entrance and no BBB or EECS floor sits lower with one (4.2.8); otherwise renumber when those floors are added (VCN-A1).
- [ ] Floor heights for Dow 2 and GGBL 1; 4.0 m is a placeholder.
- [ ] Scope of S2: the proposal's step table says "all floors traced" for GGBL and Dow, while its Section 2 and this plan ship only Dow 2 and GGBL 1. Fix the step table.
- [ ] Does the team agree with decisions D1 to D10? Proposal sections to update: 4.2.1 (affine fallback is Polynomial 1; "Linear" does not rotate), 4.2.7 (the doorway join), 4.2.9 (R18 connectivity rejection), 4.4.1 and 4.5.1 (`transition_type`, `ref_id`, `join_type`, step\_free and entry on connectors; Connector.level as Decimal, not Integer).
- [ ] Stair and elevator edge widths are 2.5 m placeholders. Elevator door widths should come from the accessibility survey (proposal 4.11, item 7).
- [ ] Facilities permission to bundle floorplan images (proposal 4.11, item 6). Tracing can proceed regardless; the app can draw hallways without the background.
- [x] Full building names for `buildings.csv`: Herbert H. Dow Building and GG Brown Laboratory (confirmed Oct 8). Proposal 4.4.1 writes "G.G. Brown Laboratory"; keep "G.G. Brown" as a name variant for VCN-4.

## Sources

- [QGIS 4.0 schedule and LTR plans, QGIS blog](https://blog.qgis.org/2025/10/07/update-on-qgis-4-0-release-schedule-and-ltr-plans/)
- [QGIS 4.0 release notes summary, Oslandia](https://oslandia.com/en/2026/03/11/sortie-de-qgis-4-norrkoping/)
- A2B Technical Implementation Proposal, revised Oct 12, 2026 (sections 4.1 to 4.5, 4.8.1, 4.9.1), and A2B Story Map, Oct 7, 2026

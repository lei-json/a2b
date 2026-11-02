# a2b_convert: architecture and design guide

This tool turns hand-traced indoor floor maps (QGIS GeoPackages) into a routable graph, shipped to the A2B app as one read-only SQLite file. This guide explains how it is built and why, so the design can be defended decision by decision. The code's docstrings hold the line-level detail.

**References.** "4.5.1"-style numbers are sections of `A2B_Technical_Implementation_Proposal.md` (repo root). R1–R19 (rejection rules), D1–D13 (design decisions) and "step N" refer to *VCN-1–3 Implementation Plan: Dow 2 + GGBL 1* (revised Oct 20), which is kept outside the repo.

---

## 1. The 30-second answer

> Tracers draw corridors as lines and rooms, doors and entrances as points, one GeoPackage per floor. The converter runs three stages. **Validation** (VCN-1) checks every feature against 19 rules and reports all problems at once. **Alignment** (VCN-2) pairs the two sides of each doorway between buildings. **Graph derivation** (VCN-3) cuts the lines into edges wherever corridors meet or a point attaches, merges cut ends within 1 cm into nodes, and gives every room, connector and entrance its own node. Node and edge ids come from sorting by content, so the same map always gives the same package, byte for byte. The package is checksummed over raw binary values so the Python builder and the Swift app agree exactly, and it only replaces the previous build once every check has passed.

Current output for Dow 2 + GGBL 1:

| | Count | Breakdown |
|---|---|---|
| Nodes | 436 | 71 junction, 182 attach, 176 room, 2 connector, 5 entrance |
| Edges | 442 | 258 corridor, 176 spur, 7 transition, 1 doorway connector |
| Room rows | 234 | 176 traced rooms plus 58 suite members |

Building takes about 2 seconds. All 107 tests pass.

## 2. Running it

```bash
conda env create -f environment.yml                 # once: env "a2b", exact numeric library versions
cd tools/convert
conda run -n a2b python -m a2b_convert validate     # VCN-1 only: what tracers run before review
conda run -n a2b python -m a2b_convert build        # VCN-1..3 -> build/a2b_map.sqlite + build/floorplans/
conda run -n a2b python -m a2b_convert oracle PACKAGE OUT.csv   # IOPE-2 all-pairs expected costs
conda run -n a2b python -m pytest -q                # 107 tests
```

Close QGIS first. While QGIS has a floor file open, its newest edits sit in a `*.gpkg-wal` side file that the tool cannot see, so it would build from stale data.

---

## 3. The problem

**Input** (all in `map/`):

| Input | What it holds |
|---|---|
| `gpkg/<BUILDING>_<label>.gpkg` | One file per floor, five layers. `hallways` are lines along corridor centres. `rooms`, `connectors`, `entrances` and `vertical` (stairs and elevators) are points. |
| `floors.csv`, `buildings.csv` | Level, height and floorplan image per floor; full building names |
| `plans/warped/*.tif` | Georeferenced floorplan images (UTM zone 17N) |

**Output:** `build/a2b_map.sqlite` plus one PNG per floor.
- The package's tables are defined in `a2b_convert/schema.sql`: `nodes`, `edges`, `rooms`, `aliases`, `connectors`, `entrances`, `floors`, `buildings`, the `vertical_*` tables, and a `manifest`.
- The app opens it read-only and runs A\* over it.

**Why it's hard:**
- Hand tracing is imprecise. Points sit near lines, not on them. Two ends meant to meet miss by millimetres. A line may be traced twice.
- The graph must be *exactly* reproducible: the app verifies a checksum, and the team diffs packages between builds.
- The data feeds accessibility routing. A wrong `step_free` flag or a missing junction quietly gives wrong routes.

---

## 4. Architecture

```
            ┌────────── load.py ──────────┐   reads files once into immutable records (Source)
map/ ──────►│ FloorFile · Feature · CSVs  │   never writes to the sources
            └──────────────┬──────────────┘
                           ▼
 VCN-1   validate.py   R1–R9, R12, R17, R19 + warnings    "is the tracing well formed?"
                           │  any rejection → stop, exit 1, build/ untouched
                           ▼
 VCN-2   align.py      R10, R15                           floors rows, doorway pairs, PNGs → build.tmp/
                           ▼
 VCN-3   graph.py      R11, R14, R16, R18                 nodes, edges, rooms, connectors, entrances
                           ▼
         write.py      schema → one transaction → checksum → manifest → integrity checks
                           ▼
         __init__.py   build.tmp/ ──rename──► build/      (old build/ kept as build.old/ until the swap succeeds)

 shared: geometry.py (tolerances, attach rules) · checksum.py (checksum_v1 spec) · schema.sql (contract)
```

| Module | Lines | Owns |
|---|---|---|
| `load.py` | 201 | Reading GeoPackages, CSVs and rasters; the shared vocabulary (`ACCESS`, `VERTICAL_KINDS`) and attribute helpers |
| `geometry.py` | 33 | The three tolerances (D6) and the attach rule (`nearest`), shared so VCN-1 and VCN-3 can never disagree |
| `validate.py` | 367 | VCN-1: every rejection rule that needs only the tracing |
| `align.py` | 78 | VCN-2: floor rows, doorway pairing, floorplan PNGs |
| `graph.py` | 637 | VCN-3: the graph algorithm (section 5) |
| `write.py` | 116 | The SQLite package and manifest |
| `checksum.py` | 28 | `checksum_v1`, the published spec; kept verbatim so the Python and Swift sides match |
| `oracle.py` | 108 | IOPE-2's independent all-pairs expected costs, with its own cost function (see `app/RouteFinder/README.md`) |
| `__init__.py`, `__main__.py` | 105 | Stage gating, staged output, CLI subcommands |

**Three architectural rules:**

1. **Dependencies point one way:** `load` and `geometry`, then `validate`, `align` and `graph`, then `write`. No stage imports from a later one, and nothing imports helpers from `validate`. Shared code lives in `load.py` and `geometry.py`.
2. **Stage gating.** Each stage reports *every* problem it finds, so a tracer fixes everything in one pass. The build stops at the end of the first stage with any rejection, because later rules assume clean input. For example, the graph would crash on a geometry R19 rejects.
3. **Plain data, no frameworks.** Sources are frozen dataclasses. Step results are `NamedTuple`s (`LineIndex`, `Split`, `Features`, `FloorGraph`, `Problem`). Nodes and edges are plain dicts keyed by their package column names, so writing them is one generic `INSERT` per table. There are no ORMs or DTO layers; the project's coding rules forbid them.

---

## 5. The core algorithm (VCN-3), step by step

Worked example: a corridor A–B–C with a side corridor B–D, and a room R traced 0.3 m off the corridor, between A and B and more than 0.5 m from each. (Within 0.5 m of A, it would snap onto A instead.)

```
  traced:                         graph:
      D                               D
      |                               |  corridor edge
  A---B---C      R ·             A--a--B---C      a = attach node (R projected, then snapped)
                                     |            spur edge (0 m)
                                     r            r = room node
```

1. **Index the lines** (`index_lines`). Valid lines are sorted by rounded coordinates, so every later tie-break is independent of file order and QGIS feature ids. A position on a line is an *offset*: metres from its first vertex.
2. **Touch points** (`touch_offsets`). This finds where lines meet, from one bulk spatial-index query per floor:
   - Another line's vertex lies on this line, or this line's vertex lies on another (a T-junction where only one line has the vertex).
   - Two lines cross with no vertex on either. On one floor, crossing corridors always meet, so they are joined, with a `W-cross` warning.
   - A line ends on its own middle (a "P" or lollipop shape; `self_touches`).
3. **Attach points** (`attach_offsets`). Each point projects onto its nearest line within 1 m (`geometry.nearest`). Ties within 1 cm go to the line that sorts first.
4. **Snap** (`snap`). An attach position slides along its line to a vertex or touch point within 0.5 m, else onto the previous attach position within 0.5 m. Two rooms on facing sides of a corridor, 4 cm apart, therefore share one attach node, with no 4 cm "micro-edge" between them.
5. **Split** (`split_lines`). Each line is cut at its touch points and attach positions, and at attach positions of *other* lines lying on it, so overlapping copies split identically. Nowhere else: bends stay as shape points inside one edge. `split_loops` cuts any piece whose two ends meet, so a closed loop cannot collapse into a single node.
6. **Cluster** (`cluster`). Cut ends within 1 cm are merged with union-find over a spatial index. A cluster wider than 2 cm is rejected (R16). The node sits on its first *traced* vertex, so a vertex the tracer clicked survives exactly, and is then rounded to 1 mm.
7. **Corridor graph** (`corridor_graph`). Pieces become edges carrying their line's attributes (`access`, `step_free`, widths). A node where a point attaches is `attach`; every other corridor node is `junction`.
8. **Feature graph** (`feature_graph`). Every point gets its own node at its attach node's coordinates. A room hangs on a zero-length `spur`; a connector, entrance or stair landing on a zero-length `transition`. A room on, or at a junction with, a private corridor is private.

**Across floors and finishing:**
- **Doorways** (`doorways`). One `connector` edge joins the two buildings' connector nodes; R11 rejects the pair if they're more than 1 m apart. A crossing is therefore attach → transition → connector edge → transition → attach, and the router charges 2.5 s per transition.
- **Verticals** (`verticals`). Stairs join consecutive landings; elevators join every pair of floors. Only synthetic fixtures use these so far.
- **Stable ids** (`assign_ids`). Nodes are sorted by (file, layer, x, y, kind, traced key), edges by (lower id, higher id, kind, SHA-256 of shape). A tie means the same thing was traced twice (R14).
- **Orientation** (`finish_edge`). Spurs and transitions run attach → feature, so "walking from → to" means *entering* a room, stairwell or connector doorway, but *leaving* the building at an entrance, whose node is the outside end of the door. Every other edge runs from the lower id to the higher, and shapes and bearings follow that direction.
- **Connectivity** (`connectivity`, R18). Every public room, connector and entrance must be in one network over public edges, *respecting one-way edges*. A floor reachable only through a stair landing that locks behind you is rejected.

---

## 6. Key design decisions

Each entry gives the decision, the reason for it, and the alternative it beat.

**6.1 Cluster nodes; don't round them (D6).**
- *Why:* rounding coordinates to a grid looks simpler but has bucket boundaries. Two ends 0.4 mm apart, either side of a millimetre line, round to different nodes and the corridor silently breaks. Clustering by distance has no boundaries.
- *Guard:* clusters are capped at 2 cm wide. Without the cap, five points each 9 mm apart would chain into one 3.6 cm "node" (tested).

**6.2 Every point gets its own node (D7).**
- *Alternative rejected:* turning the corridor node itself into a "room" node.
- *Why:* a room and an entrance attaching at the same spot would collide, and node kinds would stop meaning anything. With separate feature nodes, kinds stay exact (`junction`, `attach`, `room`, …), several points can share one attach node, and the router can cost entering a room separately from walking past it.

**6.3 Bends are shape points, not nodes (proposal 4.4.1).**
- *Why:* a corridor with ten bends is one edge with a polyline `shape`, not eleven edges. Fewer nodes, and the junction degree the router uses for turn announcements stays truthful. Start and end bearings come from the polyline for turn instructions.

**6.4 Ids come from content, never from file order (4.5.1).**
- *Why:* QGIS renumbers feature ids freely, and files can be read in any order. Sorting by coordinates and attributes gives the same ids for the same map; the "Stable ids" test reverses every file and gets an identical checksum.
- *Side effect:* a tie left after sorting proves a duplicate, which is how R14 catches lines traced twice.

**6.5 Stage gating, staged output, safe swap.**
- All output is written into `build.tmp/` and becomes `build/` only after every check passes. The old `build/` is first renamed to `build.old/` and restored if the swap fails. If an earlier run died between the two renames, `build.old/` is recovered rather than deleted.
- *Why:* the app team must never be left with a half-written package, or with none at all.

**6.6 Checksum over binary values, not text.**
- `checksum_v1` hashes each value's SQLite storage class, plus integers as 8-byte big-endian and doubles as IEEE-754 bits.
- *Why:* formatting floats as text differs between Python and Swift, so a text hash would make the two sides disagree. A shipped test vector pins the expected hash, and both test suites assert it.
- The manifest is excluded from the hash, so the build time and commit don't break determinism.
- The libraries that produce floats (GDAL, GEOS, shapely, numpy, PROJ, pyproj) are pinned exactly in `environment.yml`, and CI builds twice and compares.

**6.7 One shared definition of "attached" (`geometry.py`).**
- *Why:* validation (R4: "is this point within 1 m of a line?") and the graph (which line does it attach to?) use the same `nearest()` and the same tolerances. A point that passes validation therefore always attaches in the graph.

**6.8 Validate fully; warn when unsure.**
- Rejections (R-rules) are definite errors.
- Warnings (`W-snap`, `W-cross`, `W-vertex`, `W-tie`, `W-barrier`, `W-deferred`) flag likely tracing mistakes that still produce a valid graph.
- *Why:* tracers learn to ignore noisy checks, so a warning fires only where it is actionable. One example: shared vertices that differ by about 1e-9 m of QGIS float noise are treated as identical.

**6.9 Schema stability over completeness (D11, D12).**
- Fields the team decided not to trace (`space_type`, `entrance_class`, `entry`) are written as fixed placeholders. *Why:* making the columns nullable would have changed the app contract and its `schema_version`.
- A doorway to an untraced building (`GGBL1-EECS2`) is skipped with a warning instead of rejected.
- Bridge joins are rejected (R15) until one is traced, rather than routed unchecked.

**6.10 Package safety for a read-only app.**
- `journal_mode=DELETE` (never WAL), one transaction with deferred foreign keys, then `foreign_key_check`, `integrity_check` and `VACUUM`.
- `insert()` fails if a row lacks a column, so a typo can't become a silent NULL.

**6.11 Performance.**
- All spatial lookups are bulk queries against one spatial index (STRtree) per floor; there are no per-line index rebuilds. Snapping uses bisect over sorted targets.
- Build time is dominated by I/O; the algorithm is near-linear in vertices and points.

---

## 7. How we know it's right

| Evidence | What it shows |
|---|---|
| 107 tests (`tests/`) | Every R-rule has a fixture breaking exactly that rule. Every graph rule has a positive test: node kinds, snapping, clustering bounds, bends, barriers, doorways, synthetic stairs and elevators, orientation, bearings, stable ids. |
| Synthetic fixtures (`tests/fixtures/make_fixtures.py`) | Tests never depend on the real tracing; each builds a tiny world in metres. |
| Checksum test vector | `checksum_v1.sqlite` hashes to the published value, shared with the Swift tests. |
| Determinism | Two builds give the same checksum (also run in CI). |
| Real-data cross-checks | Traced hallway length per floor equals total edge length to the millimetre; the doorway gap is 0 m; a Dijkstra smoke test routes Dow 2150 → GGBL 1571 through the doorway. |
| Refactor safety net | Through three review rounds of restructuring, the real package stayed byte-for-byte identical, except for one deliberate bug fix (8.1). |

---

## 8. Bugs found and fixed

These came from building against real data and from three external code reviews. Each now has a regression test.

| # | Bug | Root cause | Fix |
|---|---|---|---|
| 8.1 | From the GGBL doorway, a junction 7.55 m away was reached by a 139.6 m detour | DOW hallway 1 starts at the doorway, loops round Dow and ends on its own first segment, but a line touching *itself* was never checked | `self_touches()`. Routes from GGBL 1571 to all Dow rooms fell by 1.8 km in total |
| 8.2 | A line traced twice escaped R14 when a room attached to it | The room split only the copy it projected onto, so the two copies split differently | Attach positions also split every other line lying on them |
| 8.3 | A fixed R18 kept failing | QGIS held edits in its WAL side file; GDAL read the stale main file | Documented: close QGIS before building |
| 8.4 | Build crashed with "Permission denied" on the Windows drive | An unclosed SQLite connection; Windows refuses to rename a folder with an open file inside | Explicit `closing()` everywhere, plus a test that no file handle is left open |
| 8.5 | A closed loop corridor vanished | Both cut ends fell in one cluster, so its only piece was dropped | `split_loops()` |
| 8.6 | R18 passed a floor nobody could enter | Connectivity ignored one-way (`exit_only`) edges | Forward and backward reachability checks |
| 8.7 | Bad input crashed the build instead of being reported | Duplicate entrance id across buildings; a suite member repeating its parent; an empty floor file; a comma in a CSV value; a corrupt file | Each is now an R-rule with file and line |

---

## 9. Likely questions, with answers

**Q: Why a graph, and not routing over the polygons of the floorplan?**
A: The app needs fast, explainable A\* on a phone, with costs per corridor stretch (steps, widths, doors). A centre-line graph is small (436 nodes for two floors), easy to cost, and its edges map one-to-one onto traced, reviewable features.

**Q: What does "attach node" mean, and why not put the room directly on the corridor?**
A: The attach node is the point on the corridor outside the door; the room node hangs off it on a zero-length spur. The corridor node keeps its corridor meaning, and several points can share it without clashing (decision 6.2).

**Q: Why are there three tolerances?**
A: They measure different things.
- 1 cm (MERGE): "the same place", for snapping noise.
- 0.5 m (ATTACH): how far a door position may slide along its corridor to reuse a node. It slides only along one line, so it can never join two corridors.
- 1 m (MAX): how far a point may sit from any corridor before it's an error.

**Q: How do you guarantee the same input gives the same file?**
A: Content-sorted ids, no dependence on file order or QGIS fids, rounding coordinates to 1 mm *after* clustering, pinned numeric libraries, and a binary checksum with the timestamps left out. CI builds twice and compares.

**Q: What happens if a tracer makes a mistake?**
A: VCN-1 lists every problem with file, layer, feature id and rule. The build stops before writing anything, and the previous `build/` is untouched. Likely-but-harmless mistakes are warnings.

**Q: How does a route cross from Dow into GGBL?**
A: Through a doorway join: Dow attach → transition → Dow connector node → `connector` edge → GGBL connector node → transition → GGBL attach. The building and floor change is announced where `floor_id` changes.

**Q: How are accessibility constraints represented?**
A: On edges, never on whole corridors. Tracers end a line at every barrier and trace the step or narrow door as its own short feature. A step-free route then skips only that stretch. A warning catches a barrier value applied to a line longer than 2 m.

**Q: What was the hardest bug?**
A: The P-shaped corridor (8.1). The data was valid, every test passed, and the graph was connected, so R18 was satisfied. But one junction was missing, which cost a 132 m detour. It surfaced only when a reviewer asked about lines touching *themselves*. When the fix changed the real package's checksum, I traced the change to that one line and measured its routing effect before accepting it.

**Q: How would this scale to the whole campus?**
A: Each floor is processed independently, with bulk spatial queries per floor. Stable ids and the checksum don't depend on size. What's missing for campus scale is the outdoor network (CX-1, which the tool already reserves `OUTDOOR.gpkg` for), bridge joins, and real stairs and elevators once a second floor per building is traced.

**Q: Why Python, and why these libraries?**
A: GDAL reads GeoPackages and GeoTIFFs, shapely/GEOS do the geometry and spatial indexing, pyproj converts entrance coordinates to latitude and longitude, and SQLite is the app's storage format. All come from conda-forge with exact versions for reproducibility. The tool runs on laptops and in CI, never on the phone.

**Q: What would you change with more time?**
A: Build the bridge-chain join, trace stairs and elevators on a second floor, survey the placeholder fields, and give stair edges a vertical cost in the package rather than leaving it to the router.

---

## 10. Known limitations

- Only Dow 2 and GGBL 1 are traced. The vertical (stair and elevator) code is exercised only by synthetic fixtures: a 3-floor world in `test_graph.py`, and IOPE-2's 5-floor `multi_floor` world in `make_fixtures.py`, which CI builds for the route tests.
- Bridge joins (`kind = connector` lines) are rejected until the first one is traced.
- `space_type`, `entrance_class` and `entry` are placeholders. Only public entrances are traced, so every entrance is routable and `entrance_class` is unused until the next schema change drops it.
- Stair and elevator edges carry the horizontal distance between landings as `length_m`; the router adds the per-level cost (proposal 4.8.1).
- Ramps count as not step-free until surveyed.

---

## 11. Using the package (for the app team)

**Get it.** From CI: GitHub → Actions → **map** → latest run → artifact **`a2b-map-package`**. Or build it locally. Never commit `build/`; to ship a package in the app, copy it in deliberately and name its `package_version` in the commit message.

**Open and verify:**
- Open with `file:a2b_map.sqlite?immutable=1` and `SQLITE_OPEN_READONLY | SQLITE_OPEN_URI`.
- Reject the file unless `manifest.schema_version` is `1` and `manifest.checksum` matches `checksum_v1` over the tables.
- Read coordinates, levels and lengths as `Double`, never `Float`, branching on the *stored* SQLite type.

**Route:**
- Edges are two-way, except that `exit_only = 1` is from → to only.
- A normal route uses `access = 'public'`. Step-free routes also need `step_free = 1`. Width-limited routes skip an edge whose `min_clear_width_m` is too small; NULL means not surveyed, not wide.
- Take a transition's cost from `transition_type`.
- Find rooms by `room_id`; a suite member returns its parent's node. Search through `aliases.alias_key`, normalised the same way (NFKC, lower case, spaces, dots and hyphens removed). Normalisation affects lookup keys only; original room numbers and canonical room IDs are preserved. Ambiguous lookups return all matching room IDs as candidates.

**Draw and announce:**
- Draw each floor's PNG over `floors.image_left/bottom/right/top`, and paths from `edges.shape`, reversed when walked to → from.
- Turns compare the incoming `end_bearing_deg` with the outgoing `start_bearing_deg`.
- Announce `take_connector` on the first `connector` edge.
- Count junction degree without `spur` and `transition` edges.

**Don't rely on** the placeholder columns, or on `node_id` and `edge_id` across map edits (store `room_id` and `entrance_id` instead).

**Smoke test** (from the repo root, after a build). The cost is a stand-in, metres plus 2.5 per transition:

```python
import heapq, sqlite3

con = sqlite3.connect("file:build/a2b_map.sqlite?immutable=1", uri=True)
node = lambda room_id: con.execute("SELECT node_id FROM rooms WHERE room_id = ?", (room_id,)).fetchone()[0]

adj = {}
for e, a, b, length, kind, access, exit_only in con.execute(
        "SELECT edge_id, from_node, to_node, length_m, kind, access, exit_only FROM edges"):
    if access != "public":
        continue
    cost = length + (2.5 if kind == "transition" else 0)
    adj.setdefault(a, []).append((b, cost, e))
    if not exit_only:
        adj.setdefault(b, []).append((a, cost, e))

src, dst = node("DOW-2150"), node("GGBL-1571")
dist, prev, pq = {src: 0}, {}, [(0, src)]
while pq:
    d, n = heapq.heappop(pq)
    if n == dst:
        break
    for m, c, e in adj.get(n, []):
        if d + c < dist.get(m, float("inf")):
            dist[m], prev[m] = d + c, (n, e)
            heapq.heappush(pq, (d + c, m))

path, n = [], dst
while n != src:
    n, e = prev[n]
    path.append(e)
crossing = [con.execute("SELECT kind, ref_id FROM edges WHERE edge_id = ?", (e,)).fetchone() for e in reversed(path)]
print(f"cost {dist[dst]:.1f}, {len(path)} edges, crossing:", [c for c in crossing if c[1] == "DOW2-GGBL1"])
```

The output ends with the transition, connector and transition edges of `DOW2-GGBL1`.

---

## 12. Glossary

| Term | Meaning |
|---|---|
| Offset | A position on a line, in metres from its first vertex |
| Touch point | Where a line meets another line, or itself; the line is cut there |
| Attach node | Corridor node outside a door, where a point joins the network |
| Junction | Any other corridor node: line ends and meeting points |
| Spur | Zero-length edge from an attach node to a room node |
| Transition | Zero-length edge from an attach node to a connector, entrance or stair landing node; costed by `transition_type` |
| Doorway join | Two connector points, one per building, joined by one `connector` edge |
| Target | A node R18 must keep connected: a public room or connector, or an entrance |
| Stage gating | Each stage reports everything; the build stops after the first stage with a rejection |
| MERGE / ATTACH / MAX | The 1 cm / 0.5 m / 1 m tolerances (D6), in `geometry.py` |

# a2b_convert

Turns the traced floor GeoPackages in `map/` into the SQLite map package the app loads (VCN-1 to VCN-3). The spec is *VCN-1–3 Implementation Plan: Dow 2 + GGBL 1*; rule numbers (R1 to R19) and decisions (D1 to D10) below refer to it.

## Running

```bash
conda env create -f environment.yml        # once: env "a2b"
cd tools/convert
conda run -n a2b python -m a2b_convert validate   # VCN-1 only; run before asking for review
conda run -n a2b python -m a2b_convert build      # VCN-1..3, writes build/a2b_map.sqlite + build/floorplans/
conda run -n a2b python -m pytest -q
```

Close QGIS first. While QGIS has a floor file open, its latest edits sit in `*.gpkg-wal`, and the tool would read stale data.

## Using the package

Consumers need only the package, not this tool.

**Get it**
- From CI: GitHub → Actions → **map** → latest run → artifact **`a2b-map-package`**. It holds `a2b_map.sqlite` and `floorplans/<floor>.png`.
- Or build it locally (see Running) into `build/`.
- Never commit `build/`. To ship a package in the app, copy it in deliberately and name its `package_version` in the commit message.

**Open and verify**
- Open read-only and immutable: `file:a2b_map.sqlite?immutable=1` with `SQLITE_OPEN_READONLY | SQLITE_OPEN_URI`.
- Reject the file unless the manifest's `schema_version` is `1` and its `checksum` equals `checksum_v1` computed over the tables (`a2b_convert/checksum.py` is the reference; Swift checks itself against `tests/vectors/checksum_v1.sqlite`).
- Read coordinates, `level` and lengths as `Double`, never `Float`. Branch on the stored type (`sqlite3_column_type`), not the declared one.

**Route**
- The graph is `nodes` (`x`, `y` in UTM metres, `floor_id`, `level`, `kind`, `ref_id`) and `edges` (`from_node` → `to_node`, `length_m`, `kind`, `access`, `step_free`, `min_clear_width_m`, `exit_only`, `shape`, bearings).
- Edges are two-way, except that `exit_only = 1` may only be walked from → to.
- Filter edges to the user's needs:
  - A normal route uses `access = 'public'` only.
  - A step-free route also needs `step_free = 1`.
  - A width-limited route skips an edge whose `min_clear_width_m` is too small. NULL means "not surveyed", not "wide".
- Take a transition's cost from its `transition_type` (proposal 4.8.1; e.g. 2.5 s per side of a connector).
- Destinations:
  - A room is `SELECT node_id FROM rooms WHERE room_id = 'GGBL-1571'`. A suite member returns its parent's node.
  - For search, normalise the query like `alias_key()` and look it up in `aliases.alias_key`.
  - A room with `access = 'private'` sits on a private corridor; hide it or warn.
  - The `entrances` table has `lat` and `lon` for the outdoor handoff.

**Draw and announce**
- Draw each floor's PNG over `floors.image_left/bottom/right/top`.
- Draw paths from `edges.shape` (`'x y;x y;…'`, from → to order; reverse it when walking to → from).
- For a turn, compare the incoming edge's `end_bearing_deg` with the outgoing edge's `start_bearing_deg`, adding 180° to an edge walked backwards.
- A crossing is transition → `kind = 'connector'` edge(s) → transition, all with one `ref_id`. Announce `take_connector` on the first connector edge, and the new building and floor where `floor_id` changes.
- Count junction degree from edges, leaving out `spur` and `transition` edges.

**Don't rely on**
- Placeholder columns: `rooms.space_type` (always `other`), `entrances.entrance_class` (always `main`) and every `entry` (always `open`) carry no information yet (D11).
- `node_id` and `edge_id` across map edits. They are stable for identical input, but any map change can renumber them, so store `room_id` and `entrance_id` instead.
- Coverage beyond Dow 2 and GGBL 1. There are no stairs or elevators yet, and joins to untraced floors such as `GGBL1-EECS2` are absent.

**Smoke test.** This routes a Dow 2 room to a GGBL 1 room through the DOW2-GGBL1 doorway. The cost is a stand-in (metres plus 2.5 per transition), not the proposal's cost model. Run it from the repo root after a build:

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

The expected output ends with the transition, connector and transition edges of `DOW2-GGBL1`.

## Pipeline

```
load ──> validate (VCN-1) ──> align (VCN-2) ──> graph (VCN-3) ──> write
         R1–R9, R12, R17, R19   R10, R15           R11, R14, R16, R18
```

Each stage reports every problem it finds. The build stops at the end of the first stage with any rejection, exits 1 and leaves `build/` untouched. All output goes to `build.tmp/` first and is renamed to `build/` only after the package passes every check.

## Files

| File | Purpose |
| --- | --- |
| `environment.yml` | conda-forge env: Python 3.14, GDAL 3.13.3 (pinned, for reproducible checksums), shapely, pyproj, pytest |
| `pyproject.toml` | Package metadata. `version` is written to the manifest as `tool_version`. Holds the pytest config. |
| `a2b_convert/__init__.py` | `run()`: stage orchestration and staging |
| `a2b_convert/__main__.py` | CLI |
| `a2b_convert/load.py` | Reads floor files, CSVs and rasters into plain records |
| `a2b_convert/validate.py` | VCN-1 rules and warnings |
| `a2b_convert/align.py` | VCN-2: floors, connector pairing, floorplan PNGs |
| `a2b_convert/graph.py` | VCN-3: nodes and edges |
| `a2b_convert/write.py` | Writes the SQLite package and manifest |
| `a2b_convert/schema.sql` | The package contract (D9). Copied verbatim from the plan. Changing it needs B and D, and bumps `schema_version`. |
| `a2b_convert/checksum.py` | `checksum_v1` reference implementation (plan verbatim, plus an explicit close) |
| `tests/fixtures/make_fixtures.py` | Builds synthetic floor files, CSVs and rasters for the tests |
| `tests/test_*.py` | One file per stage (see Tests) |
| `tests/vectors/checksum_v1.{sqlite,sha256}` | Shared checksum test vector; XCTest asserts the same hash |
| `../../.github/workflows/map.yml` | CI: on pushes touching `map/` or `tools/convert/`, runs pytest, builds twice, compares checksums, uploads `build/` |

## `__init__.py`

- **`run(root, build, build_number) -> Report`**: loads, validates, then (for `build`) aligns, derives and writes. Returns `Report(problems, warnings, stage)`, where `stage` is the stage that rejected, or `"package"` on success. Its `try/finally` always removes `build.tmp/`. Old `build/` is replaced only on success.

## `__main__.py`

- **`main()`**: parses `validate|build`, `--root` (default: the nearest folder above the current directory that contains `map/floors.csv`) and `--build-number` (used in `package_version`; CI passes its run number). It prints warnings, then rejections as `file:layer:fid: Rn: message`, and returns 1 on any rejection.

## `load.py`

Reads everything once; the source files are never modified.

- **`Problem`**: one rejection or warning, `(file, layer, fid, rule, message)`. Every stage uses it. Feature ids appear only in messages, never in the package.
- **`Feature`**: one traced feature. `attrs` are trimmed, with empty strings turned into `None`. `geom` is a shapely geometry, or `None` when `geometry_problem` is set.
- **`FloorFile`**: one `<BUILDING>_<label>.gpkg`. Holds `layers` (the five required layers), each layer's EPSG code, and missing layers. `building` and `label` come from the file name (`None` if it doesn't conform, which is R17).
- **`geometry_problem()`**: R19 (null, empty, multipart, curved, Z or M) and R8 (a line with fewer than 2 vertices), detected from the OGR geometry type before shapely sees it.
- **`load(root) -> Source`**: reads `floors.csv`, `buildings.csv` and every floor file. It skips `_TEMPLATE.gpkg`, and `OUTDOOR.gpkg` until CX-1.
- **`read_raster()`**: a warped GeoTIFF's EPSG, north-up flag and bounds.

## `validate.py` — VCN-1

**Tolerances (D6):** `MERGE` = 1 cm, `ATTACH` = 0.5 m, `MAX` = 1.0 m. `SHARED_VERTEX` = 1 µm absorbs QGIS snapping noise (about 1e-9 m).

**Field rules:**
- `REQUIRED` lists the fields that may not be empty (R1). It deliberately omits fields that are not traced inputs:
  - room `space_type` and `access` (access comes from the corridor in VCN-3)
  - entrance `entrance_class` and `entry`
  - connector `entry`
  - entrance `exit_only` (empty means `no`)
- `ALLOWED` gives each field's allowed set, numeric range or regex (R2). `allowed()` dispatches on the rule's type.

**Shared helpers:**
- `hallway_lines()`: valid lines sorted by rounded coordinates, so tie-breaks never depend on file order or QGIS fids.
- `nearest()`: the line a point attaches to, plus any lines tied with it within 1 cm.
- `suite_members()`: splits `suite_members` on `;`.

VCN-3 imports all three.

**Checks:**
- **`check_tables()`**: `floors.csv` (whole or half levels, height 2.5–8 m), and per file:
  - the file name (R17)
  - missing layers (R1)
  - layer CRS (R9)
  - a floors row (R3)
  - the warped raster exists and is EPSG:32617 and north-up (R9)
  - a named `buildings.csv` row (R12)
- **`check_feature()`**: per-feature geometry (R8, R19), required fields (R1), allowed values and suite member numbers (R2), and the feature's floor against `floors.csv` (R3) and its file name (R17).
- **`check_connectors()`** (R5):
  - Pairs points by `connector_id`.
  - The id must name both points' floors, the points must be in different buildings, and an id may have at most two points.
  - A single point whose far floor has no floor file (e.g. `GGBL1-EECS2`) only warns `W-deferred`, and the graph skips it.
- **`check_vertical()`** (R6): every `vlink_id` needs at least two landings, on distinct floors, agreeing on kind and building.
- **`check_unique()`** (R7): room numbers and suite members are unique within a building, and so are `entrance_id`s.
- **`check_geometry()`**: per floor file.
  - Rejects R4: a point more than 1 m from every line.
  - Warns `W-snap`: a dangling line end within 0.5 m of another line.
  - Warns `W-cross`: lines crossing without a shared vertex.
  - Warns `W-vertex`: distinct vertices under 5 cm apart.
  - Warns `W-tie`: a point equally close to lines that project to different places.
  - Warns `W-barrier`: a line over 2 m with `step_free = no` or a `min_clear_width_m`.

## `align.py` — VCN-2

- **`floor_rows()`**: the package `floors` rows, with `floor_id` (`DOW-2`), `level`, height and image bounds from the GeoTIFF.
- **`connector_pairs()`**: doorway pairs with both sides traced. The owning side `a` is the floor named first in the id. R10 rejects sides on different levels.
- **`bridge_problems()`** (R15): bridge joins (`kind = connector` lines) aren't built yet (deferred in D1), so any such line is rejected.
- **`write_floorplans()`**: GeoTIFF → `build.tmp/floorplans/<file>.png` via GDAL. PAM is off, so no `.aux.xml` files are written.

## `graph.py` — VCN-3

Plan step numbers are given in brackets.

**Line geometry helpers:**
- `cumulative()`: distance along a line at each vertex.
- `at()`: the point at distance *s* along a line, returned as the exact vertex when *s* falls on one (so traced coordinates pass through untouched), plus whether it's traced.
- `position_on()`: projects a point onto a line, preferring that line's own vertex within 1 cm.
- `foreign_positions()`: where other lines' vertices or attach positions lie on a given line.

**`floor_graph(ff, floor, points)`**, one floor file at a time:
1. **Touch points** [2]: positions on each line where another line's vertex lies on it, or where its own vertex lies on another line.
2. **Attach** [1]: each point projects onto its `nearest()` line.
3. **`snap()`** [2]: slides each attach position along its line to a vertex or touch point within 0.5 m, else to the previous kept attach position within 0.5 m. This is why facing rooms share one attach node and no micro-edges appear.
4. **Split** [3]: each line is cut at touch points, its own attach positions, and attach positions of other lines lying on it. The last makes overlapping lines split identically, so a line traced twice is still caught by R14. Interior vertices stay as shape points (bends are not nodes).
5. **`cluster()`** [4]: union-find over piece ends within 1 cm.
   - Rejects R16 when a cluster is wider than 2 cm.
   - A cluster sits on its first traced vertex (by rounded coordinates), else on the mean of its computed points, rounded to 1 mm.
   - A piece whose two ends fall in one cluster is dropped.
6. **Corridor edges** [11]: copy `kind`, `access`, `step_free`, `width_m` (default 2.5), `min_clear_width_m` and `name` from the parent line.
7. **Feature nodes** [5, 6]: every point gets its own node at its attach node's coordinates. The attach node's kind becomes `attach`; all other corridor nodes are `junction`. The edge from attach to feature node depends on the layer:
   - Room: a `spur`. Room `access` is `private` if any corridor at its attach node is non-public (your rule). A `rooms` row is added, plus one row per suite member sharing the parent's node [7].
   - Connector or entrance: a `transition`. An entrance gets `lat`/`lon` [15] and `exit_only` from its point.
   - Vertical landing: a `transition`, with `exit_only` from `no_reentry`.

   Edge field defaults follow the plan's defaults table, with transition width = the narrowest corridor edge at the attach node.

**Across floors:**
- **`doorways()`** [9]: one `connector` edge between the two connector nodes.
  - Rejects R11 when the two connector nodes are more than 1 m apart.
  - Access is the stricter of the two points, `step_free` is set only if both are step-free, width is the narrower transition, and the name is the owning side's.
  - Also builds the `connectors` row.
- **`verticals()`** [10]: stairs and ramps join consecutive landings by level; elevators join every pair of landings. Also builds the `vertical_links` and `vertical_landings` rows. Only the synthetic test fixture exercises this until a second floor is traced.

**Finishing:**
- **`number()`** [14]: stable ids.
  - Nodes are sorted by (file, layer, x, y, kind, traced key) and numbered.
  - Each edge is oriented and finished by `finish_edge()`, then sorted by (lower id, higher id, kind, SHA-256 of shape) and numbered.
  - Any tie rejects R14: the same line traced twice.
- **`finish_edge()`** [12]:
  - Orientation (D8): spurs and transitions run attach → feature; all other edges run from the lower to the higher node id.
  - `shape`: rounded node positions with the interior vertices between them.
  - `length_m`: planar length of that shape.
  - Start and end bearings via `bearing()` (`atan2(dx, dy)`, 0–360). Both are NULL under 1 cm and on stair, elevator and ramp edges.
- **`connectivity()`** [13] (R18): over public edges, every public room node, public connector node and entrance node must share one component. Each cut-off group is reported with its closest gap.
- **`derive()`**: runs the above for all floors and returns the package tables plus problems.

## `write.py` — package output

- **`write()`**:
  1. Applies `schema.sql`, with `journal_mode=DELETE` (never WAL) and foreign keys on.
  2. Inserts every table in one transaction, with `defer_foreign_keys`, in the fixed checksum order and primary-key order.
  3. Computes the checksum and writes the manifest.
  4. Runs `foreign_key_check` and `integrity_check`, then `VACUUM`.
- **`insert()`**: column list and order come from the live schema (`PRAGMA table_info`), so row dicts may carry extra keys.
- **`building_rows()`**: centre of each building's hallway bounding box, name from `buildings.csv`, `indoor_mapped = 1`. Footprint and destination stay NULL until CX-1 and CX-A2.
- **`alias_key()` / `alias_rows()`**: NFKC, lower case, with spaces, dots and dashes removed ("G.G. Brown 1571" → `ggbrown1571`). Empty and duplicate keys per room are dropped.
- **`source_commit()`**: `git rev-parse HEAD`, plus `-dirty` if `map/` or `tools/convert/` has uncommitted changes.
- Placeholders: room `space_type = other`, entrance `entrance_class = main`, and `entry = open` everywhere.

## `checksum.py`

- **`checksum(path)`**: SHA-256 over typed binary encodings of every table except `manifest`, in fixed table and primary-key order, so Python and Swift agree byte for byte. It is the plan's reference code with one change: the connection is closed explicitly, because an open handle stops `build.tmp/` being renamed on a Windows drive.

## Tests

`tests/fixtures/make_fixtures.py` builds small worlds in local metres from `ORIGIN` (North Campus, UTM 17N):
- `hall()`, `room()`, `conn()`, `entrance()`, `vert()` and `raw()` describe features.
- `clean()` is the baseline Dow 2 + GGBL 1 doorway world.
- `write_root()` writes the floor files, CSVs and rasters.
- `build()` runs a full build and asserts that a rejected build leaves `build/` unchanged.
- `derive()` returns the VCN-3 tables in memory.
- `make_checksum_vector()` regenerates the shipped vector.

| File | Covers |
| --- | --- |
| `test_validate.py` | One broken fixture per VCN-1 rule (must trigger exactly that rule), clean fixture, stage gating, warnings, connector ids, deferred connector, half levels |
| `test_align.py` | R10, R15, owning side, floorplan PNGs and bounds |
| `test_graph.py` | R11, R14, R16, R18, every feature imported once, bends, barriers, node kinds, feature nodes, clustering, attach reuse, facing rooms, suite members, room access, doorway joins, crossing fields, synthetic stair and elevator, orientation, bearings, stable ids, coordinates |
| `test_write.py` | Alias keys, staging, determinism, manifest formats and counts, `journal_mode`, no open file handles after a build |
| `test_checksum.py` | The shipped vector matches the published hash; a vector rebuilt from `schema.sql` matches too |

## Where this departs from the plan

- **Untraced fields** (team decision, Oct 20): `space_type`, `entrance_class` and `entry` are ignored and written as placeholders. Room `access` comes from the corridor. An empty `exit_only` means `no`.
- **One-sided connectors:** a connector whose far floor isn't traced is skipped with a warning instead of rejected under R5.
- **Bridge joins:** rejected (R15) until the first bridge is traced.
- **Ramp edges:** `step_free = 0` until ramps are decided.
- **Extra split:** an attach position also splits any other line lying on it, so overlapping lines split identically.
- **Python 3.14** instead of the plan's 3.11+.

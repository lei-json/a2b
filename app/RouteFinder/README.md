# RouteFinder: architecture and design guide

This Swift package provides the routing core for A2B: it loads the read-only map package built by `tools/convert`, derives a route index once, and supports endpoint resolution, baseline and reroute searches, ranked alternatives, navigation-session state, and route instructions. Search, navigation, ranking, and instruction synthesis remain independent of UI and platform location APIs; only `LocationFeed.swift` touches CoreLocation. This guide explains the package architecture and the reasons behind it; code doc comments hold line-level detail.

**IOPE-1:** The package also loads the existing directory and resolves typed endpoints; see [implementation and remaining map requirements](../../feature_plans/IOPE-1_Endpoint_Resolution_Implementation.md). Building-only resolution selects a reachable marked entrance by shortest walking distance and retains that entrance through alternatives and rerouting, unless that door itself is reported blocked (section 12.1). The existing connector-inclusive `buildingEndpoint()` API is unchanged and is not used for IOPE-1 selection.

**Completed navigation features:** NAV-1 models the session lifecycle and logs each state transition with its trigger; `planTrip` goes from a request to a session with ranked options; RANK-2 requests and filters RouteFinder-generated alternatives; IOPE-3 builds the route record with its legs; IOPE-4 turns a `RoutePath` into edge-accounted instructions; NAV-3's thin GPS feeds positions to the session. Their package APIs are summarized in [implemented feature APIs](#implemented-feature-apis).

**IOPE-A2 and IOPE-A3:** `NavigationSession` owns the trip, its exclusions and every reroute; see [section 12](#12-rerouting-and-trip-exclusions-iope-a2-iope-a3).

**References.** "4.8.1"-style numbers are sections of `A2B_Technical_Implementation_Proposal.md` (repo root). The full design, with every rule this guide summarises, is `feature_plans/IOPE-2_Route_Search_Implementation_Proposal.md` (seventh draft, Oct 29). R-rules and the package tables are the converter's; see `tools/convert/README.md`.

---

## 1. The 30-second answer

> Route search is one A\* over an index built once from the shared map graph. Every rule that decides *where* a route may go (public space only, step-free, width, exclusions, one-way doors) is an edge filter, and every rule that decides *how much* it costs is an integer edge cost in milliseconds. Baseline routes, reroutes, and RANK-2 alternatives use that same search. Ranking asks for targeted profiles and penalty rounds, then filters RouteFinder results using standard-cost metrics, path IDs, and route overlap. IOPE-4 maps the resulting half-edge sequence to turn, feature, building-change, start, and arrival instructions. NAV-1 holds the session state and logs state changes without starting platform location services itself. A fixed integer tie-break makes searches deterministic, and each route is fingerprinted by `path_id`.

What the real package (Dow 2 + GGBL 1) gives the index:

| | Count | Notes |
|---|---|---|
| Nodes | 434 | One slot each, in `node_id` order |
| Package edges | 440 | 115 raised by 1 mm to their straight line (section 6.4) |
| Public edges | 431 | 9 private corridor edges left out of the index |
| Half-edges | 866 | Two per public edge (none of today's edges is `exit_only`) |
| All-pairs searches | ~374,000 | Every ordered pair of public nodes, checked against the oracle |

The test suite includes routing oracles, endpoint and map validation, route ranking, and navigation-session behavior. Fixture-backed acceptance tests require the environment variables documented below.

## 2. Running it

Needs a Mac with Xcode 26 (Swift 6.2+) and the converter's conda environment `a2b`. `build/` is never committed, so the tests read their data from environment variables, and a missing file fails the test rather than skipping it. The app's own copy of the map is committed under `Sources/MapStore/Resources`: run `./sync_map_assets.sh` after rebuilding the map, or `theBundledMapMatchesAFreshBuild` fails.

```bash
conda activate a2b
cd tools/convert
python -m a2b_convert build                                    # -> ../../build/a2b_map.sqlite
PYTHONPATH=.:tests python -m fixtures.make_fixtures multi_floor /tmp/a2b/fixture

export A2B_PACKAGE=$PWD/../../build/a2b_map.sqlite
export A2B_FIXTURE=/tmp/a2b/fixture/build/a2b_map.sqlite
export A2B_EXPECTED_PACKAGE=/tmp/a2b/expected_package.csv
export A2B_EXPECTED_FIXTURE=/tmp/a2b/expected_fixture.csv
export A2B_EXPECTED_CONSTRAINED=/tmp/a2b/constrained

python -m a2b_convert oracle "$A2B_PACKAGE" "$A2B_EXPECTED_PACKAGE"
python -m a2b_convert oracle "$A2B_FIXTURE" "$A2B_EXPECTED_FIXTURE"
mkdir -p "$A2B_EXPECTED_CONSTRAINED"                           # IOPE-A1: all 8 constraint combinations
for sf in 0 1; do for w in none 0.9; do for e in none DOW-ELEV-1; do
  args=(); [ $sf = 1 ] && args+=(--step-free); [ $w != none ] && args+=(--min-width $w); [ $e != none ] && args+=(--exclude-vlink $e)
  python -m a2b_convert oracle "$A2B_FIXTURE" "$A2B_EXPECTED_CONSTRAINED/constrained_${sf}_${w}_${e}.csv" "${args[@]}"
done; done; done

cd ../../app/RouteFinder
swift test -c release -Xswiftc -enable-testing                 # optimized; -enable-testing keeps @testable import
```

CI (`.github/workflows/route.yml`) runs exactly these steps on a macOS runner, for pull requests to `master` that touch `app/RouteFinder/**`, `map/**` or `tools/convert/**`. macOS runners bill at 10× on private repos, so run the same command locally before every push.

---

## 3. The problem

**Routing input:** `a2b_map.sqlite`, read through four tables. IOPE-1 resolves typed places and IOPE-3 supplies the route request before search. IOPE-4 consumes a `RoutePath` and the same graph to produce instructions; NAV-1 models the session that owns route selection and progress.

| Table | Columns the search uses | What they decide |
|---|---|---|
| `nodes` | `node_id`, `x`, `y`, `level`, `floor_id`, `kind`, `ref_id` | Heuristic distance; stair and elevator direction; which floor a node is on |
| `floors` | `floor_id`, `building_id` | Which building a node is in, for building endpoints and mostly-outdoor |
| `edges` | `edge_id`, `from_node`, `to_node`, `kind`, `transition_type`, `length_m`, `access`, `step_free`, `min_clear_width_m`, `exit_only`, `shape` | Cost; whether the edge is walkable; where a GPS point splits an edge |
| `vertical_landings` | `vlink_id`, `node_id` | Resolving an excluded stair or elevator to its landing nodes |

**Outputs:** route operations return an `Outcome` containing a `RoutePath` (half-edges with direction, node IDs, cost in ms, labels, `path_id`) or a typed result (section 5.6). RANK-2 returns an ordered baseline-plus-alternatives list; IOPE-4 returns ordered `RouteInstruction`s; NAV-1 exposes session state and trigger-stamped events.

**Why it's hard:**
- **Determinism.** Swift seeds its hashing per process, so a `Set` or `Dictionary` iterated in a hot path gives a different route on the next launch. RANK-2 drops alternatives by `path_id`, so an unstable tie-break breaks ranking, not just tests.
- **Two languages must agree exactly.** The oracle is Python, the app is Swift. Floating-point distances and `round()` vs `.rounded()` differ by a millimetre or a half, which is enough to flip a tie.
- **Hard rules must be unbreakable.** No cost setting may route a step-free user over a step, through a reported blockage, or through a staff-only corridor.
- **Failures must say what to relax.** "No route" is not enough: the UI has to offer "drop step-free" or "drop the width limit", and never offer a route through an exclusion.

---

## 4. Architecture

```
 a2b_map.sqlite ──► MapStore.loadPackage      read-only; schema_version ≤ 1; checksum_v1 recomputed and compared
                          │                    every NOT NULL column read strictly (no NULL → 0 coercion)
                          ▼
                    MapGraph (S6)              immutable: every column of nodes, edges, floors, vertical_landings
                          │                    shared with positioning and floor drawing, private edges included
                          ▼
                    RouteSearch.build          RouteIndex: slots, public half-edges, standard costs, components
                          │                    refuses a map that breaks a property the search relies on
 IOPE-1 ─ Endpoint ─┐     │
 trip ─ Constraints ┼──►  resolve ──► Trip (+ Overlay for GPS points) ──► search(filter, profile) ──► RoutePath
 RANK-2 ─ Request ──┘     │  same_place / unresolved_endpoint             │ nothing found
                          ▼                                               ▼
                    Outcome                                         diagnosis re-runs → typed failure
 request + Preference ──────────► NavigationSession.planTrip ──► session + ranked options with explanations
 RoutePath + MapGraph ──────────► makeRoute ──► Route: legs, instructions, geometry
 LocationFix ───────────────────► session.receive ──► tracking, outdoor steps, NAV-6 arrival
 NavigationSession ────────────► state + trigger-stamped lifecycle events
```

| File | Owns |
|---|---|
| `MapStore/MapGraph.swift` | The shared graph's plain records (`Node`, `Edge`, `Floor`, `Landing`) with every package column |
| `MapStore/MapStore.swift` | `loadPackage`, strict row readers, the Swift port of `checksum_v1` |
| `RouteFinder/Index.swift` | `RouteIndex.build`: slots, edge facts, half-edges, build-time checks, connected components |
| `RouteFinder/Cost.swift` | The pinned rounding rule, integer square roots, cost table, `SearchLabel`, `CostProfile` |
| `RouteFinder/Search.swift` | `Filter`, `Trip`, the binary heap, A\*, the 5 m arrival check |
| `RouteFinder/Overlay.swift` | GPS snapping and the per-request temporary-node overlay |
| `RouteFinder/RouteFinder.swift` | Route and alternative search APIs, resolution, blocked-span halves, report expansion, failure diagnosis, `path_id`, standard-cost metrics |
| `MapStore/BundledMap.swift` | The map committed with the package, its floorplan URLs and the OpenStreetMap attribution |
| `RouteFinder/Route.swift` | The immutable `Route` record and its builder: legs, instructions, drawable geometry |
| `RouteFinder/LocationFeed.swift` | `LocationFix`, and live, replayed and simulated fixes as streams |
| `RouteFinder/Ranking.swift` | RANK-2's speed and distinctness filter |
| `RouteFinder/Ranking/RouteRankingEngine.swift` | Triggers, the alternative request, scoring, pruning and the 1.5 s budget |
| `RouteFinder/NavigationSession.swift` | The trip: `planTrip`, step progress, GPS intake, undoing an arrival, options, route history, exclusions, the one reroute path, the hold and rate limit, NAV-6 arrival rules, the state machine |
| `RouteFinder/Instructions.swift` | IOPE-4 steps: wording, 5 m merging and rounding, time per step, room-number landmarks |

**Three architectural rules:**

1. **Dependencies point one way:** `MapStore` (SQLite, CryptoKit) knows nothing of routing; `RouteFinder` imports `MapStore` only for the record types and never touches SQLite or UI. Arrays in, paths out, so the in-memory outdoor fixture needs no package file.
2. **Built once, read only.** The index is immutable after `build`. Each request gets its own small `Trip` and, for GPS points, its own `Overlay`; nothing a request does is visible to the next.
3. **Plain data, no frameworks.** Flat arrays indexed by slot, plain structs and enums, `Result` with typed throws for loading. The binary heap is hand-written because the package uses Apple system frameworks only (no swift-collections).

---

## Implemented feature APIs

These features build on route search while keeping their responsibilities explicit.

### NAV-1 session lifecycle

`NavigationSession` is a value type with the states `planned`, `started`, `tracking`, `deviated`, `rerouting`, `paused`, `arrived`, and `ended`. Planning creates the session UUID and records a plan event. Operations validate allowed transitions and append an event containing `from`, `to`, and the trigger. Positioning is active only while the session is between start and arrival/end and the current leg enables positioning. Outdoor GPS tracking and indoor confidence tracking have separate gates; manual legs remain in `started` until advanced or ended. Arrival must pass NAV-6 validation: manual confirmation works for either endpoint type; outdoor automatic arrival requires valid GPS within 15 m of the fixed routing destination for 5 continuous seconds; the future LOC-A2 signal is accepted only for indoor destinations in automatic mode. Callers cannot trigger arrival by submitting `.arrivalRule` directly. A generated `.arrive` instruction is guidance text and does not change session state.

### RANK-2 alternative generation

`RouteRankingEngine.rankRoutes` returns the baseline alone when neither a non-Fastest preference nor a weather trigger applies; an explicit Fastest blocks the weather trigger. Otherwise it requests all-indoor, mostly-outdoor, the optional exclude-stairs profile, and up to three cumulative penalty rounds, whatever the preset. RouteFinder creates and validates each candidate under the original trip filter; ranking does not manufacture routes. `RouteSearch.distinctAlternatives` then drops candidates beyond `1.5 × baseline + 5 minutes` and candidates sharing more than 80% of the shorter route's length with a kept route. A targeted route may pass the overlap filter when its outdoor time or floor-change count differs materially from each kept route. The search, the filter and scoring all run inside the 1.5 s budget; `alternativeRoutes` stops between searches when cancelled, and a timeout returns the baseline alone.

### Planning a trip

`NavigationSession.planTrip(origin:destination:constraints:preference:weather:positioning:search:now:)` plans the baseline, ranks, attaches the options and selects the top pick, searching once. `PlannedTrip.options` is in ranked order with each explanation. A failure is a `PlanFailure`, whose `message` is written for the user. A baseline shown alone reads "Fastest route", or "Fastest route, no alternatives found" when alternatives were looked for.

### IOPE-3 route record

`Route` carries `legs`, split by mode and floor, which cover its half-edges and instructions exactly, in order. A step belongs to the leg it ends on. `Route.geometry` gives one line per half-edge in map metres, clipped where GPS snapping split an edge. `RouteMetrics` adds `stairs`, `elevators` (rides, so consecutive elevator edges count once) and `connectors`.

### Step progress and undoing an arrival

`stepIndex` indexes `activeRoute.instructions` across the whole route. `currentInstruction`, `remainingInstructions`, `remainingTimeMS`, `currentRouteLeg`, `isOnFinalStep`, `isOnFinalIndoorLeg` and `offersManualArrival` read from it. `advanceStep` stops at the last step and refuses on a positioned leg; a tap past a leg's last step ends that leg. `advanceLeg` jumps to the first step of the next leg of that kind, and stays put when none is ahead.

`lastConfirmedLandmark`, `routeLandmarks` and `currentStepOrigin` serve "last confirmed", "Fix my location" and the default reroute start. After a reroute, guidance starts at the new route's first walking step, with the reroute's origin as the last confirmed place. `lastRerouteChangeMS` holds the time change for the "+N min" notice, and `RerouteResult.message` has text for every result.

`undoArrival` returns from `arrived` to `started` on the final step, clears `arrivalResult` and records nothing. An outdoor destination re-arms only after GPS leaves the 15 m radius.

### Thin GPS (NAV-3, demo scope)

`LocationFeed` gives `live()`, `replay(_:speed:)` and `simulatedWalk(along:)` as plain streams of `LocationFix`, a position in map metres. `session.receive(_:receivedAt:)` is the one entry: it starts tracking on a good fix, moves outdoor steps forward and feeds NAV-6, and never ends a leg. `resolver.resolve(fix:)` gives a start location and refuses a fix worse than 20 m. Automatic door switching, off-route detection, background tracking and GPS indoors are out of scope. The app must declare `NSLocationWhenInUseUsageDescription`.

### Search

`resolver.suggestions(for:includingEntrances:limit:)` matches room numbers, aliases and building names by prefix as someone types. `resolve(text:)` still settles on one place once a choice is made. Entrances appear only when picking a start, named after the nearest public room, because the package has no entrance names.

### Bundled map

`BundledMap.load()` and `BundledMap.floorplanURL(_:)` read the committed copy. Keep `BundledMap.attribution` visible on the map.

### IOPE-4 instruction synthesis

`InstructionSynthesizer.instructions(for:in:destination:)` returns `RouteInstruction` values beginning with `.start` and ending with `.arrive`. Each instruction records the indexes of its route half-edge occurrences, so merged runs account for every traversed edge once, including split edges and repeated edge IDs. Turn classification uses the incoming hallway's final-segment bearing and outgoing hallway's first-segment bearing, reversed for backward travel, and applies the published angle bands only at real junctions. Feature steps cover stairs, elevators, doors and connectors; a door is one step, and a connector crossing is one sentence with the far building, its floor label and the matching-level phrase. A run after a turn belongs to that turn, steps under 5 m merge into the next one, and distances round to 5 m. Each step also has `timeMS`, `floorID` and a room-number `landmark`. The arrival step names the destination room.

## 5. The core algorithm, step by step

Worked example from the multi-floor fixture: **DOW-101 → DOW-201**, one floor up. Dow 1 and Dow 2 are 40 m corridors along y = 0; the stair lands at x = 40 on odd floors and x = 37 on even ones, so each flight has 3 m of horizontal length.

```
  Dow 2:   ●───────────────────────r201──────────────────[37] stair landing
           0                       20                     │  3 m flight, up 2 half-levels
  Dow 1:   ●───────────────────────r101───────────────────────[40] stair landing
```

### 5.1 Build the index (`RouteIndex.build`, once per launch)

1. **Slots.** Nodes sorted by `node_id` get dense positions 0…N−1. Every per-node fact is an array indexed by slot: x and y in whole millimetres, level in whole half-levels (`Int(exactly: level × 2)`), floor, building, kind.
2. **Edge facts.** Each package edge records kind, transition type, step-free, width, building (only when both ends are in the same one) and its **stored length**: the larger of its millimetre length and the straight line between its ends, rounded up.
3. **Build-time checks.** The map is refused, with a `RouteIndexError`, if a reference dangles, an ID repeats, a level is not whole or half, a transition has no type, a spur or transition has length or joins two points, a spur or transition does not run attach → feature, an edge is more than 1 mm shorter than its straight line, or a room node is not a dead end on exactly one spur.
4. **Half-edges.** Each public edge becomes two half-edges, forward and backward, each carrying its standard cost; the backward half of an `exit_only` edge is left out. Non-public edges get none: no profile or constraint can make them walkable. Half-edges are grouped by starting slot and sorted by `edge_id`.
5. **Components.** Union-find over public edges, ignoring direction, constraints and exclusions; each component is named by its lowest slot.

### 5.2 Cost every half-edge (`standardCost`)

| Half-edge | Cost |
|---|---|
| Corridor, lobby, connector, ramp | length ÷ 1.3 m/s |
| Outdoor, entrance link | length ÷ 1.4 m/s |
| Spur, ramp transition | 0 |
| Connector transition | 2.5 s each side |
| Entrance transition | 10 s |
| Stair / elevator transition | 5 s / 40 s entering the landing, 0 leaving |
| Stair | 7.5 s per half-level up, 5.5 s down, plus length ÷ 1.3 m/s |
| Elevator | 2.5 s per half-level, plus length ÷ 1.3 m/s |

Walking time is millimetres × 1000 ÷ mm/s, **rounded up**. For the example: 20 m to the stair is 15,385 ms, entering the stairwell 5,000, two half-levels up 15,000, the 3 m flight 2,308, and 17 m back along Dow 2 another 13,077: **50,770 ms**. The elevator would cost 75,770, so the stair wins. At four floors up (DOW-101 → DOW-501) the elevator wins, 98,462 against 112,694: the 4.8.1 crossover, checked by test.

### 5.3 Resolve the request (`resolve`)

- **Endpoints become slot sets.** A room or node is one slot. A building (`buildingEndpoint`) is every entrance and connector end on its side as starts, minus exit-only entrances as goals. A GPS point is snapped first (5.5).
- **Answered without searching:** an endpoint not in the graph → `unresolved_endpoint`; a start that is a goal, two GPS points within 1 cm, or an origin inside the destination building → `same_place`.
- **Exclusions become a blocked mask** over edge positions: the named edges, plus every edge touching a landing of an excluded vertical link. A start on an excluded landing may still step off it along its transition.

### 5.4 Search (`search`)

```
for s in starts: best[s] = 0; push (h(s), 0, s)
while queue not empty:
    (f, g, u) = pop smallest                 # heap ordered by (f, g, slot), all Int
    if g > best[u]: continue                 # stale entry
    if u is a goal: return path back from u
    for half in overlay[u] ++ index[u] (minus split edges), edge_id order:
        if profile excludes its kind or the filter fails it: continue
        g2 = g + cost(half, profile)
        if g2 < best[half.to]: record, push (g2 + h(half.to), g2, half.to)
```

- **Heuristic:** straight line to the nearest goal in whole millimetres (integer square root, rounded down) at 1.4 m/s, rounded down. Every stored length is at least its straight line, no speed exceeds 1.4 m/s, costs round up and the estimate rounds down, so the heuristic is *consistent*: A\* returns the cheapest path and never reopens a node.
- **Tie-break:** a record is replaced only by a *strictly* cheaper one, so among equal-cost paths the first found wins, and "first" is fixed by the integer heap order and the sorted neighbour lists.

### 5.5 GPS points (`snap`, `makeOverlay`)

A fix or dropped pin snaps onto the nearest public **outdoor** edge that passes the trip's filter (by perpendicular distance in millimetres, ties to the lowest `edge_id`), so a step-free user never lands on steps. If none passes, it snaps ignoring the filter, so the diagnosis can still name the cause. Within 1 cm of an end node, that node is used. Otherwise the edge is split into numbered parts at a temporary node (negative node ID, slot ≥ N); the whole edge's half-edges are hidden for that request, so one walk has one `path_id`. Start and goal on the same edge give three parts, the middle one the direct link.

### 5.6 Diagnose failures (`route`)

1. **Different components** → `private_access_only` if IOPE-1 marked a private room, otherwise `no_route`. No search needed.
2. **Same component, nothing found:** re-run with step-free and width both dropped. If that works, re-run each alone and return `no_route_under_constraints` listing every single relaxation that works, or `.both`.
3. **Exclusions active:** re-run with everything relaxed. If that works, `blocked_by_exclusions`; that route is only for the diagnosis and is never offered.
4. **Otherwise** a one-way door is the cause: `no_route`.

At most four extra runs, for the baseline and reroutes only. A targeted alternative that finds nothing is just missing from `Alternatives`.

### 5.7 Fingerprint the path (`makePath`)

`path_id` is the SHA-256 (lower-case hex) of the manifest checksum, then one line `<edge_id> <part> f|b` per half-edge walked, with `T <x dm> <y dm>` lines before and after for temporary endpoints. It fingerprints the **half-edge list**, not the node list, because two parallel hallways between the same junctions share a node list but are different routes.

---

## 6. Key design decisions

Each entry gives the decision, the reason for it, and the alternative it beat.

**6.1 Filters for where, costs for how much.**
- *Why:* if step-free were a large cost instead of a filter, a long enough detour would make a step "worth it". Filters cannot be traded away by any profile.
- *Consequence:* one search, many profiles. Baseline, reroute and all six alternatives share one tested algorithm.

**6.2 Whole milliseconds, not floating seconds or deciseconds.**
- *Why integers:* a sum of integers never depends on the order it was added up, so the same path always costs the same and two equal costs really are tied.
- *Why milliseconds:* corridors are cut at every attach node (about 4.25 m per piece today), and each piece rounds up on its own. In deciseconds that adds ~0.05 s per piece, so routes would prefer corridors with fewer doors along them, a tracing artefact.

**6.3 One pinned rounding rule, shared with the oracle.**
- `floor(v × 1000 + 0.5)` for metres to millimetres; integer square roots from millimetre coordinates; walking time rounded up.
- *Why:* Python's `round()` and Swift's `.rounded()` treat halves differently (`decimetres(0.25)` is 3; `round(2.5)` is 2). With no floating-point distance anywhere, Swift and Python agree to the millimetre.

**6.4 No edge shorter than its straight line.**
- The stored length is lifted to the rounded-up chord; the build refuses anything more than 1 mm short.
- *Why:* outdoor edges cost exactly the heuristic's speed, so a millimetre of rounding could let the estimate overshoot and break A\*'s exactness. Today this raises 115 of 440 edges by 1 mm.

**6.5 Profiles can only raise costs, and are built inside the Route Finder.**
- A profile can penalise edges (×1.5, 2.25, 3.375), exclude `outdoor`, entrance-link or `stair` kinds, scale indoor kinds outside the endpoint buildings by 4, or add a surcharge to a transition type. Excluding spurs or transitions is a precondition failure, since it would silently make every room unreachable.
- *Why:* the heuristic stays a lower bound under every profile. RANK-2 passes a symbolic `AlternativeRequest`, not raw profiles, so every alternative obeys the same rules as the baseline, and penalty rounds can depend on results produced inside the same call.

**6.6 Slots and flat arrays, not dictionaries.**
- *Why:* determinism and speed. Per-process hash seeding never touches path order, and search state is a few arrays sized to the node count. All sets entering the API (`Endpoint`, `Constraints`) become sorted arrays at the boundary.

**6.7 Connected components answer failures for free.**
- *Why:* a failing A\* explores everything it can reach, the most expensive case. One union-find pass at build time turns the common failure (different components) into an O(1) check; only constraint and exclusion failures pay for re-runs.

**6.8 GPS points as a per-request overlay, not index mutation.**
- *Why:* the index is shared and immutable. The overlay holds the temporary nodes and parts, the search reads overlay then index, and split edges are hidden so `path_id` stays unique per walk.

**6.9 Strict loading over lenient loading.**
- A NULL in a required column, an unknown enum value, a flag other than 0 or 1, text in a REAL column, a bad shape or a repeated ID refuses the package.
- *Why:* a coerced `0` or `""` would route on wrong data silently, which is worse than failing loudly at launch.

**6.10 Naming that survives SwiftUI.**
- The entry point is `RouteSearch`, not `RouteFinder`, and the path type is `RoutePath`, not `Path`.
- *Why:* SwiftUI has its own `Path`, and a type sharing the module's name would make `RouteFinder.RoutePath` unreachable from any view file that imports both.

**6.11 Performance.**
- The baseline profile keeps standard costs, so a step is one add. The heuristic is memoised per slot. `Trip` is a final class: as a struct holding the index, every closure capture retained its ~25 arrays (the debug all-pairs run fell from 615 s to 406 s).
- Searches run one after another; they are small, and parallelism would only add result-ordering rules.

---

## 7. How we know it's right

| Evidence | What it shows |
|---|---|
| All-pairs oracle (`AcceptanceTests`) | For every ordered pair of public nodes, on both the real package and the fixture, the cost (or absence of a route) equals `python -m a2b_convert oracle`, an independent Dijkstra with its own cost function written from 4.8.1 |
| Constrained oracle and Dijkstra | All 8 combinations of step-free, a 0.9 m width limit and the excluded elevator match the oracle, and a Swift Dijkstra over the same filter matches A\*, isolating the search from the filter |
| Public space only | Every edge on every path is `access = public` in the package's own `edges` table |
| Same path every time | Every pair run twice, the second time in reverse order, gives identical `path_id`s; `Tests/golden_path_ids.txt` checks 10 named requests across fresh processes |
| Hand-worked costs (`CaseTests`) | Stair, elevator crossover, parallel hallways and the doorway crossing match the costs worked out in `make_fixtures.py` |
| Cost table (`CostTests`) | Every row of 4.8.1 both ways; the pinned rounding rule; profile arithmetic rounds up once |
| Index checks (`IndexTests`) | Each build-time property, broken on purpose, is refused |
| Loader (`MapStoreTests`) | `checksum_v1` matches the converter's published test vector; a newer schema or a tampered row is refused |

**Fixtures.**
- **Multi-floor** (`make_fixtures.multi_floor`): built by the converter, so it is a real checksummed package that passes R18. Dow 1–5 with a stair and an elevator, an exit-only stairwell door, a private shortcut, a cut-off private room, parallel hallways, GGBL 2 across a doorway with a narrow door, a stepped hallway and an exit-only entrance.
- **Outdoor** (`Support.outdoorGraph`): arrays in the test, since the converter has no outdoor edges until CX-1. Two buildings joined indoors and outdoors, a covered path, a stepped spur, an exit-only entrance and a ramp to a mezzanine.

---

## 8. Bugs found and fixed

These came from the first external review of the implementation. Each now has a regression test.

| # | Bug | Root cause | Fix |
|---|---|---|---|
| 8.1 | An excluded door was walkable from a building origin | The step-off exception unblocked any start's transitions, and a building's starts include its doors | Step-off applies to vertical landings only (`excludedDoorStaysExcludedFromABuildingOrigin`) |
| 8.2 | A malformed package routed instead of failing | NULLs, unknown enum values and text in REAL columns were coerced to 0, "" or nil | Strict row readers; every NOT NULL column is required |
| 8.3 | A level of 1.3 was priced as a half-level | `Int((level × 2).rounded())` | `Int(exactly:)`; any other level refuses the map |
| 8.4 | A typeless transition passed as a free spur | Kind and transition type were checked separately | Transition ⇔ non-nil type, enforced at build |
| 8.5 | `reroute` could return `same_place` | `same_place` was decided in two places | Decided once in `resolve`; `reroute` maps it to `destination_reached` |
| 8.6 | `RouteFinder.Path` unusable next to SwiftUI | Name clashes with the module and with SwiftUI's `Path` | `RouteSearch` and `RoutePath` |
| 8.7 | CI read empty temp paths | `runner.temp` is unavailable in job-level `env` | Paths exported through `GITHUB_ENV` in the first step |

---

## 9. Likely questions, with answers

**Q: Why A\* and not Dijkstra?**
A: The straight-line heuristic is consistent under every profile (6.4, 6.5), so A\* returns the same cost as Dijkstra while expanding far fewer nodes on a large map. Dijkstra still exists in the tests, as an independent check, and in the 5 m arrival check, where distance, not cost, is bounded.

**Q: Why not just store costs in the package?**
A: Costs depend on direction (stairs up vs down, entering vs leaving a stairwell) and on the profile, and the cost table may be tuned without rebuilding maps. A `length_mm` column would remove the rounding rule from the app; it waits for schema version 2.

**Q: How do you know the Swift cost table is right, and not just self-consistent?**
A: The oracle is a separate Python implementation written from 4.8.1, not from the Swift code. A reference search sharing the Swift cost function would pass a cost-table bug.

**Q: What makes the same request return the same path on every phone?**
A: Integer costs, an integer heap order (f, g, slot), neighbour lists sorted by `edge_id`, sets turned into sorted arrays at the API boundary, strict-improvement replacement, and a fixed order and count of alternative searches. The golden file catches any hash-order leak a single-process test cannot.

**Q: Why does `path_id` include the manifest checksum?**
A: A path is only meaningful on the map it was found on. The checksum identifies the map's content, unlike `package_version`, which changes with every build. That is also why the golden file uses the fixture: every tracing edit would change the real package's `path_id`s.

**Q: How does "Dow → GGBL" not end at a GGBL exterior door?**
A: A building's goal set includes its connector ends, so the trip ends as the user crosses into GGBL. Dow has no traced entrance, but its connector still gives it a goal.

**Q: What happens when a step-free route doesn't exist?**
A: The diagnosis re-runs with step-free dropped, the width limit dropped, or both, and returns `no_route_under_constraints` with every option that works. The UI offers them; nothing is relaxed silently.

**Q: How do alternatives avoid showing the baseline twice?**
A: A result with the baseline's or an earlier result's `path_id` is dropped and its label is added to the path it repeats. Penalty rounds stop at the first repeat, because the next round would run with the same penalties.

**Q: How would this scale to the whole campus?**
A: Index build and component labelling are linear. After CX-A2 imports North Campus paths the graph may reach tens of thousands of nodes; the 50 ms reroute target (including up to four diagnosis runs) must be re-measured then. GPS snapping is a linear scan over outdoor edges and would be the first thing to index.

**Q: Why macOS only?**
A: The app ships on iOS, every route-search developer has a Mac, and `swift test` needs no simulator. Linux support would only have saved CI cost.

---

## 10. Known limitations

- The real package has one floor per building, so stairs, elevators, width limits, `exit_only` and parallel hallways are exercised only by the fixtures.
- Only 83 of the real package's 261 outdoor junctions have a step-free route to DOW-2114, because 23 stepped outdoor edges cut off the rest.
- Landmarks are the straight-line nearest public room, so one can sit behind a wall.
- `LocationFeed.live()` needs a device and hasn't been run; the tests use simulated walks.
- Private rooms cut off from public space return `private_access_only`; using private corridors for the last stretch is a possible later improvement.
- The mostly-outdoor connector surcharge (60 s per transition, 120 s per crossing) is a proposal, to be tuned once CX-1 gives real indoor-vs-outdoor pairs.
- Temporary points are fingerprinted in decimetres, so a reroute after a restored session can snap to a different edge near a junction.

---

## 11. Using it (for IOPE-1, IOPE-3 and RANK-2)

**Load once per launch:**

```swift
import MapStore
import RouteFinder

let graph = try loadPackage(at: packageURL).get()        // MapStoreError on a missing, newer or tampered package
let search = try RouteSearch.build(graph).get()          // RouteIndexError on a map the search cannot trust
```

**Route:**

```swift
let from = Endpoint(node: roomNodeID)                    // IOPE-1 resolves rooms; suite members use the parent's node
let to = search.buildingEndpoint("GGBL")                 // or Endpoint(x:y:) for a GPS fix in map coordinates
switch search.baselineRoute(from: from, to: to, constraints: Constraints(stepFree: true)) {
case .path(let path): break                              // hand to IOPE-3
case .noRouteUnderConstraints(let options): break        // offer each Relaxation
case .samePlace, .privateAccessOnly, .noRoute, .blockedByExclusions, .unresolvedEndpoint, .destinationReached: break
}
```

- **Exclusions** are edge IDs and vertical-link IDs only. The session expands what the user reported first (`RouteSearch.expand`): a vertical edge into its whole link and a connector into its three edges, with room spurs ignored. A blocked passage is the edges reported, not the whole hallway.
- **Alternatives:** `alternativeRoutes(from:to:constraints:baseline:request:)` with `AlternativeRequest(allIndoor:mostlyOutdoor:excludeStairs:penaltyRounds:)` (0–3 rounds; anything else is `nil`). A requested search whose label appears on no returned path and not in `baselineLabels` found nothing.
- **Reroutes:** only `NavigationSession` calls `reroute`, which is internal; callers say what happened through the session (below). The session passes the labels of the option the user picked; every targeted label it can honour applies, falling back to `standard` when that cannot succeed from the new origin. All-indoor doesn't apply from outdoors, and when a path carries both all-indoor and exclude-stairs, the search keeps to both. `reroute` returns `destinationReached` within 5 m of walked length on the origin's floor, and never `samePlace`. A GPS origin for a reroute comes from `EndpointResolver.resolve(reroutePoint:)`, which only asks for a room inside a footprint.

**Run a trip:**

```swift
var session = try NavigationSession.plan(origin: origin, destination: destination, constraints: Constraints(stepFree: true),
                                         positioning: .init(outdoor: false, indoor: false), search: search, now: .now).get()
try session.start()
switch try session.reportUnavailable(.reference("DOW-ELEV-1"), origin: origin, now: .now, search: search) {
case .switched(let route): break                         // already the active route; there is no accept step
case .atDestination: break                               // offer "I've arrived"; NAV-6 owns ending the trip
case .keptRoute(let failure): break                      // the old route stays, under a 60 s hold
case .recorded, .suppressed: break
}
```

- `rerouteOffRoute`, `rerouteBlockedRoute`, `rerouteFromHere`, `rerouteFromDoor`, `reportUnavailable` and `relaxConstraint` all run request, search and install in one call. Section 12 has the rules.
- Ranking's result goes to `attachOptions(offeredPaths:baselineLabels:now:search:)`, at most 3 paths; after Go only the baseline's labels apply.

**Read the path:**
- `halfEdges[i].forward` is relative to the edge's `from_node → to_node`. Reverse `shape` and add 180° to the bearings when it is `false`. A forward entrance transition is *leaving* the building.
- `part` is 0 for a whole edge, 1, 2, … for a GPS-split one; negative `nodeIDs` are temporary nodes.
- `costMS` is at standard costs, whatever profile found the path, so the number on screen is the number the search minimised.
- Store `pathID` on the Route; never store `node_id` or `edge_id` across map edits.

---

## 12. Rerouting and trip exclusions (IOPE-A2, IOPE-A3)

The search already knew how to reroute and how to avoid excluded edges. This work adds what was missing: a session that owns the trip, and a route record it can keep. There is no UI yet. Full reasoning: `feature_plans/IOPE-A2_A3_Rerouting_Implementation_Proposal.md`. Session lifecycle reference: `feature_plans/NAV-1_Navigation_Session_Implementation_Proposal.md`.

```
 Callers (later: UI, NAV-3 GPS) say what happened
        │  origin, time, search
        ▼
 NavigationSession    destination · constraints · labels per option · route history · hold · failure
        │  origin + the session's destination, constraints and picked labels
        ▼
 RouteSearch.reroute  internal: the session is the only caller
        │  Outcome.path
        ▼
 Route                immutable record wrapping RoutePath; its initializer is internal too
```

**Each call is synchronous.** It runs request, search and install in one mutating call, so a reroute switches the active route immediately, with no preview or accept step. `rerouting` is logged, but nothing outside the call can observe it. The worst `reroute` measured about 0.5 ms (release build on a Mac, today's map); re-measure on a phone and on the MVP map. Time is passed in as `now`, so the 10 s and 60 s rules are testable without a clock.

### 12.1 Operations

| Operation | Valid in | Origin | Reason | Gated? |
|---|---|---|---|---|
| `rerouteOffRoute` | `deviated` | Outdoor point, or nil if no path is nearby | `off_route` | Rate limit and hold |
| `rerouteBlockedRoute` | `started`, `tracking`, `deviated`, while `activeRouteBlocked` | Outdoor point | `exclusion_added` | Rate limit and hold |
| `rerouteFromHere` | `started`, `tracking`, `deviated` | GPS point or picked room | `user_request` | No |
| `rerouteFromDoor` | `started`, `tracking`, `deviated` | The entrance's inside node, so the door's 10 s isn't charged again | `different_entrance` | No |
| `reportUnavailable` | `started`, `tracking`, `deviated` | Optional | `exclusion_added` | No |
| `relaxConstraint` | `started`, `tracking`, `deviated` | Required | `user_request` | No |

**Throw or result.** A throw means the caller made a mistake, and nothing changed. A `RerouteResult` means the trip reached an outcome, even a failed one:

| Search outcome | Result | What the session does |
|---|---|---|
| A path | `switched(route)` | Installs it, resets the step and leg, clears the hold, the failure and `activeRouteBlocked` |
| Within 5 m of the destination | `atDestination` | Keeps the old route, sets the hold, clears the failure. It never arrives: NAV-6 owns that, so the caller just offers "I've arrived" |
| Any failure | `keptRoute(failure)` | Keeps the old route, sets the hold, stores the failure |
| Gated | `suppressed` | Nothing. It's dropped rather than queued, because a queued position would be stale |
| Report that needs no reroute | `recorded` | The exclusion is added; the route stays |

**A blocked selected entrance.** When the door IOPE-1 selected is reported blocked, the session switches to the nearest other reachable door and moves `destinationPoint`, once a search succeeds. With none reachable, the door stays the destination and routing to its outside continues with no failure, because the route never crosses it. With no origin, the report returns `keptRoute(.noKnownOrigin)` only if another eligible door exists.

**Arrival stays with NAV-6.** A reroute never ends a trip. `plan` sets `destinationPoint` from the baseline's endpoint, and it stays fixed through option changes and reroutes, which aim at it rather than at the original coordinate request. The one exception is the door switch above, which restarts the five seconds. `arrivalGPS`, `indoorArrivalSignal` and `arrive(by: .userArrived)` are the only ways to arrive, and a reroute doesn't restart `arrivalGPS`'s five seconds.

**State afterwards.** A session in `tracking` or `deviated` stays in `tracking` if it kept the old route, or if the new first leg is positioned and the same kind as the current one. Everything else goes to `started`, so a reroute never skips the check that a GPS fix is good enough.

**Options and labels.** `attachOptions` runs after planning, because `alternativeRoutes` needs the baseline path first. Labels are stored per `pathID` and read through `pickedLabels`, never from the active route, because a reroute can fall back to `standard` and would otherwise lose the user's choice. A baseline keeps exclude-stairs but not mostly-outdoor, which ranking requests on every run. `planTrip` keeps all-indoor on a baseline only for Stay Indoors, because ranking now searches all-indoor on every run too. After Go, only the baseline's labels apply.

### 12.2 Hold and rate limit

- **Rate limit:** an automatic reroute within 10 s of the last search is suppressed. Failed searches and manual reroutes start the window too. Manual reroutes are never delayed themselves.
- **Hold:** any kept route sets `holdUntil` to `now` + 60 s, and each failed attempt starts a new one. It clears on a new route, a return to the old route unless that route is known to be blocked, a leg change or expiry, but not on a new exclusion. It's a date rather than a flag so that it can expire.
- **No usable position:** with no origin, the session sets the hold and records `noKnownOrigin` without searching, leaving the state and `lastRerouteAt` alone. That hold is waived as soon as a call has an origin, so the retry runs at once.

### 12.3 Trip exclusions

`reportUnavailable` takes edges or a reference ID and expands them by what each edge is:

| Reported | What gets excluded |
|---|---|
| Room spur | Nothing. A report of only spurs throws `emptyReport` |
| Elevator, stair or ramp edge, or its transition | The whole vertical link, because excluding one flight just rides it via another stop at the same cost |
| Connector line, or its transition | The whole connector |
| Entrance transition, corridor, lobby, outdoor or entrance link | Exactly that edge |
| Reference ID | The vertical link, connector or entrance it names |

An exclusion lasts the whole trip and can't be undone; cancelling and replanning is the recovery. Only a *new* element on the active route sets `activeRouteBlocked`, or any later report would trigger a reroute once a blocked route had been kept. With no origin, that new element also sets the hold and returns `keptRoute(.noKnownOrigin)`; any other report is just `recorded`.

### 12.4 Leaving a blocked span

Corridors are cut at every attach node, so excluding a span usually traps the rooms along it, and a GPS origin on a blocked edge looks trapped too. The blockage could be anywhere in the span, but the way the user came is known to be passable, so `spanTravel` records the direction of travel on each individually excluded edge that was on the active route. The first recorded direction stays.

```
Against the recorded direction of travel, an excluded edge is passable only:
  OUT   from the origin back to where the span began
Forward travel on an excluded edge is never allowed.
```

- **Last resort.** `route()` tries the targeted profile, then `standard`, then `standard` with these halves, then the failure diagnosis. Someone with a clean route takes it.
- **It can't be crossed.** `spanHalves` walks only outward from the origin, so a route from elsewhere can't enter a span and pass through it.
- **Only the exclusion is waived.** `Filter.passes(_:_:)` still applies step-free and width, so a walk out never takes a step-free user down a stepped edge.
- **Vertical links and connectors get no direction,** so they stay fully blocked and a report of one can return `keptRoute(.blockedByExclusions)`.
- **It's flagged.** `Route.usesExcludedEdges` is true on a walk out, so the caller can say "head back the way you came" rather than present an ordinary route.
- **The cost:** a user with no other way out who is beyond the blockage may be sent back through it, because the session can't know where they are. A stricter rule would trap them instead. They can pick a different location or cancel; reporting the same edge again is only recorded.

### 12.5 Relaxing a constraint

`relaxConstraint` searches with the named constraint dropped and commits the change only if a route is found, so a failed attempt never removes an accessibility rule. Naming a constraint that isn't set throws `constraintNotSet`; `.both` needs at least one set and drops whichever are. It never touches exclusions.

### 12.6 What NAV-3 must do

`isHeld(at:)` is passive and nothing fires when a hold ends, so these calls are level-based. The session doesn't see accuracy or fix age, so origin quality is the caller's duty.

- While the off-route condition holds, on each qualifying fix: call `reportOffRoute(now:)`, then `rerouteOffRoute` only if the state is `deviated`, since it throws from `tracking`.
- While `activeRouteBlocked`, call `rerouteBlockedRoute` on each qualifying fix instead.
- When the condition ends, call `reportBackOnRoute(now:)`.
- In `started`, a good fix beyond 30 m makes `gpsFix` throw `inaccurateFix`, and the automatic calls aren't valid yet, so call `rerouteFromHere` from the snapped position.
- Resolve origins with `resolve(reroutePoint:)`. If it returns no origin, pass nil to `rerouteOffRoute`.
- `session.receive` is the demo's thin part of this contract: it starts tracking, moves outdoor steps and feeds NAV-6. Off-route detection isn't built, so none of the calls above run automatically in the demo.
- Measure deviation from the snapped position, using fresh fixes with accuracy of 20 m or better and ignoring fixes inside a footprint. Measured from the raw fix, a user standing off the network would be rerouted every 10 s.

### 12.7 Testing

`NavigationSessionTests.swift` and `ReroutingTests.swift` use the same data as the rest of the suite (section 2). Most use `Support.reroutingGraph()`, which is `outdoorGraph()` plus edge references, a room directory and a footprint within 10 m of a path. The multi-floor fixture covers vertical links, and the real package covers span behaviour at scale.

```bash
swift test --filter "NavigationSessionTests|ReroutingTests"
```

### 12.8 Limitations and open items

- **"Passage blocked" still needs its caller.** `.edges(route.edgeIDs(of: session.currentInstruction))` is a valid report, with `session.currentStepOrigin` as its origin; the UI makes the call.
- **Exclusions stay in memory.** NAV-2 must save them and `spanTravel` by stable traced keys, not edge IDs.
- **Positioning flags are fixed at planning.** Location turned off mid-trip needs a way to change them, which arrives with NAV-3.
- **A pin route's end can shift.** Reroutes aim at the fixed `destinationPoint`, but excluding the edge under it re-snaps the route's end to the nearest usable edge, up to 20 m away, while GPS arrival still measures 15 m from `destinationPoint`. Manual "I've arrived" still works.
- **`buildingEndpoint()` isn't protected from a blocked door.** A route can still end at a door through its entrance link when that door's transition is excluded, but IOPE-1 doesn't use it.

---

## 13. Glossary

| Term | Meaning |
|---|---|
| Route | The immutable record of why a path exists and what it replaced; wraps `RoutePath` |
| Hold | A period, up to 60 s from the last failed attempt, when automatic reroutes are suppressed and the old route stays |
| Span | The excluded edges a user reported, usually a run of corridor pieces containing room doors |
| Span halves | The directions a request may still walk on excluded edges, as a last resort |
| Slot | A node's dense position (0…N−1, `node_id` order); temporary nodes get slots from N |
| Half-edge | One direction of an edge or of a split edge's part, with its standard cost |
| Component | The connected part of the public graph a slot belongs to, ignoring direction and constraints. Named apart from *part* |
| Part | One piece of an edge split by a temporary node, numbered from the `from_node` end |
| Overlay | One request's temporary nodes and parts, kept beside the immutable index |
| Filter | The trip's hard rules for one run: step-free, width, blocked edges |
| Cost profile | A per-search cost change that can only raise costs: penalties, excluded kinds, building scaling, surcharges |
| Label | Which search found a path: `standard`, `all-indoor`, `mostly-outdoor`, `exclude-stairs`, `penalty-k` |
| Step-off | The exception that lets a start on an excluded landing leave it by its transition |
| Oracle | `python -m a2b_convert oracle`: the independent all-pairs expected costs |
| `path_id` | SHA-256 of the manifest checksum and the half-edge list |

# IOPE-2 Route Search: Implementation Proposal

Seventh draft · Oct 29, 2026 · @James

## Summary

Route search (IOPE-2) is one A\* search over an index built once from the shared map graph. Every rule that decides *where* a route may go is an edge filter, and every rule that decides *how much* it costs is an integer edge cost. The search never knows about rooms, preferences or weather. It takes one or more start nodes, one or more goal nodes, the trip's hard constraints and a cost profile, and returns an ordered list of half-edges or a typed failure.

That split is the whole design. The baseline route, reroutes and every RANK-2 alternative are the same search with a different cost profile, so there is one algorithm to test. Hard rules (public space only, step-free, width, exclusions, one-way doors) are filters, so no cost setting can trade them away. Costs are whole milliseconds and ties break on a fixed order, so the same request on the same package always returns the same path.

The current package (Dow 2 and GGBL 1, 434 nodes, 440 edges) is enough to build and test the single-floor router. Vertical travel is tested on a converter-built multi-floor fixture, and outdoor legs on an in-memory graph, until more floors and CX-1 land.

## What the search reads

The search reads four tables from the package through the shared graph. Everything else (rooms, aliases, entrances) belongs to IOPE-1 and IOPE-3, which turn user input into node IDs before the search runs and turn the result into a route afterwards.

| Table | Columns the search uses | What they decide |
| --- | --- | --- |
| `nodes` | `node_id`, `x`, `y`, `level`, `floor_id`, `kind`, `ref_id` | Heuristic distance (`x`, `y`); stair and elevator direction (`level`); which floor a node is on (`floor_id`) |
| `floors` | `floor_id`, `building_id` | Which building a node is in, for the mostly-outdoor profile |
| `edges` | `edge_id`, `from_node`, `to_node`, `kind`, `transition_type`, `length_m`, `access`, `step_free`, `min_clear_width_m`, `exit_only`, `shape` | Cost (kind, transition type, length, levels); whether the edge is walkable (access, step-free, width, one-way); where a GPS point splits an edge (`shape`) |
| `vertical_landings` | `vlink_id`, `node_id` | Resolving a trip exclusion such as `DOW-ELEV-1` directly to its landing nodes (landing nodes also carry the link ID in `ref_id`, so either works) |

An edge belongs to a building only when both of its end nodes are in that building. The connector edge of a crossing joins two buildings, so it belongs to neither; outdoor edges and entrance links belong to none.

Four package properties the converter already guarantees make the search simpler. The index re-checks them at build time rather than trusting them:

- **Spurs and transitions are zero length, with both ends at the same point.** Fixed per-use costs (doors, stairwells, elevators) live only on transition edges, one per use, because traced lines are split wherever a point attaches and a cost on a corridor would be charged once per piece (proposal 4.8.1). The check is the part the data can show: every spur and transition has `length_m` 0 and both nodes at the same coordinates.
- **Transition and spur edges point from the corridor to the feature.** `from_node` is always the attach node. Walking from → to means entering a room, stairwell, elevator or connector, but **leaving the building** at an entrance, because the entrance node is the outside end of the door. Direction-dependent costs and `exit_only` read this orientation directly, and IOPE-4 needs the entrance case spelled out.
- **No edge is shorter than the straight line between its ends.** Spurs and transitions are zero length with both nodes at the same point; corridors are polylines at least as long as their chord. The check allows 1 mm, because the converter (Python) and the app (Swift) can compute the same straight line a few bits apart. The index then removes even that 1 mm (see Edge costs).
- **Every room node has exactly one edge, a spur.** A room is therefore a dead end, so a route can start or end at a room but never pass through one. No search-time rule is needed; the build-time check is the guarantee.

## Architecture

```mermaid
flowchart TB
    pkg["Map package<br/>a2b_map.sqlite, read-only"] --> store["Map Store loader (S6)<br/>checksum, one graph per launch"]
    store --> graph["Shared graph (immutable)<br/>every node and edge, private ones included"]
    graph --> index["Route index (IOPE-2)<br/>public half-edges, costs in ms, connected parts"]
    graph --> others["Positioning, floor drawing, nearestNodes"]
    resolve["IOPE-1 resolution<br/>start nodes, goal nodes, temporary nodes"] --> search
    constraints["Trip constraints<br/>step-free, width, exclusions"] --> search
    profile["Cost profile<br/>standard, targeted or penalty"] --> search
    index --> search["A* search<br/>filter, cost under profile, heap by (f, g, slot)"]
    search -->|goal reached| path["Path<br/>half-edges with direction, cost in ms"]
    search -->|nothing found| failure["Typed failure<br/>no_route, no_route_under_constraints,<br/>blocked_by_exclusions, private_access_only"]
    path --> iope3["IOPE-3 route record<br/>metrics at standard cost, legs, path_id"]
```

The shared graph is built once and holds everything, because positioning and floor drawing need private corridors too. Route search derives its own index from it. Each request supplies the three things that vary (endpoints, constraints, profile), and the search returns either a path for IOPE-3 or a typed failure. Baseline, reroute and every alternative go through the same search box.

## The route index

The Map Store opens the package read-only, checks its checksum and builds the shared graph once per app launch (the `graph` operation in proposal 4.6, owned by S6). The shared graph keeps every node and edge. Route search then builds its own **route index** from that graph, once, and only reads it afterwards.

The code is split the same way, in one Swift package at `app/RouteFinder/`:

| Target | What it holds | Depends on |
| --- | --- | --- |
| `MapStore` | The loader: opens the package with the system SQLite (`import SQLite3`), refuses a package with `schema_version` above 1 (proposal 4.6.1), recomputes `checksum_v1` and refuses a mismatch, and returns the shared graph (S6). The checksum is a Swift port of `tools/convert/a2b_convert/checksum.py`: the same typed big-endian encoding, table order and primary-key row order, tested against the published `b81180dc…` vector | Apple system frameworks only (CryptoKit for the checksum) |
| `RouteFinder` | The index, costs, search, profiles and `path_id`; arrays in, paths out, no SQLite, no UI | `MapStore`, for the shared graph's record types (`MapGraph`, `Node`, `Edge`, `Floor`, `Landing`) and its hex encoder; otherwise Apple system frameworks only (CryptoKit for SHA-256) |
| `RouteFinderTests` | All tests; opens real packages through `MapStore` | `MapStore`, `RouteFinder` |

`Package.swift` uses tools version 6.2 and platforms iOS 26 and macOS 26 (`swift test` runs on macOS). With no third-party dependencies, the search's binary heap is hand-written rather than taken from swift-collections.

`RouteFinder` depends on `MapStore` so that both read the shared graph through one set of record types. Duplicating them in `RouteFinder` would need a conversion layer between two identical shapes. The dependency stops at the types: `RouteFinder` never calls the loader or touches SQLite, and tests and the outdoor fixture build a `MapGraph` directly from arrays.

The loader stays single (S6 uses `MapStore`). Development and tests run on macOS: `swift test` needs no simulator, and the app only ever ships on iOS. Keeping `RouteFinder` free of SQLite and UI frameworks is still worth it as separation, even without a Linux build.

### The shared graph and the public API

S6 adopts this shape rather than negotiating it later. The shared graph is four arrays of plain records with **every** column of their package tables (proposal 4.4.1), plus the manifest checksum. Every column is simpler than a chosen subset, and S6, IOPE-3 and IOPE-4 need the ones route search ignores (`covered`, `name`, `shape`, the bearings, the landing's `level`):

| Record | From table | Fields route search uses |
| --- | --- | --- |
| Node | `nodes` | `node_id`, `kind`, `floor_id` (empty outdoors), `level` (empty outdoors), `x`, `y`, `ref_id` |
| Edge | `edges` | `edge_id`, `from_node`, `to_node`, `kind`, `transition_type`, `length_m`, `access`, `step_free`, `min_clear_width_m`, `exit_only`, `shape` |
| Floor | `floors` | `floor_id`, `building_id` |
| Landing | `vertical_landings` | `vlink_id`, `node_id`, `level` |

`RouteFinder`'s public API is the `RouteSearch` struct (built once from the shared graph), six value types, the `SearchLabel` enum, a building helper, and the four operations in Results below. The struct is not called `RouteFinder`, and the path type is `RoutePath`, not `Path`: SwiftUI has its own `Path`, and a type sharing the module's name would make `RouteFinder.RoutePath` unreachable in a view file that imports both.

| Type | Fields |
| --- | --- |
| `Endpoint` | A start set and a goal set of node IDs (equal except for a building, whose goal set leaves out exit-only entrances), or a temporary point (x, y); its building: the building it was built for if given, otherwise the building of its node's floor, otherwise none (mostly-outdoor reads it, and a reroute derives it afresh from the new origin); whether it is a private room (set by IOPE-1, because the search reads no room table). `RouteFinder`'s `buildingEndpoint(building_id)` builds a building's endpoint (see Starts and goals) |
| `Constraints` | `step_free`, `min_width_m` (optional), excluded edge IDs, excluded vertical-link IDs, all as sorted arrays |
| `AlternativeRequest` | Which targeted searches to run (any of all-indoor, mostly-outdoor, exclude-stairs) and how many penalty rounds (0 to 3). Its initializer returns nothing for any other count, so an invalid request cannot be built and needs no runtime error |
| `RoutePath` | Ordered half-edges (edge ID, part number, direction), the node IDs they pass (negative for temporary nodes), total cost in ms, a list of labels (`standard`, `all-indoor`, …, `penalty-k`; more than one when a repeat was folded in), `path_id` |
| `Alternatives` | The new `RoutePath`s in search order, plus the labels the baseline also earned |
| `Outcome` | A `RoutePath`; `destination_reached`; or one of the failures in the outcome table, with the named constraints for `no_route_under_constraints` |

The index is a set of flat arrays indexed by a dense position, or *slot* (0 to N−1, in `node_id` order), not dictionaries keyed by `node_id`. Package IDs are kept alongside for output, and the search's working state is a few plain arrays sized to the node count.

- **Nodes:** position, level in whole half-levels (`Int(exactly: level × 2)`; any level that is not whole or half refuses the map, as the schema and R2 already require), building, kind and `ref_id`.
- **Edges:** one entry per package edge with its static facts (kind, transition type, length in whole millimetres, step-free, width, building).
- **Neighbour lists:** each edge appears twice, once per direction, as a *half-edge* (the node it leads to, its edge, and whether it is walked forwards or backwards). Half-edges are grouped by their starting node and sorted by `edge_id`, so every search expands neighbours in the same order.
- **Standard cost per half-edge:** worked out once from the cost table (next section) and stored on the half-edge, so the baseline search does no arithmetic per step beyond an add.
- **Connected parts:** every node is labelled with the connected part of the public graph it belongs to, ignoring constraints and exclusions. One pass at build time; it answers most failures without searching.

Two kinds of half-edge are left out of the index because no profile or constraint can make them walkable: the backwards half of an `exit_only` transition, and both halves of any edge whose `access` is not `public`. On today's package that is 431 public edges, so 862 half-edges.

Index building fails loudly, rather than routing on a bad map, if any of the four properties above is broken or a reference dangles. Today's map is tiny. After CX-A2 imports every North Campus path, the MVP graph may reach tens of thousands of nodes, and the 50 ms reroute target must be rechecked then.

### Determinism across launches

Swift seeds its hashing differently in every process, so iterating a `Set` or `Dictionary` can give a different order on each launch. Nothing that affects a path may depend on that order: start, goal and exclusion sets become sorted arrays where they enter the API, and neighbour lists are arrays sorted by `edge_id`. A committed golden file, `app/RouteFinder/Tests/golden_path_ids.txt`, holds one line per request, `name,path_id`; the requests themselves are defined by name in the test code and run on the multi-floor fixture. The file is checked by `swift test` in a fresh process on every run, locally and in CI. It uses the fixture, not the real package, because `path_id` includes the manifest checksum and every tracing edit would otherwise break it. That catches any order leak that a single-process test cannot, without a simulator.

### Temporary nodes

A GPS fix, a dropped pin or a GPS reroute starts from a point on an edge, not a node (proposal 4.8.15). The index stays immutable; each request adds a small **overlay** beside it:

1. The session converts the fix's latitude and longitude to map x and y (proposal 4.8.15) and passes the point. The Route Finder snaps it onto the nearest **outdoor** edge (outdoor and entrance-link kinds) that passes the trip's constraints and is not excluded, nearest by perpendicular distance to the edge's `shape` in millimetres, ties to the lowest `edge_id`, so a fix never lands on steps a step-free user cannot use or a path they reported blocked. The snap happens once per request, and every failure-diagnosis run reuses it. If no outdoor edge passes, it snaps again ignoring constraints and exclusions, so the diagnosis can name the cause (`no_route_under_constraints` or `blocked_by_exclusions`) instead of hiding it. If the snapped point is within 1 cm of an existing node, use that node and add nothing. If there is no outdoor edge at all (today's package has none), the answer is `unresolved_endpoint`.
2. Otherwise add one temporary node and split its edge into parts, each a temporary half-edge pair. Parts are numbered 1, 2, … from the `from_node` end. Each part keeps the edge's attributes and `edge_id`, plus its part number. While its parts exist, the whole edge's half-edges are hidden for that request, so a path crosses a split edge only through its parts and the same walk always has one `path_id`. The temporary node takes its edge's connected part. Temporary nodes get negative IDs (−1, −2, … in creation order, proposal 4.8.15), which appear in a `Path`'s node list, and slots after N in the same order. The heap's tie-break uses slots, which for map nodes is the same as node-ID order.
3. If the start and the goal snap onto the same edge, it splits into three parts, and the middle part (part 2) is the direct link between the two temporary nodes, walkable both ways, so the route does not walk to a node and back. It is an ordinary part, so its `path_id` line is `edge_id 2 f|b`. If the two temporary points are within 1 cm of each other, the answer is `same_place`. This 1 cm rule is for temporary points only; two map nodes at the same spot, such as the two rooms on attach node 226, still get their zero-cost route.
4. Each part's length is measured along the edge's `shape` between its two ends, in millimetres by the pinned rule, and the last part takes the stored length minus the others. Rule 3 of the rounding rules then applies to each part: no part is shorter than its straight line, rounded up. So the heuristic stays consistent on parts too. The parts can add up to a few millimetres, and cost a few ms, more than the whole edge, which is harmless.
5. Exclusions and penalties on an `edge_id` apply to both of its parts.

The search reads the overlay first and the index second, skipping the hidden edges, so nothing else changes.

## Edge costs

Every half-edge has a cost in whole **milliseconds**, from the table in proposal 4.8.1. Whole numbers matter: a sum of integers never depends on the order it was added up, so the same path always costs the same, and two paths with the same cost really are tied.

| Half-edge | Cost | Depends on direction? |
| --- | --- | --- |
| Corridor, lobby, connector, ramp | length ÷ 1.3 m/s | No |
| Outdoor, entrance link | length ÷ 1.4 m/s | No |
| Spur | 0 | No |
| Transition at a connector | 2.5 s (5 s per crossing, one each side) | No |
| Transition at an entrance | 10 s | No |
| Transition into a stairwell | 5 s entering the landing, 0 leaving | Yes: from → to is entering |
| Transition into an elevator | 40 s entering the landing, 0 leaving | Yes: from → to is entering |
| Transition, ramp | 0 | No |
| Stair | 7.5 s per half-level up, 5.5 s per half-level down, plus length ÷ 1.3 m/s | Yes: up or down from the two nodes' levels |
| Elevator | 2.5 s per half-level, plus length ÷ 1.3 m/s | No (level difference only) |

All arithmetic is integer, with one pinned rounding rule shared by the app and the Python oracle:

1. **Metres to millimetres:** `floor(v × 1000 + 0.5)`, for every length and for every node's x and y. Python's `round()` and Swift's `.rounded()` treat halves differently, so neither is used.
2. **Straight lines in whole millimetres:** from the millimetre coordinates, the squared distance is an exact integer. Its integer square root is rounded **up** for the stored-length floor below and **down** for the heuristic. No floating-point distance is ever used, so Swift and Python agree to the millimetre.
3. **No edge shorter than its straight line:** the stored length is the larger of the millimetre length and the rounded-up straight line between its end nodes. This absorbs the 1 mm tolerance, so outdoor edges (which cost exactly the heuristic's speed) can never undercut the estimate. On today's package it raises 115 of the 440 edges by 1 mm: mostly straight pieces, where rounding the end coordinates to whole millimetres can put them a fraction further apart than the rounded length.
4. **Walking time:** millimetres × 1000 ÷ the speed in mm/s, **rounded up**.

A stair or elevator edge's length is the horizontal distance between its landings, so hand-worked expected costs must include it. The same function produces the times IOPE-3 shows the user, so the number on screen is the number the search minimised.

Milliseconds rather than deciseconds is deliberate. Corridors are cut at every attach node (257 pieces, about 4.24 m each on today's map), and each piece rounds up separately. In deciseconds that adds about 0.05 s per piece, which would make routes prefer corridors with fewer rooms along them, a tracing artefact. In milliseconds the bias is negligible.

A `length_mm` integer column written by the converter would remove the rounding rule from the app entirely. It is a schema change, so it waits for schema version 2, together with dropping `entrance_class`.

### Cost profiles

A cost profile changes costs or restricts eligible edges for one search without touching the index. The baseline uses `standard`. The Route Finder builds every other profile itself from RANK-2's `AlternativeRequest`; callers never pass raw profiles. A profile can do only six things. It never lowers an edge cost:

1. **Penalise named edges** by a factor of 1.5, 2.25 or 3.375 (penalty rounds).
2. **Exclude edge kinds**, limited to `outdoor`, entrance link and `stair`. Excluding spurs or transitions would silently make every room unreachable, so the contract refuses it.
3. **Exclude uncovered outdoor exposure** for all-indoor searches. Covered outdoor and entrance-link edges remain eligible because they contribute zero outdoor time.
4. **Scale indoor kinds outside a set of buildings**: corridor, lobby, ramp, stair and elevator edges belonging to no endpoint building cost 4 times as much.
5. **Restrict building-owned edges** to the origin and destination buildings for mostly-outdoor searches. Outdoor and connector edges without one building owner remain eligible.
6. **Add a fixed surcharge to a transition type** ("every connector transition costs 60 s more").

Because profiles only raise costs, the heuristic stays a lower bound under every profile, and A\* stays exact. An edge carries at most two factors, its penalty and its building scaling, both whole thousandths. The cost of a step is `ceil(standard cost × penalty × scaling ÷ 1,000,000)`, rounded up once, plus any surcharge. The largest product (3375 × 4000 × an edge cost in milliseconds) stays far inside a 64-bit integer.

Metrics are always recomputed with `standard` costs (RANK-2 step 5), so a penalised route never reports a penalised time.

## The search

The search is textbook A\* with three campus-specific rules on top: several starts and goals, hard constraints as filters, and a fixed tie-break. Its input and output are deliberately small:

- **In:** one or more start nodes, one or more goal nodes, the trip's constraints, a cost profile.
- **Out:** the ordered half-edges of the cheapest path and its total cost, or a failure.

### The loop

```
search(starts, goals, constraints, profile):
    for s in starts: best[s] = 0; push (h(s), 0, slot(s))
    while the queue is not empty:
        (f, g, u) = pop smallest
        if g > best[u]: continue                 # stale entry
        if u is in goals: return path back from u
        for each half-edge e leaving u (overlay, then index), in edge_id order:
            if not allowed(e, constraints, profile): continue
            g2 = g + cost(e, profile)
            if g2 < best[e.to]:
                best[e.to] = g2; came_from[e.to] = e
                push (g2 + h(e.to), g2, slot(e.to))
    return nothing found
```

The queue is a binary heap ordered by (estimated total, cost so far, slot), all whole numbers, as proposal 4.8.2 fixes. A node's record is only replaced by a *strictly* cheaper one, so among equal-cost paths the first found wins, and "first" is fixed by the heap order and the sorted neighbour lists. That is what makes the same request always return the same path.

### The heuristic

The estimate for a node is the straight-line distance to the nearest goal, in whole millimetres (the integer square root rounded down, rule 2 above), divided by 1.4 m/s (the fastest speed in the table), in milliseconds **rounded down**. Two facts guarantee it: every stored length is at least its straight line, and no speed in the table is faster than 1.4 m/s. Costs round up and the estimate rounds down, so for every edge the estimate drops by no more than the edge costs. That makes the heuristic *consistent*, not just a lower bound, and no profile lowers a cost. So A\* returns the cheapest path and never has to reopen a node.

There is no level term. Floor levels can be fractional, so a per-level estimate could overshoot; stairs and elevators are already paid for in their edge costs. Floors are aligned to one coordinate system by VCN-2, so straight-line distance between floors is meaningful.

### Starts and goals

The search takes sets of nodes, not single nodes:

| Endpoint | As a start | As a goal |
| --- | --- | --- |
| Room | Its node (a suite member uses its parent's node) | Its node |
| Entrance, map point or position | Its node | Its node |
| GPS fix or dropped pin | Its temporary node | Its temporary node |
| Mapped building named without a room | Every entrance and every connector end on that building's side, each at cost 0 | The same set, minus exit-only entrances (a user cannot open them from outside); the route ends at whichever is cheapest to reach |
| Unmapped building (CX-A2) | Its `destination_node_id` | Its `destination_node_id` |
| "I came in a different door" reroute | The inside (attach) node of that entrance, so the door's 10 s is not charged again | Unchanged |

`RouteFinder` provides `buildingEndpoint(building_id)`, which builds a building's start and goal sets from its entrance and connector nodes (a node's floor gives its building), so building endpoints can be built and tested inside route search; IOPE-1 calls it. Three cases are settled before any search runs:

- **The origin is already inside the destination building** (the origin node's floor belongs to it): `same_place` ("You're already in GGBL").
- **A building has no entrances and no connectors** in the package: `unresolved_endpoint` ("No way into this building is mapped yet"). Today Dow has no traced entrance, but its connector to GGBL gives it one goal, so "Dow" resolves.
- **The start or a goal is not in the graph:** `unresolved_endpoint`, a bug or a stale package.

Entrance nodes carry their building's floor even though they are the outside end of the door. That is intended: a building origin means "at the building's doors", so it starts outside and pays no door cost to leave, and an entrance origin with its own building as the destination is `same_place`.

Including connector ends is what keeps a connected building from becoming a trip outside. "Dow → GGBL" ends as the user crosses into GGBL, instead of walking them to a GGBL exterior door. With a building as the origin too, that trip can be a single doorway edge with no corridor at all, and IOPE-4 must still produce a sensible step from it.

### What `allowed` checks

These are filters, not costs, so no profile can trade them away (proposal 4.8.1, "Hard constraints come before costs"):

| Rule | Check | Source |
| --- | --- | --- |
| Public space only | Left out of the index | IOPE-2 step 4 |
| One-way doors | Backwards half of `exit_only` left out of the index | Package `exit_only` |
| Step-free | Skip `step_free = false` | Constraints, IOPE-A1 |
| Minimum width | Skip edges measured narrower than `min_width_m`; unmeasured edges pass and are flagged later (proposal 4.8.1) | Constraints |
| Trip exclusions | Skip excluded edges (both parts, for a split edge), and any edge touching a landing of an excluded vertical link. **One exception:** a transition edge whose `to_node` (the landing) is a start node stays walkable, even when its edge ID or vertical link is excluded, so a user standing on an excluded landing can step off it into the corridor. A start at the corridor end gains nothing, so the search never walks into an excluded landing. The stair or elevator edges at that landing stay excluded | Constraints, IOPE-A2 |
| Excluded kinds | Skip kinds the profile removes | Cost profile |

The edges' `entry` column (`open` or `card_access`) is deliberately not checked: card-access doors are routable under the MCard assumption (proposal 4.4.1), and the package writes `open` until entry is traced (D11).

Exclusions arrive as edge IDs and vertical-link IDs only. The session (IOPE-A2) expands what the user reported first: a connector into its three edges, and a "passage blocked" hallway into its pieces.

### Failures, and naming what to relax

The connected parts labelled at index build answer most failures without any search:

1. **Different parts.** If no start shares a part with any goal, no route exists even ignoring constraints and exclusions. The answer is `private_access_only` if IOPE-1 marked an endpoint as a private room ("This room is only reachable through staff-only space"; GGBL-1171, 1181, 1185, 1201, 1209 and 1210 today, 6 nodes or 10 room IDs with suite members), otherwise `no_route`. This also covers a start on a private corridor node or private room node handed over by the Locator.
2. **Same part, no constraints and no exclusions active.** Then a one-way door is the cause, and the answer is `no_route`. The part check ignores direction, so it cannot see this case. The converter's R18 rule only requires that every public point can be *reached*, not left: a start at an exit-only entrance, with no outdoor network beyond it, is in the same part as everything but can go nowhere.
3. **Same part, constraints active.** Re-run with step-free and width both dropped, keeping exclusions. If that succeeds, re-run with each dropped on its own. The answer is `no_route_under_constraints`, listing every single constraint whose removal alone finds a route, or both together if neither works alone. The UI offers each listed option, so there is no arbitrary choice (at most 3 extra runs). If the run with both dropped fails and there are no exclusions, a one-way door is the cause: `no_route`.
4. **Exclusions active, and nothing above found a route.** Run once more with exclusions off (and step-free and width dropped). If that finds a route, the user's own exclusions are the cause: `blocked_by_exclusions` ("The passages you reported blocked leave no way through"). If it also fails, a one-way door is the cause: `no_route`. This includes the case where only dropping exclusions and constraints together finds a route: relaxing a constraint alone would not help, so there is nothing to offer, and the reported blockages are the cause the user needs to hear. That route is used only for the diagnosis, never offered. No route through an exclusion is ever offered; exclusions are physical facts, and proposal 4.9.4 forbids offering them back silently.

Failed searches are the expensive case, because a failing search explores everything it can reach. The part check makes the common failures free; only constraint and exclusion failures pay for extra runs (at most 4), and they count against the 50 ms reroute target on a large map.

These extra runs apply to the baseline and reroutes only. A cost profile that finds nothing (for example all-indoor when there is no indoor way) is reported to RANK-2 as "no alternative for this profile", never as a constraint failure.

## The cost interface for alternatives

RANK-2 never runs its own search; it asks the Route Finder for alternatives through `alternativeRoutes` (proposal 4.6). IOPE-2 step 6 is building that seam: an alternative is just the same search with a different profile.

The request is **symbolic**. RANK-2 passes an `AlternativeRequest` (which targeted searches, how many penalty rounds), together with the endpoints, the constraints and the baseline `RoutePath`. The Route Finder builds every profile itself, because a penalty round's penalties depend on results produced inside the same call. A requested search whose label appears on no returned path and not among the baseline's extra labels found nothing; `Alternatives` needs no separate field for that. It returns the new `Path`s, each with its label, plus the extra labels the baseline earned (for example `all-indoor`, when that search found the baseline). The baseline's own record never changes; RANK-2 attaches those labels to its option. The 4.6.2 `alternativeRoutes` operation then passes each new path through IOPE-3 and hands RANK-2 Routes (role `alternative`), so the search layer itself needs no route store.

The searches run one after another in a fixed order, and only a fixed number of them, so a phone and CI always produce the same alternatives:

| Order | RANK-2 request | Profile | What it changes |
| --- | --- | --- | --- |
| 1 | All-indoor | `all-indoor` | Excludes uncovered outdoor exposure, while allowing covered outdoor and entrance-link edges. This lets the search find a zero-outdoor-time route from a GPS fix or dropped pin when the covered network permits it. |
| 2 | Exclude stairs | `exclude-stairs` | Excludes the `stair` kind (only when the preference asks for fewer floor changes) |
| 3 | Mostly-outdoor | `mostly-outdoor` | Restricts building-owned edges to the origin and destination buildings, while outdoor and unowned connector edges remain eligible; indoor kinds outside the endpoint buildings cost 4×, and each connector crossing costs 60 s more (120 s per crossing) |
| 4–6 | Penalty round *k* (up to 3) | `penalty-k` | Each earlier route among the baseline and the kept penalty-round results that used an edge multiplies its cost by 1.5 |

The connector surcharge makes walking outside between connected buildings competitive. The mostly-outdoor building restriction also guarantees that a returned path does not enter a third mapped building.

The contract stays narrow on purpose. A caller can only choose from the searches above; it cannot add edges, lower costs, exclude other kinds or switch off a constraint. So every alternative is valid under the same rules as the baseline, and the Route Finder can promise that without inspecting what RANK-2 asked for. The trip's constraints ride along unchanged, which is how step-free applies to every alternative.

Four rules from the RANK-2 agreement live here rather than in ranking:

- **Drop exact repeats, but keep the label.** A result with the same `path_id` as the baseline or an earlier result is dropped, and its label is added to the labels of the path it repeats. If all-indoor finds the baseline, `all-indoor` comes back in the baseline's extra labels, so RANK-2 can still show an all-indoor option.
- **"Kept" means after dropping exact repeats.** RANK-2's own slowness and overlap filter runs later and does not feed back into penalties.
- **Stop penalty rounds at the first repeat.** A repeat adds no penalty, so the next round would run with the same profile and return the same path again.
- **Budget by count, not time.** At most 6 searches, in the order above. The 1.5 s ranking timeout stays as a fault fallback (baseline only), not as a way to cut the list short.

Whether alternatives are requested at all (a preference, or the weather trigger) is decided by Ranking before this call; the Route Finder neither knows nor cares why.

## Results, failures and the hand-off to IOPE-3

The search returns a *path*, not a Route. A path is the ordered half-edges (each an `edge_id`, part number if split, and the direction it was walked), the node list they imply, the total cost, the label and its `path_id`. IOPE-3 turns that into the immutable Route record: it recomputes metrics with standard costs, splits legs by floor and mode, stores the `path_id` and assigns the `route_id`. Keeping the record out of the search keeps the search a pure function of the index and its inputs.

`path_id` is computed in `RouteFinder`, because repeat-dropping needs it inside `alternativeRoutes`; IOPE-3 stores it on the Route. It is the SHA-256, as 64 lower-case hex characters, of this UTF-8 text, every line ending in `\n`:

```
<manifest checksum>
T <x dm> <y dm>          # only if the path starts at a temporary node
<edge_id> <part> f|b     # one line per half-edge walked; part 0 for a whole edge;
                         # f/b is relative to the original edge's from_node → to_node, parts included
T <x dm> <y dm>          # only if the path ends at a temporary node
```

Temporary coordinates are the snapped point's, not the raw fix's, in whole decimetres, `floor(v × 10 + 0.5)`, the same pinned rule as millimetres. A restored session rebuilds the node from these rounded coordinates (proposal 4.8.15). The rounding moves the point by at most 7 cm, so near a junction the rebuilt node can snap onto a different edge, and a reroute after a restore can differ from the original route. The manifest checksum identifies the map's content, unlike `package_version`, which changes with every build even when the map does not.

It fingerprints the **half-edge list**, not the node list. The converter keeps two different hallways joining the same pair of junctions as separate edges, so two genuinely different paths can share a node list, and fingerprinting nodes would make RANK-2 drop a real alternative.

The walking direction travels with each edge, because three later steps depend on it: stair up vs down in metrics, entering vs leaving for building entry and exit steps (forward is leaving at an entrance), and bearings for turn instructions (IOPE-4 reverses an edge's stored bearings by 180° when it is walked backwards).

IOPE-3 must also merge consecutive edges of the same vertical link into one ride. An elevator joins every pair of floors it serves, so a route could ride 1 → 3 → 5 rather than 1 → 5. Each edge rounds up separately, so splitting the ride costs at least as much and the search normally prefers the direct edge, but where the costs tie either can be returned. Unmerged, `elevator_rides` would count 2. `RouteMetrics.elevators` and the instruction steps both merge them.

| Outcome | When | What the caller does |
| --- | --- | --- |
| Path | A goal was reached | IOPE-3 builds the Route |
| `same_place` | A start is a goal, two temporary points are within 1 cm, or the origin is inside the destination building | UI says you are already there |
| `private_access_only` | Start and goal are in different parts, and IOPE-1 marked an endpoint as a private room | UI says the room is only reachable through staff-only space |
| `no_route` | Start and goal are in different parts otherwise, or the search fails with no constraints or exclusions active (a one-way door) | UI says the two places are not connected on the map |
| `no_route_under_constraints` | Dropping step-free, width or both finds a route; lists each option that works | UI offers each listed option; never relaxed silently |
| `blocked_by_exclusions` | Exclusions are active and only they block every route | UI says the reported blockages leave no way through |
| `destination_reached` | `reroute` only: the new origin is within 5 m of a goal on the same floor | Routing proximity alone does not complete a trip: outdoor arrival requires NAV-6's GPS rule or manual confirmation; indoor arrival requires manual confirmation or the future LOC-A2 signal in automatic mode (proposal 4.8.14) |
| `unresolved_endpoint` | An endpoint is not in the graph, or a building has no way in | Raised before the search runs |

These are the search-layer operations behind the Route Finder operations of the same names in proposal 4.6.2. Each 4.6.2 operation calls one of them and passes the resulting `RoutePath`s through IOPE-3, so callers outside the Route Finder only ever see Routes. They are thin wrappers over the one search:

| Operation | Inputs | Output |
| --- | --- | --- |
| `baselineRoute` | Origin `Endpoint`, destination `Endpoint`, `Constraints` | `Outcome` |
| `reroute` | New origin `Endpoint`, the session's destination `Endpoint`, current `Constraints`, the labels of the option the user picked | `Outcome` (which includes `destination_reached`) |
| `alternativeRoutes` | Origin and destination `Endpoint`s, `Constraints`, the baseline `RoutePath`, an `AlternativeRequest` | `Alternatives` |
| `walkingLeg` | Two node IDs, `Constraints` | `Outcome` |

- **`baselineRoute`** calls the search with `standard`.
- **`reroute`** first checks `destination_reached`. Every `same_place` case returns `destination_reached` here, including an origin already inside the destination building, so `reroute` never returns `same_place`. This reports routing proximity; NAV-6 still validates arrival. Otherwise the destination is reached when a Dijkstra from the origin over public edges, under the same constraints and exclusions as the route, bounded by 5 m of walked length (not cost), that expands only nodes on the origin's floor (the same `floor_id`, or no floor for an outdoor origin), reaches a goal node. A goal node counts on any floor: a building's entrance nodes carry its floor while standing outside, and its connector ends sit on its side of the crossing. Comparing floors rather than blocking stair and elevator edges also stops ramps to a mezzanine and zero-length connector crossings into another building. It keeps proposal 4.6.2's "on the destination's floor" true, and it works for building and GPS destinations, which have no single floor. Otherwise it searches with the profile of the option the **user picked**: all-indoor, mostly-outdoor or exclude-stairs if they picked that (when the option carries several of these labels, the first in search order wins), including a baseline labelled all-indoor by the repeat rule; `standard` otherwise. Mostly-outdoor recomputes its origin building from the new origin. If the targeted profile finds nothing (a Stay Indoors user who has walked outside), the reroute falls back to `standard`.
- **`walkingLeg`** (Stretch Goal 1) calls the search between two nodes.
- **`alternativeRoutes`** calls it once per requested profile.

## Testing

IOPE-2's acceptance criterion says "every route between any two public points". So the checks run over every pair of **public nodes**, meaning nodes with at least one public edge: rooms, entrances, connector ends, attach nodes and junctions (and temporary nodes once GPS endpoints exist), not just room pairs. Junctions 240–242 touch only private edges, so they are not public nodes; the oracle CSV uses the same definition.

| Acceptance clause | Check |
| --- | --- |
| Costs the same as an independent reference search | For every pair, the cost (or the absence of a route) equals an independent oracle (below) |
| Uses only public space | Every edge on every path has `access = public` in the package's `edges` table (not the index, which has no private edges to find) |
| Never passes through a room | Room nodes appear only first or last; guaranteed by the one-spur check at index build |
| Repeats the same path | Running every pair twice, the second time in reverse iteration order, gives identical `path_id`s; the golden file checks the same across launches |

"Reverse iteration order" means running the same pairs in a different sequence. It does not mean comparing A → B with B → A, which can legitimately differ: stairs and stairwell doors cost different amounts each way, and one-way doors can make A → B possible and B → A not.

**An independent oracle.** A reference search that shares the Swift cost table would pass a cost-table bug. So the converter gets an `oracle` subcommand (`python -m a2b_convert oracle <package> <out.csv>`) that writes the expected all-pairs costs (one Dijkstra per origin) as `expected_costs.csv`: header `from_node,to_node,cost_ms`, one row per ordered pair of different public nodes (no row where start equals goal), sorted by `from_node` then `to_node`, with `cost_ms` empty when there is no route. It applies the public-only filter and `exit_only` itself, uses its own integer cost function written from proposal 4.8.1 with the pinned rounding rule, and expects one-way pairs. The Swift suite checks against it, the same pattern as `checksum_v1`.

**How the tests find their data.** `build/` is never committed, so the Swift tests read four paths from environment variables: `A2B_PACKAGE` (the real package), `A2B_FIXTURE` (the multi-floor fixture), and `A2B_EXPECTED_PACKAGE` and `A2B_EXPECTED_FIXTURE` (the oracle's CSV for each). Locally `A2B_PACKAGE` points at `build/a2b_map.sqlite` after a converter build, and `A2B_FIXTURE` at `<dir>/build/a2b_map.sqlite`, where the converter writes the fixture's package. In CI, a **new** workflow, `.github/workflows/route.yml`, runs on a macOS runner for pull requests to `master` that touch `app/RouteFinder/**`, `map/**` or `tools/convert/**` (macOS runners bill at 10× on private repos, so not on every push). It sets up the conda environment, builds the package, writes the fixture with a new `make_fixtures.py` command (`cd tools/convert && PYTHONPATH=.:tests python -m fixtures.make_fixtures multi_floor <dir>`, added in build step 8; with no arguments it still writes the checksum test file, as today), runs the oracle on both, then runs `swift test -c release -Xswiftc -enable-testing`. The `oracle` subcommand needs the converter's command line reworked into subcommands, since today it accepts only `validate` and `build` with `--root`. Between pull requests, the same command runs locally on a Mac before every push. Tests run optimized because the all-pairs check makes about 374,000 searches on today's package: a debug build takes about 6 minutes, release about 15 seconds, and `-enable-testing` keeps `@testable import` working. A test whose file is missing fails rather than skipping, so CI can never pass without data. Constraints are checked independently too: the oracle takes `--step-free`, `--min-width M`, `--exclude-edge ID` and `--exclude-vlink ID`, applies them with its own filter (including the step-off exception for a start on an excluded landing), and CI writes one CSV per combination of step-free on or off, a 0.9 m width limit (which the fixture's narrow doorway fails) on or off, and the fixture's elevator excluded or not, as IOPE-A1 requires, into the directory `A2B_EXPECTED_CONSTRAINED` as `constrained_<0|1>_<none|0.9>_<none|DOW-ELEV-1>.csv`. A Swift Dijkstra, also one run per origin, checks the same pairs against A\*, which isolates the search from the filter.

**Fixtures.**

- **Multi-floor:** a new named world in the converter's `make_fixtures.py`, built by the converter, so it is a real package with a valid checksum, and the converter's own rules (R18 connectivity) check it first. Its coordinates and hand-worked cost table are written alongside it in build step 8, next to the code that builds it. It needs two buildings, five floor levels joined by a stair and an elevator, a private corridor that would otherwise be a shortcut, a stairwell door marked `exit_only`, an exit-only entrance, a stepped corridor, a narrow measured doorway (a short hallway piece, since only hallways carry `min_clear_width_m`), and two parallel hallways between the same junctions. Expected costs are worked out by hand, including the stair and elevator horizontal lengths and the 4-floor crossover.
- **Outdoor:** the converter cannot produce outdoor edges until CX-1, so this one is built directly as arrays in the test, which `RouteFinder` accepts. It has an entrance on each building, a short outdoor path with one covered segment, and a connector between the buildings for the mostly-outdoor surcharge.

**Unit tests and specific cases**, each with its expected result:

| Case | Expected |
| --- | --- |
| Each cost-table row, both directions | The hand-worked cost in ms |
| Profile arithmetic (factor product, exclusions, building scaling, surcharges) | One round-up; an excluded spur or transition is refused |
| The two rooms on attach node 226 | A path of cost 0 (spur, spur) |
| Suite member to its parent | `same_place` |
| Building with no way in | `unresolved_endpoint` |
| Building destination with an exit-only entrance | That entrance is never the goal reached |
| Start on an excluded landing | A path that steps off it |
| Start and goal on the same split edge, and a snap within 1 cm of a node | The direct half-edge; the existing node |
| A private room cut off from public space | `private_access_only`, without a search |
| Step-free and width both on, only dropping both helps | `no_route_under_constraints` naming both |
| A route blocked only by exclusions | `blocked_by_exclusions` |
| A route found only when exclusions and step-free are both dropped | `blocked_by_exclusions` |
| Destination near a ramp to a mezzanine, or across a connector, within 5 m | No `destination_reached`; a normal route |
| GPS start on an edge that fails step-free, with a passing edge farther away | Snaps to the passing edge; the whole split edge never appears in the path |
| Start at an exit-only entrance, no constraints or exclusions | `no_route` |
| Start on an excluded elevator landing | Steps off into the corridor; never rides the excluded elevator |
| Dropping step-free alone and width alone both work | Both listed as options |
| Two parallel hallways | Two distinct `path_id`s, both kept as alternatives when both qualify |
| A penalty round that repeats | No further penalty rounds run |
| Reroute on an all-indoor route from outdoors | Falls back to `standard` |
| Reroute from the destination room's attach node, and from the room node itself | `destination_reached` in both cases, never `same_place` |

## Build order

Nothing blocks starting today. Prerequisites: a Mac with Xcode 26 (Swift 6.2 or later), and the conda environment `a2b` from `tools/convert/environment.yml` (for building the package and running the oracle). The order gets a correct single-floor router running against the real package first, then adds what the real map cannot test yet.

1. **Package layout and loader:** the `app/RouteFinder/` package with `MapStore`, loading the shared graph in the shape above with the Swift checksum port, and the new `route.yml` workflow. Then the **route index** with its build-time checks and connected parts.
2. **Cost table** in integer milliseconds and its per-row unit tests.
3. **A\* with one start and one goal**, the Python oracle and the all-pairs checks on Dow 2 and GGBL 1. This is the first point where IOPE-2's acceptance criterion can pass.
4. **Constraints and failures:** step-free, width, exclusions, the part check and the diagnosis runs.
5. **Several starts and goals** for building endpoints.
6. **Cost profiles** and `alternativeRoutes`, ready for RANK-2.
7. **Temporary-node overlay**, ready for GPS endpoints.
8. **Multi-floor and outdoor fixtures** (with the `make_fixtures.py` command), then rerun everything on them, plus the golden `path_id` file.

| What the real package exercises today | What waits |
| --- | --- |
| Public-only filtering (9 private corridor edges); room dead ends (176 spurs); the Dow 2–GGBL 1 connector crossing; `private_access_only` (6 cut-off private room nodes); step-free on one corridor and one entrance transition; building destinations via the connector; determinism | Stairs, elevators and level costs (one floor per building); entrances as more than dead ends with a 10 s cost, and building destinations from outside (CX-1); width (no doorway measured); `exit_only` (none traced); parallel hallways (none traced) |

## Decisions recorded

- **Where the code lives:** the Swift package `app/RouteFinder/` with targets `MapStore` and `RouteFinder` (arrays in, paths out, no SQLite, no UI). `RouteFinder` depends on `MapStore` for the shared graph's record types only (decided during implementation). `swift test` runs everything on a Mac without a simulator.
- **`alternativeRoutes` is symbolic:** RANK-2 names the searches, the Route Finder builds the profiles and returns labelled paths.
- **Platform:** iOS 26, Swift 6.2 or later and Swift Testing, per the team's agent rules. Development is on macOS; Linux support was dropped because every route-search developer has a Mac, and it only saved CI cost.
- **`path_id`:** SHA-256 of the manifest checksum and the half-edge list, computed in `RouteFinder`, never including the profile or constraints, so RANK-2 can drop an alternative that repeats the baseline without dropping a parallel hallway.
- **Private rooms:** routable only if typed exactly (proposal 4.2.5); those cut off from public space return `private_access_only`. Letting a route use private corridors for its last stretch is a possible later improvement.
- **Reroutes keep the profile the user picked**, falling back to `standard` when it cannot succeed from the new origin.
- **Mostly-outdoor** uses a 120 s per-crossing surcharge and limits building-owned edges to the origin and destination buildings.
- **Searches run one after another.** They are small, and running them in parallel would only add result-ordering rules.
- **Schema version 2** should add `length_mm` and drop `entrance_class`.

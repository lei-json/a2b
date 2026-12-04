# CX-A2 North Campus Building Destinations: Implementation Proposal

Fifth draft · Dec 4, 2026 · @James

> **Changes from the fourth draft (technical review, Dec 4).**
> - **Converter:** pins already sit on outdoor line ends, so the converter looks up the node at each pin instead of snapping to an edge and splitting it. The 40 m rule, `W-pin-far` and the R18 change are gone (6.3).
> - **Start inside a building:** a start inside an unmapped building is picked from the start list, not guessed from GPS (7.2). Its exit step names the side from the wall the door is on (7.4).
> - **A2B app:** now in scope: search, the start picker, error messages, and a base map drawn from the package (7.5).
> - **Step-free:** routes to these buildings carry a "not verified" caveat (3).
> - **Search:** building IDs and full names are always searchable (6.4).
> - **Placeholder values:** the door lines from `e10fd29` and VCN-A1's ring import both carry placeholder `step_free`/`covered` values (1).
> - **Second implementation review (Dec 4):**
>   - `.alreadyThere` covers picked starts only (7.1), and `resolve(startBuilding:)` has a contract (7.2).
>   - W-alias compares every building key and room alias (6.2).
>   - Settled the exit step's corner tie (7.4), the lookup tolerance (6.3), the manifest key (6.4) and outline parsing in A2B (7.5).
>   - COOL and LEC are reachable only by steps; that's expected (8, 9).
> - **Implementation review (Dec 4):**
>   - R23 and R24 run only with `OUTDOOR.gpkg`, and fixtures write a CSV of their own buildings (6.2).
>   - `.alreadyThere` compares the origin node with the destination node (7.1).
>   - Also settled: where `leavingBuilding` is stored, a public edge at each pin, map labels, the caveat's place, and the start picker's building case (7.4, 7.5).
>
> **Earlier drafts.**
> - The fourth draft fixed coverage at the 21 buildings in `footprints` and made pins required. It dropped the wider OSM import, the `boundary` layer, the island rule and the schema change.
> - The third draft added a GPS start inside an unmapped building.
> - The second draft dropped address search, set the 40 m limit, and moved DOW onto its Dow 1 entrances.

## 0. Status (Dec 4)

**Done:**
- **Outlines:** 17 outlines in `OUTDOOR.gpkg : footprints`, imported from OSM, next to the existing DOW, GGBL, BBB and EECS. All are valid single Polygons with no holes. CSRB's courtyard ring was dropped.
- **Directory:** a `map/buildings.csv` row for each of the 21 buildings. The codes are unique, and the CSV and footprints match exactly.
- **Pin layer:** the `OUTDOOR.gpkg : destinations` point layer and its QGIS form, created by `tools/qgis/project.py setup`. `building_code` is required, unique and picked from a dropdown.
- **Pins:** all 17 placed, each exactly on the end of an outdoor line (5.3).
- **Door lines:** 8 hand-drawn lines join a pin to the network where OSM had no path at the door.
  - Buildings: AL, CHRYS, COOL (59 m), DC, GFL, LURIE, NEL and WDC.
  - Source: `e10fd29`, fids 286–292 and 294.
  - Their `step_free = yes` and `covered = no` are placeholders (1).
- **No regressions:** `validate` and `build` pass with all 21 outlines and 17 pins (`e22ce66`). The converter ignores `destinations` until 6.1.

**Still to do:**
- **Data:** nicknames (5.2).
- **Code:** sections 6 and 7.

**Buildings without indoor maps (17):** AL, CHRYS, COOL, CSRB, DC, EWRE, FXB, GFL, IOE, LCSIB, LEC, LURIE, MMPP, NCSS, NEL, PIER, WDC. The codes were reviewed on Dec 3. NCSS is invented, because the switching station has no official code.

## 1. Summary

CX-A2 lets a user ask for any of 17 more North Campus buildings, such as "FXB", "Pierpont" or "1005 Bagnoud", and get a walking route to it. These buildings have no indoor maps. Each one is reached at a fixed point at its main door, placed by hand, and the trip ends there by the NAV-6 outdoor GPS rule.

The resolver already handles buildings without indoor maps, but nothing gets those buildings into the package or the app. The work splits into four parts:

1. **Data (QGIS, Map lead).** The outlines, directory rows, pins and door lines are done. What's left is the nicknames.
2. **Converter (`a2b_convert`).**
   - Emit a `buildings` row for every `buildings.csv` row.
   - Store the outdoor node at each pin as `destination_node_id`.
   - Write every building's ID, full name and nicknames to `building_names`.
3. **RouteFinder.**
   - Fall back to `destination_node_id` when a building has no marked entrance.
   - Stop the new outlines from turning a GPS start into "Choose a room".
   - Start a user who picks an unmapped building as their start at its door, with a first step saying which side to leave by.
   - Name the building in the arrival step.
4. **A2B app.**
   - List the 17 buildings in destination search and in the start picker.
   - Show messages for the new results.
   - Add a caveat to step-free routes to these buildings.
   - Draw all 21 outlines from the package.

There is no schema change. `buildings.destination_node_id` and `buildings.indoor_mapped` are already in schema 1, and `MapStore` already reads both.

**Assumption, not met.** This plan assumed every line in `OUTDOOR.gpkg : hallways` was reviewed on foot. CX-1's lines were, but two sets were not:
- VCN-A1's ring import around BBB and EECS: about 70 lines, Dec 3–4.
- The 8 door lines (section 0).

Both carry placeholder values: `step_free = yes` and `covered = no`. Steps that OSM tagged keep `step_free = no`.

This is accepted for the proof of concept. There is no per-edge "not verified" label, no `step_free_verified` and no schema bump. The app's step-free caveat (3) covers the door lines. Walk both sets (VCN-A1 plan 7.3) before any release.

## 2. What already exists

| In place | Where | What CX-A2 still needs |
| --- | --- | --- |
| `buildings.destination_node_id` column, commented "CX-A2 (MVP); NULL until then" | `schema.sql:13` | Something to fill it |
| `MapStore` reads `destination_node_id` into `Building.destinationNodeID` | `MapStore.swift:67-70`, `MapDirectory.swift:20` | Nothing reads it yet |
| `indoor_mapped`, and the resolver's handling of `!indoorMapped` buildings. Building names, "Beta 101" and "101 Beta" fall back to the building, with `noIndoorDirections = true`. | `EndpointResolver.swift:124-141, 214-228`, `BuildingResolutionTests.swift` | It goes through `entranceDestination`, which only finds traced entrances. An unmapped building has none, so today it would always be `noReachableEntrance`. |
| `building_names` table and resolver lookup | `write.py:68-79`, `EndpointResolver.swift:92-100, 155-162` | Names come only from the `ACCEPTED_BUILDING_NAMES` constant (DOW, GGBL). Room-plus-building matching reads only that table, while suggestions also match the ID and full name. So "BBB 1690" is suggested but doesn't resolve. |
| Footprints read from `OUTDOOR.gpkg : footprints`, written oriented to `buildings.footprint` | `load.py`, `write.py:81-99` | `building_rows` creates rows only from floor files and hard-codes `indoor_mapped: 1`. R23 ignores footprints of buildings without floor files "until CX-A2". |
| All 21 outlines, the directory rows, the `destinations` layer, 17 pins and 8 door lines | Section 0 | Nothing |
| Destination search and start picker | `TripModel.swift:202-214` | Search keeps only one building suggestion (GGBL), and the start picker lists rooms only. |
| Display-only outline file for the app's base map: `Buildings.json`, 11 outlines | `MapCanvas.swift:32`, made by `tools/basemap/export_buildings.py` | Replaced by the package's outlines (7.5) |

## 3. Decisions

| Topic | Decision | Why |
| --- | --- | --- |
| Coverage | The 21 buildings in `footprints`. No wider import. | Every unmapped building is joined to the network at its pin (5.3), so the network needs nothing new. |
| What a destination is | One fixed outdoor graph node per unmapped building (`destination_node_id`): the line end its pin sits on | NAV-6 already fixes the arrival point at planning and never moves it on rerouting. A node in the package keeps that true and needs no runtime geometry. |
| Pins | **Required** for every building without an indoor map, at its main public door, **on the end of an outdoor line**. A missing pin is a build rejection. | Paths run along several sides of most outlines, so an automatic "nearest path" choice could land on any wall. Only a person knows where the door is. A pin on a line end, like an entrance (R20), is already a graph node, so the converter only looks it up. |
| Mapped buildings | No pin and no `destination_node_id`. They keep today's IOPE-1 entrance search. A pin on one is rejected. | Unchanged routes for GGBL, BBB, EECS and DOW. |
| Entrances first | `destination_node_id` is used only when a building has **no** marked entrance at all, not when the constraints filter its doors out. | This keeps IOPE-A1's "no silent fallback": a step-free user is never quietly sent to a door they can't use. |
| Step-free to unmapped buildings | A step-free route to an unmapped building is labelled "Accessible entrance not verified" (7.5). | Pins mark the main door, which in older buildings (Cooley, NEL, MMPP) may not be the accessible one, and the door lines' `step_free` is a placeholder. A label is honest and needs no new data. |
| Building directory data | `building_names` always holds each building's ID, full name and nicknames. Nicknames move out of `ACCEPTED_BUILDING_NAMES` into an `aliases` column in `map/buildings.csv`. Room-plus-building aliases are generated for every mapped building. | Nicknames are data, and the Map lead can edit them without a code review. Today BBB and EECS have no names at all, so "BBB 1690" fails. |
| Start inside an unmapped building | Picked from the start list ("FXB"), never inferred from GPS. A GPS fix inside an unmapped outline snaps outdoors like any other point. Only outlines of mapped buildings lead to "Choose a room". | GPS is good to about 20 m outdoors and worse inside. LURIE's outline is 194 m², and paths hug the outlines. AL, LCSIB and EWRE touch mapped buildings. An inside-the-outline guess would misfire for people walking past. |
| Base map | The app draws building outlines from the package's `buildings.footprint`, all 21, and `Buildings.json` is retired (7.5). | Otherwise routes to DC, PIER, LEC, IOE and others end on a blank map, and two outline sources would drift apart. |
| Schema | Stays at version 1 | Everything CX-A2 writes already has a column |
| DOW | Uses its two step-free Dow 1 entrances, `DOW-E-SOUTH-1` and `-2`, like the other mapped buildings | Their outdoor lines landed in VCN-A1 (`e22ce66`). The app's bundled package (`2026.11.06-1`) holds only DOW 2 and GGBL 1, so "DOW" from outside still returns `noReachableEntrance` there. After the bundle refresh (11), `buildingSelectionDoesNotInventDowEntrancesOrUseConnectors` has to expect a resolved entrance. |

## 4. Where it fits

```
 QGIS (Map lead, one editor)
 ┌──────────────────────────────────────────────────────────────────────────────────┐
 │ OUTDOOR.gpkg                                                                     │
 │   hallways      reviewed lines, plus 8 door lines (placeholder values)           │
 │   footprints    21 outlines                                          DONE        │
 │   destinations  one pin per unmapped building, on a line end         DONE        │
 │ buildings.csv   21 rows: building_id, name             DONE; aliases TO DO       │
 └──────────────────────────────────────┬───────────────────────────────────────────┘
                                        ▼
 a2b_convert build
 ┌──────────────────────────────────────────────────────────────────────────────────┐
 │ load       reads destinations into Source.outdoor; buildings.csv aliases         │
 │ VCN-1      R23 widened to every CSV row · new R24 (pins) · W-alias               │
 │ VCN-3      graph as today → node at each pin → stable ids                        │
 │ write      a building row per CSV row · building_names: ID, name, aliases ·      │
 │            destination_node_id · schema_version 1 (unchanged)                    │
 └──────────────────────────────────────┬───────────────────────────────────────────┘
                                        ▼  a2b_map.sqlite
 App (MapStore unchanged)
 ┌──────────────────────────────────────────────────────────────────────────────────┐
 │ EndpointResolver  building → entrances, else destination node, else              │
 │                   "no destination yet"; only mapped outlines ask for a room;     │
 │                   a picked unmapped start begins at its door                     │
 │ Instructions      "Leave … on its west side" for a picked unmapped start         │
 │                   "Arrive at Francois-Xavier Bagnoud Building"                   │
 │ NAV-6             unchanged: outdoor_point, 15 m GPS rule                        │
 │ A2B               search and start picker list the 17 · step-free caveat ·       │
 │                   outlines drawn from the package                                │
 └──────────────────────────────────────────────────────────────────────────────────┘
```

## 5. Data work (QGIS)

The single-editor rule for `OUTDOOR.gpkg` from CX-1 and VCN-A1 still applies. Close QGIS before every build and commit.

### 5.1 Outlines and directory (done)

The outlines came from a QuickOSM building query over the engineering area:
1. Reproject to EPSG:32617.
2. Split multipart features into single parts.
3. Merge buildings mapped in parts.
4. Run a validity check.

They were then moved into `footprints`, and the CSV rows were written from their OSM names. Non-breaking spaces and hyphens were replaced with plain ones so search matches them. The data is under the same ODbL terms and attribution as CX-1, with nothing new to add.

### 5.2 Nicknames

Add an `aliases` column to `map/buildings.csv`, with the names separated by semicolons, such as `DC,Duderstadt Center,Dude;the Dude;Duderstadt`. DOW's and GGBL's current `ACCEPTED_BUILDING_NAMES` lists move into it unchanged. The ID and full name don't need repeating there, because the converter always adds them (6.4).

Nicknames are where users will notice gaps, so collect them from the team and the usability test notes. Avoid aliases with digits, such as a bare `408`, because they can read as room numbers (W-alias).

### 5.3 Pins (done)

All 17 pins are placed, each exactly on the end of an outdoor line, at the building's main public entrance.
- **Already touching an OSM path (10):** CSRB, EWRE, FXB, GFL, IOE, LCSIB, LEC, MMPP, PIER and WDC.
- **Not touching one (7):** NCSS 0.8 m away, AL 1.9 m, DC 4.3 m, LURIE 4.7 m, CHRYS 5.2 m, NEL 5.5 m and COOL 8.1 m.

A touching path says nothing about which side the door is on, so every building gets a pin. Where no path reached the door, a door line was drawn to it (section 0).

**Rules for pins moved or added later:**
- The pin goes on the end of an outdoor line at the door (R24). If a line already ends there, nothing more is needed.
- Otherwise, draw a `hallways` line from the path to the door, joined at a shared vertex, and put the pin on its end. Fill `step_free` and `covered` from a site visit.

**Special cases:**
- **Large buildings with several doors (DC, PIER):** use the door most people use.
- **Lurie Tower (LURIE):** visitors don't go inside, so pin it on the plaza path at the tower's base.
- **Switching station (NCSS):** it isn't a visitor building, so it's pinned at its gate. It stays in the directory (10).

## 6. Converter changes

### 6.1 `load.py`

- `destinations` gets a `GEOMETRY` entry (Point) and joins `OUTDOOR_LAYERS` as an **optional** layer. `read_floor_file` leaves it out of `missing` (an `OPTIONAL_LAYERS = ("destinations",)` constant) and reads it as an empty layer, so `check_outdoor_file` never turns its absence into R1's "required layer is missing". Outdoor test files without it still build.
- The `buildings.csv` reader gains the `aliases` column.
- `OUTDOOR.gpkg` stays separate from `Source.files`, exactly as CX-1 made it.

### 6.2 `validate.py`

| Rule | Change |
| --- | --- |
| R23 (widened) | Every `buildings.csv` row needs exactly one footprint, not only buildings with floor files. A footprint whose code has no CSV row is rejected, because it's usually a typo. The hole and entrance-within-3 m checks are unchanged. Like every outdoor rule, it runs only when `OUTDOOR.gpkg` exists; the real map always has it, and `test_real_package.py` fails if it goes missing. |
| **R24 (new)** | Each of these is rejected: <ul><li>a building without floor files that has no pin</li><li>two pins for one building</li><li>a pin on a building with floor files</li><li>a pin whose code has no CSV row</li><li>a pin that isn't on an outdoor line end (within the merge distance, as R20 checks entrances)</li><li>two pins on one line end</li><li>a pin whose line end touches no public outdoor edge (R18 only checks nodes on public edges, so a private door line would otherwise pass)</li></ul>Like R23, it runs only when `OUTDOOR.gpkg` exists. |
| **W-alias (new)** | A normalized key shared by two buildings, counting each building's ID, full name and aliases; a building key equal to a room alias key; or an alias containing a digit, which could read as a room number. The resolver returns `.ambiguous` for all of these (`EndpointResolver.swift:115`), which the app shows as "not found", so fix every one it reports. `alias_key` moves from `write.py` to `load.py`, so `validate.py` and `write.py` share it. |

- **Layer entries:** `check_feature` runs over every outdoor layer and indexes `REQUIRED` and `ALLOWED` by layer, so both get a `destinations` entry, with `building_code` required. The fixtures' `OUTDOOR_TEMPLATE` gets a `destinations` layer too.
- **Duplicate codes:** the `destinations` layer can't hold an empty or duplicate code, because the GeoPackage itself enforces both (section 0). R24 still checks them, for files made some other way.
- **Test fixtures:** `building_rows` now loops over the CSV (6.4). Today `write_root` writes the same two-row CSV (DOW, GGBL) for every world (`make_fixtures.py:26,156`), so a world that builds only DOW would get an unmapped GGBL row. `write_root` instead builds its default CSV from the world's own floor files and footprints. Worlds without `OUTDOOR.gpkg` then write only mapped buildings and build as today, including `test_indoor_node_ids_ignore_the_outdoor_file`.

### 6.3 `graph.py`

The floor and outdoor graphs are built exactly as today. Every pin sits on an outdoor line end (R24), and every line end is already an outdoor node.
- **Lookup:** after the outdoor graph is built and before stable ids are assigned, the node within the merge distance (`MERGE`, as R24 checks it) of each pin becomes that building's `destination_node_id`. A tolerance is needed because merging line ends can move a node slightly. Only nodes with no floor count, so a line end merged into an entrance can never be used.
- **R18 doesn't change.** Every node on a public outdoor edge is already a `"both"` target (`graph.py:515-518`), so R18 already proves that every public room reaches every pin.
- **No new nodes or edges,** so ids and routes don't change.
- **Handing it to `write`:** `derive()` (`graph.py:658`) returns the lookup in its tables dict, as a `destinations` key mapping building to node id after `assign_ids`; `building_rows` reads it from there.

### 6.4 `write.py`

- **`building_rows`** loops over `buildings.csv` instead of floor files.
  - `indoor_mapped` is 1 exactly when the building has a floor file.
  - `center_x` and `center_y` are NOT NULL, so unmapped buildings take them from the footprint bbox. Mapped buildings keep the hallway bbox. Nothing in the app reads them.
  - `destination_node_id` comes from 6.3, and is NULL for mapped buildings.
- **Names:**
  - `building_name_rows` writes every building's ID, full name and CSV `aliases`.
  - `alias_rows` generates room-plus-building aliases from those names for every mapped building, not only DOW and GGBL.
  - `ACCEPTED_BUILDING_NAMES` is deleted.
- **Unchanged:**
  - `schema_version` stays 1, and the checksum spec and shipped test vector don't change.
  - The manifest's `buildings` key keeps listing only buildings with indoor maps, because it describes indoor coverage (`test_write.py:17`).

## 7. App changes

`MapStore` needs no change. Sections 7.1–7.4 are in `RouteFinder`, and 7.5 is in the A2B app.

### 7.1 Building resolution

`resolve(buildingID:)` becomes a three-way choice. Only the middle branch is new:

```
 building has ≥1 marked entrance (ignoring constraints)?
   yes → entranceDestination (unchanged; may return noReachableEntrance)
   no  → destinationNodeID set?
           yes → resolved: outdoor_point at that node, no entranceEdgeID,
                 noIndoorDirections = !indoorMapped, destinationBuilding = the building
           no  → unresolved(.noDestinationData)   "We don't have a walking destination for this building yet."
```

- **No `building` or `entranceEdgeID` on the endpoint.** It's a plain node endpoint, so `reroutingEntrance` leaves it alone. That's what NAV-6 needs: the arrival point never moves on a reroute.
- **Already there.** For a mapped building, "Already inside" stays first. In the new branch, when the origin is a single node equal to the building's `destinationNodeID` (a start picked as that building), it returns `.alreadyThere`. The resolver never sees `leavingBuilding`, and `Endpoint.building` isn't used, because setting it on an origin changes `Context.originBuilding` in the route search. A GPS origin is a point, not a node, so it doesn't match. If it lands on the door, the route search returns `samePlace`, which the app already shows as "You're already there".
- **Origin guard first.** `resolve(buildingID:)` still returns `.startingPointRequired` before anything else (`EndpointResolver.swift:219`), so the pin fallback needs an origin too.
- **Constraints aren't checked here.** If step-free filters out every way to the node, the route search returns `no_route_under_constraints` as usual, and nothing is quietly relaxed.
- **Room numbers need no change.** "1005 FXB" already falls back through `resolve(buildingID:)`. It arrives as the building, without the room number, which is fine without an indoor map.
- **`noDestinationData` is a guard.** R24 makes it unreachable with a real package, but it keeps a broken one from crashing. A2B gives it a message (7.5).
- **IOPE-1 doc:** `IOPE-1_Endpoint_Resolution_Implementation.md` says selection "never [uses] … `destination_node_id`". That sentence changes to describe this fallback.

### 7.2 GPS start, reroute points and a picked start

`resolve(_:_:inBuilding:)` (`EndpointResolver.swift:253-277`) checks a fix against every outline. With the 17 new outlines in `buildings`, a fix within 10 m of any of them would return `.selectRoom`. Those buildings have no rooms, so the result would be `.noSelectableRooms`, and GPS starts would break across the engineering area.

The change:
- **Only outlines of `indoorMapped` buildings are checked.** A fix in or near an unmapped outline snaps outdoors like any other point. This applies to trip starts and to `resolve(reroutePoint:)`.
- **The outline guard stays.** The "every building has an outline" guard (`rings.allSatisfy`) still covers all buildings. R23 guarantees it, so it keeps protecting against a broken package.
- **Starting inside an unmapped building is a picked start.** The user chooses the building in the start picker (7.5). GPS isn't used for this (3). The new `resolve(startBuilding: String) -> EndpointResolution` returns:
  - for an unmapped building with a destination node: `.resolved(ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: destinationNodeID), room: nil, noIndoorDirections: true, leavingBuilding: id))`. The type must be `.outdoorPoint`, because `rerouteOffRoute` and `rerouteBlockedRoute` throw `notAnOutdoorOrigin` otherwise (`NavigationSession.swift:407, 417`).
  - for a mapped building, or one with no destination node: `.unresolved(.noDestinationData)`. The picker never offers these.
  - for an unknown ID: `.notFound`.

### 7.3 Arrival text and the rest of navigation

- **Instructions.** The arrive step says "Arrive at your destination" unless the destination is a room (`Instructions.swift:164-167`). A route to an unmapped building ends at an anonymous outdoor junction, so the name has to travel with the trip:
  - `ResolvedEndpoint` gains `destinationBuilding: String?`, set by the fallback in 7.1.
  - `RouteSearch.makeRoute` (`Route.swift:86-90`) takes it along with `leavingBuilding` (7.4) and passes both to `instructions(in:destination:…)`.
  - Its three callers in `NavigationSession` (plan, alternatives and reroute: lines 194, 313 and 680) pass them through.
  - The text becomes "Arrive at Francois-Xavier Bagnoud Building", with the name taken from the directory.
- **NAV-6.** No change. The destination is an `outdoor_point`, so the 15 m, 5 s GPS rule applies to the destination node. Every pin sits at a door, so that circle covers the door.
- **NAV-3 and NAV-4.** These aren't built yet. When built, NAV-3's "ignore fixes inside building outlines" should use every outline, which the package will now have. NAV-4 has nothing to do: a route to an unmapped building has no indoor leg.

### 7.4 Leaving an unmapped building

When the user picks an unmapped building as their start (7.2), the route begins at that building's destination point, at its main door. The first instruction tells the user which way to go to get there.

```
         N
         ▲          ┌──────────── FXB outline ────────────┐
                    │                                     │
                    │                                     │
   route starts ────● door (pin) on the west wall         │
   here             │ outward normal points west          │
                    │                                     │
                    └─────────────────────────────────────┘

   Step 1: "Leave Francois-Xavier Bagnoud Building on its west side"
```

**When it applies.** Only for a picked start. `ResolvedEndpoint` gains `leavingBuilding: String?`, which only `resolve(startBuilding:)` sets. `NavigationSession` has no stored origin `ResolvedEndpoint` today, and `attachOptions` builds alternatives from `baseline.origin`, a plain `Endpoint` (`NavigationSession.swift:313`). So the session gains a stored `leavingBuilding: String?`, set when the trip is planned, and passes it to `makeRoute` for the plan and the alternatives (7.3).

Reroutes never carry it, for two reasons:
- A reroute starts from a GPS fix, which is outdoors once the user has left.
- `NavigationSession.reroute` already skips the 0 m start step (`stepIndex = 1`), so a reroute never shows an exit step.

**The wording.** The start step keeps its kind, `.start`, so nothing that reads the first step changes. Its text changes from "Start along the route" to:
- "Leave *building name* on its *side* side". *side* is one of four directions (north, east, south or west). It's the outward normal of the outline segment nearest the pin.
  - `footprint_text` writes rings counter-clockwise, so a segment (dx, dy) has outward normal (dy, −dx).
  - 16 of the 17 pins lie exactly on their outlines, so a pin at a corner is equally near two segments. The longer one wins, since it's more likely the building's front.
  - The bearing from the centroid to the door would name the wrong side for about half the buildings, so it isn't used.
  - With four sides, the map's grid north being about 2° off true north doesn't matter.
- ", toward *name*" is added when the route's first edge has a name. Few outdoor lines have one today, so this will be rare.

All of this comes from data the package already has: the footprint, the node and the edge name. It's a fixed template filled from the map, like every other instruction.

**Limits:**
- **Distance.** The walk from inside to the door isn't in the route, so the route's time and distance start at the door, and the start step stays at 0 m.
- **Shared walls.** AL–EECS, LCSIB–BBB, CHRYS–DC–PIER, MMPP–NEL and GFL–NCSS share walls. "Leave Leinweber" sends people outside even where they could walk through BBB. This is accepted for the proof of concept.

**If the user leaves by another door.** NAV-3 ignores fixes inside building outlines, so nothing fires while they're still inside. Once they're outside and more than 15 m off the route for 10 s, they get one automatic reroute from where they are, as for any deviation. That reroute starts outside, so it has no exit step.

Mapped buildings are unaffected. A start inside one still asks for a room, and its indoor route already has its own "Exit" step at the real entrance.

### 7.5 A2B app

- **Search** (`TripModel.swift:202-214`):
  - Destination search shows every building suggestion, not only GGBL.
  - The start picker adds the 17 unmapped buildings, which resolve through `resolve(startBuilding:)` (7.2). Mapped buildings stay out of it, because a start in one of them is a room. With an empty query, it lists the 17 buildings first, then every public room as today.
  - A new `pickStart(building: String)` overload sits beside `pickStart(_ room:)` (`TripModel.swift:229`). `pick` (`HomeAndSearch.swift:107`) sends `.building` suggestions to it in the start modes.
- **Messages:** `noDestinationData` gets an `appMessage` (`TripModel.swift:578`): "We don't have a walking destination for this building yet."
- **Step-free caveat:** when step-free is on and the destination's `destinationBuilding` is set (the pin fallback, 7.1), each route option shows "Accessible entrance not verified" in the row, where "Not wheelchair accessible" goes today (`RouteScreen.swift:124`). `noIndoorDirections` isn't used, because unmapped rooms reached through real entrances set it too.
- **Base map:**
  - `MapCanvas` draws outlines from the package's `buildings.footprint` instead of `Buildings.json` (`MapCanvas.swift:32`). It parses them with RouteFinder's `outline()` (`MapCoordinates.swift:35`), which becomes public.
  - Labels are the `building_id` (FXB, DC, GGBL). The package has no OSM `short_name`, and `Buildings.json`'s labels were partly missing or differed ("GGB").
  - `Buildings.json` and `tools/basemap/export_buildings.py` are retired.

## 8. Effects and risks

- **Graph size:** no new nodes or edges, because every destination is an existing line end. Routes, ids and the oracle don't change.
- **Steps to COOL and LEC.** Their pins join the network only through OSM steps: COOL's door line 288 meets steps line 210, and LEC's line 103 meets steps line 102. So a step-free trip to either returns "no route under constraints". This is accepted (Dec 4), and the other 15 are reachable step-free from GGBL-1640.
- **Placeholder data:** the ring import and the door lines carry placeholder values (1). Step-free users get the caveat (7.5). Covered-route ranking may be wrong near BBB, EECS and the 8 door lines until those lines are walked.
- **Schedule.** The Dec 4 feature-complete date is today. The pins are placed, so the code can be tested against the real package as well as the synthetic world.

## 9. Tests and acceptance

**Converter test world.** Extend CX-1's outdoor world with two unmapped buildings, each pinned on a line end.

- **Lookup:** each building's `destination_node_id` is the node at its pin, and no other node or edge changes.
- **Failing fixtures:** one each for:
  - every R24 case: a missing pin, two pins, a pin on a mapped building, an unknown code, a pin off a line end, two pins on one end, and a pin on a private line
  - the widened R23
  - `W-alias`
- **Building rows:**
  - `indoor_mapped` follows floor files.
  - `building_names` holds every building's ID, name and aliases.
  - Room-plus-building aliases exist for every mapped building.
  - `destination_node_id` is NULL for mapped buildings.
- **Stability:** the build is deterministic.

**RouteFinder.**

- **Resolution:**
  - A building without entrances resolves to its destination node, with `destinationBuilding` set.
  - A building with entrances is unchanged (existing tests).
  - A building with neither gives `noDestinationData`.
- **Already there:** a start picked as FXB, going to FXB, gives `.alreadyThere`.
- **Picked start:** `resolve(startBuilding:)` covers all three results, and its endpoint survives an off-route reroute without `notAnOutdoorOrigin`.
- **Rerouting:** a reroute never moves the destination node.
- **GPS starts:** a fix inside or near an unmapped outline snaps outdoors. A fix near a mapped outline still asks for a room.
- **Arrival text:** it names the building on the plan, on an alternative and after a reroute.
- **Alternatives:** a picked start's exit step appears on every alternative, not only the baseline.
- **Exit step:**
  - A picked start gives a first step naming the building and its wall's side, with one fixture per side.
  - A GPS start on the same node gives "Start along the route".
  - A reroute never has an exit step.

**A2B.**
- Search lists FXB, and the start picker lists the 17 unmapped buildings.
- `noDestinationData` shows its message.
- A step-free route to FXB shows the caveat.

**Real package (the acceptance criterion).** After the bundle refresh (11), a test over the real package asserts:
- For each of the 17 unmapped buildings:
  - it resolves from GGBL-1640 to an `outdoor_point` at its pin;
  - a **step-free** route reaches it from that room, except COOL and LEC, which must return `no_route_under_constraints` (8). R18 already proves plain reachability, but it ignores `step_free`.
- A BBB room resolves when typed as "BBB *number*".

## 10. Decisions

All decided Dec 3–4:

1. **Coverage is the 21 buildings in `footprints`.** There's no wider import, light review, boundary, island rule or "not verified" edge label.
2. **Every unmapped building has a pin at its main door, on a line end,** and there's no automatic fallback.
3. **DOW uses its Dow 1 entrances.** The fallback is only for buildings without indoor maps.
4. **A start inside an unmapped building is picked from the start list,** not inferred from GPS. The first instruction names the side to leave by, from the door's wall (7.4).
5. **Step-free routes to unmapped buildings carry an "accessible entrance not verified" caveat.**
6. **The app draws outlines from the package,** and `Buildings.json` is retired.
7. **Placeholder values on the ring import and the door lines are accepted** for the proof of concept.
8. **No address search.**
9. **NCSS stays in the directory,** pinned at its gate (5.3).
10. **COOL and LEC have no step-free route,** because their pins are reached only by steps (8).

## 11. Order of work

1. ~~**Pins and door lines**~~ Done Dec 3–4.
2. **Nicknames** in `buildings.csv` (Map lead), alongside steps 3–6, so "Pierpont" and "1005 Bagnoud" work as soon as the code lands.
3. **Converter directory:**
   - the `buildings.csv` aliases column
   - `building_rows` over the CSV
   - `building_names` with IDs and names
   - R23, R24 and `W-alias`, with their fixtures
4. **Converter graph:** the node lookup at pins.
5. **RouteFinder:**
   - the resolver fallback and `destinationBuilding`
   - the mapped-only outline rule
   - the picked start and `leavingBuilding`
   - the exit-step text and the arrival text
   - `.alreadyThere` for the same building
6. **A2B:** search, the start picker, messages, the step-free caveat, and outlines from the package.
7. **Bundle refresh:** run `app/RouteFinder/sync_map_assets.sh`, then update the DOW test (3) and the Swift real-package checks.
8. **Wrap-up:** the real-package acceptance test, then update the IOPE-1 doc and the converter README.

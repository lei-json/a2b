# CX-A2 North Campus Building Destinations: Implementation Proposal

Fourth draft · Dec 3, 2026 · @James

> **Changes from the third draft.** Coverage is now fixed at the 21 buildings in `footprints`: the four with indoor maps and 17 without. Every one of them already has a reviewed outdoor path within 8.1 m, so the wider OSM import, the light review, the `boundary` layer, the island rule, `step_free_verified` and its "not verified" label are all dropped. With them goes the schema change: CX-A2 stays on schema 1. Pins are now **required** for every building without an indoor map, and the automatic nearest-path rule is gone, because on this data it was mostly ties (5.3). Decisions 1 and 2 of the third draft no longer apply. Section 0 records the data work already done.
>
> **Earlier drafts.** The third draft added option A for a GPS start inside an unmapped building, with the exit instruction. The second draft dropped address search, set the 40 m limit, and moved DOW onto its Dow 1 entrances.

## 0. Status (Dec 3)

**Done:**
- **Outlines:** 17 outlines in `OUTDOOR.gpkg : footprints`, imported from OSM, next to the existing DOW, GGBL, BBB and EECS. All are valid single Polygons with no holes. CSRB's courtyard ring was dropped.
- **Directory:** a `map/buildings.csv` row for each of the 21 buildings. The codes are unique, and the CSV and footprints match exactly.
- **Pin layer:** an empty `OUTDOOR.gpkg : destinations` point layer and its QGIS form, created by `tools/qgis/project.py setup`. `building_code` is required, unique and picked from a dropdown.
- **No regressions:** `validate` gives the same 5 tracing rejections as before these changes (R22 ×4, R4 ×1).

**Still to do:**
- **Data:** one pin per unmapped building (5.3), short door lines where a pin is far from a path, and nicknames (5.2).
- **Code:** sections 6 and 7.

**Buildings without indoor maps (17):** AL, CHRYS, COOL, CSRB, DC, EWRE, FXB, GFL, IOE, LCSIB, LEC, LURIE, MMPP, NCSS, NEL, PIER, WDC. The codes were reviewed on Dec 3. NCSS is invented, because the switching station has no official code.

## 1. Summary

CX-A2 lets a user ask for any of 17 more North Campus buildings, such as "FXB", "Pierpont" or "1005 Bagnoud", and get a walking route to it. These buildings have no indoor maps. Each one is reached at a fixed point at its main door, placed by hand, and the trip ends there by the NAV-6 outdoor GPS rule.

The resolver already handles buildings without indoor maps, but nothing gets those buildings into the package. The work splits into three parts:

1. **Data (QGIS, Map lead).** The outlines and directory rows are done. What's left is one pin per building at its main door, a short outdoor line to the door where needed, and the nicknames.
2. **Converter (`a2b_convert`).** Emit a `buildings` row for every `buildings.csv` row, not only for buildings with floor files. Snap each pin onto the outdoor network and store the node as `destination_node_id`. Read nicknames from the CSV.
3. **App (`RouteFinder`).**
   - Fall back to `destination_node_id` when a building has no marked entrance.
   - Stop the new outlines from turning a GPS start into "Choose a room".
   - Start a user who is inside an unmapped building at its destination point, with a first step saying which side to leave by.
   - Name the building in the arrival step.

There is no schema change. `buildings.destination_node_id` and `buildings.indoor_mapped` are already in schema 1, and `MapStore` already reads both.

**Assumption.** Every line in `OUTDOOR.gpkg : hallways` was reviewed on foot (CX-1 and VCN-A1), so its `step_free` and `covered` values are surveyed values. If any part was imported without a walk, routes over it need the "not verified" label from the third draft. That would bring back `step_free_verified` and the schema bump.

## 2. What already exists

| In place | Where | What CX-A2 still needs |
| --- | --- | --- |
| `buildings.destination_node_id` column, commented "CX-A2 (MVP); NULL until then" | `schema.sql:13` | Something to fill it |
| `MapStore` reads `destination_node_id` into `Building.destinationNodeID` | `MapStore.swift:67-70`, `MapDirectory.swift:20` | Nothing reads it yet |
| `indoor_mapped`, and the resolver's handling of `!indoorMapped` buildings. Building names, "Beta 101" and "101 Beta" fall back to the building, with `noIndoorDirections = true`. | `EndpointResolver.swift:124-141, 214-228`, `BuildingResolutionTests.swift` | It goes through `entranceDestination`, which only finds traced entrances. An unmapped building has none, so today it would always be `noReachableEntrance`. |
| `building_names` table and resolver lookup | `write.py:68-79`, `EndpointResolver.swift` | Names come only from the `ACCEPTED_BUILDING_NAMES` constant (DOW, GGBL) |
| Footprints read from `OUTDOOR.gpkg : footprints`, written oriented to `buildings.footprint` | `load.py`, `write.py:81-99` | `building_rows` creates rows only from floor files and hard-codes `indoor_mapped: 1`. R23 ignores footprints of buildings without floor files "until CX-A2". |
| All 21 outlines, the directory rows and the `destinations` layer | Section 0 | Pins |
| Display-only outline file for the app's base map | `tools/basemap/export_buildings.py` → `Buildings.json` | Its docstring explains why those outlines stay out of the package. CX-A2 removes that reason (7.2). |

## 3. Decisions

| Topic | Decision | Why |
| --- | --- | --- |
| Coverage | The 21 buildings in `footprints`. No wider import. | Every unmapped building already has a reviewed path within 8.1 m of its outline (5.3), so the network needs nothing new. |
| What a destination is | One fixed outdoor graph node per unmapped building (`destination_node_id`), made at build time from its pin | NAV-6 already fixes the arrival point at planning and never moves it on rerouting. A node in the package keeps that true and needs no runtime geometry. |
| Pins | **Required** for every building without an indoor map, at its main public door. A missing pin is a build rejection. | On today's network, 11 of the 17 buildings have a path touching their outline, so an automatic "nearest path" choice is a tie that could land on any wall. Only a person knows where the door is, and 17 pins is a small job. |
| Mapped buildings | No pin and no `destination_node_id`. They keep today's IOPE-1 entrance search. A pin on one is rejected. | Unchanged routes for GGBL, BBB, EECS and DOW. |
| Entrances first | `destination_node_id` is used only when a building has **no** marked entrance at all, not when the constraints filter its doors out. | This keeps IOPE-A1's "no silent fallback": a step-free user is never quietly sent to a door they can't use. |
| Making a node there | The pin snaps to the nearest point on a public outdoor edge. That edge is split there unless an existing node is within 0.5 m (the existing SNAP rule). | No micro-edges. The new node is an ordinary outdoor `junction`, so there is no node-kind change. |
| 40 m | The snapped point must be within 40 m of the building's outline | The story-map limit, which is also how far NAV-6's 15 m arrival circle can be from the wall |
| Building directory data | Nicknames move out of `ACCEPTED_BUILDING_NAMES` into an `aliases` column in `map/buildings.csv` | Nicknames are data, and the Map lead can edit them without a code review. The mapped buildings' room aliases are generated as before. |
| GPS start | Only outlines of buildings with indoor maps trigger "Choose a room". A fix inside an unmapped outline starts at that building's destination node, and the first instruction says which side to leave by. | Without this, a GPS start next to any of the 17 buildings would become "Choose a room" with no rooms to choose (7.2). Indoor GPS is too rough to pick a side from the fix, and this start never fails (7.4). |
| Schema | Stays at version 1 | Everything CX-A2 writes already has a column |
| DOW | Uses its two step-free Dow 1 entrances, `DOW-E-SOUTH-1` and `-2`, like the other mapped buildings | Today "DOW" from outside returns `noReachableEntrance` only because those entrances have no outdoor lines yet (R22). That's VCN-A1 work. Once the lines land, `buildingSelectionDoesNotInventDowEntrancesOrUseConnectors` has to expect a resolved entrance. |

## 4. Where it fits

```
 QGIS (Map lead, one editor)
 ┌──────────────────────────────────────────────────────────────────────────────────┐
 │ OUTDOOR.gpkg                                                                     │
 │   hallways      reviewed lines, plus a short line to a door where a pin needs one│
 │   footprints    21 outlines                                          DONE        │
 │   destinations  one pin per unmapped building, at its main door      TO DO       │
 │ buildings.csv   21 rows: building_id, name             DONE; aliases TO DO       │
 └──────────────────────────────────────┬───────────────────────────────────────────┘
                                        ▼
 a2b_convert build
 ┌──────────────────────────────────────────────────────────────────────────────────┐
 │ load       reads destinations into Source.outdoor; buildings.csv aliases         │
 │ VCN-1      R23 widened to every CSV row · new R24 (pins) · W-alias               │
 │ VCN-3      graph as today → snap each pin, split its edge → R18 → stable ids     │
 │ write      a building row per CSV row · building_names from CSV ·                │
 │            destination_node_id · schema_version 1 (unchanged)                    │
 └──────────────────────────────────────┬───────────────────────────────────────────┘
                                        ▼  a2b_map.sqlite
 App (RouteFinder; MapStore unchanged)
 ┌──────────────────────────────────────────────────────────────────────────────────┐
 │ EndpointResolver  building → entrances, else destination node, else             │
 │                   "no destination yet"; only mapped outlines ask for a room;     │
 │                   a fix inside an unmapped outline starts at its destination     │
 │ Instructions      "Leave … on its south side" when starting inside one           │
 │                   "Arrive at Francois-Xavier Bagnoud Building"                   │
 │ NAV-6             unchanged: outdoor_point, 15 m GPS rule                        │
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

Add an `aliases` column to `map/buildings.csv`, with the names separated by semicolons, such as `DC,Duderstadt Center,Dude;the Dude;Duderstadt`. DOW's and GGBL's current `ACCEPTED_BUILDING_NAMES` lists move into it unchanged.

Nicknames are where users will notice gaps, so collect them from the team and the usability test notes. Avoid aliases that look like room numbers, such as a bare `408`. The resolver would answer "room 408 or the building?" every time.

### 5.3 Pins

One pin per unmapped building goes in `destinations`, at the **main public entrance**, on the outside face of the wall. Distances from today's network to each outline:

| Nearest path | Buildings |
| --- | --- |
| Touching the outline (0 m) | CSRB, DC, EWRE, FXB, GFL, IOE, LCSIB, LEC, MMPP, PIER, WDC |
| Under 10 m away | NCSS 0.8 m, AL 1.9 m, LURIE 4.7 m, CHRYS 5.2 m, NEL 5.5 m, COOL 8.1 m |

The paths are close, but they say nothing about which side the door is on, which is why every building gets a pin. For each pin:

- **A line already ends at or passes the door:** nothing more to do.
- **The nearest line is more than about 10 m from the door:** draw a short `hallways` line from the path to the door, joined at a shared vertex, with surveyed `step_free` and `covered`. Otherwise the route ends out on the path. Automatic arrival only triggers within 15 m of that end point, so it might not fire for someone walking straight to the door. The build warns about any pin that is far from a path (6.2).

**Special cases:**
- **Large buildings with several doors (DC, PIER):** use the door most people use.
- **Lurie Tower (LURIE):** visitors don't go inside, so pin it on the plaza path at the tower's base.
- **Switching station (NCSS):** it isn't a visitor building, so pin it at its gate. Or drop it from the directory.

## 6. Converter changes

### 6.1 `load.py`

- `Source.outdoor` reads one more layer, `destinations` (Point). It's optional, so the test worlds without it still build.
- The `buildings.csv` reader gains the `aliases` column.
- `OUTDOOR.gpkg` stays separate from `Source.files`, exactly as CX-1 made it.

### 6.2 `validate.py`

| Rule | Change |
| --- | --- |
| R23 (widened) | Every `buildings.csv` row needs exactly one footprint, not only buildings with floor files. A footprint whose code has no CSV row is rejected; it's usually a typo. The hole and entrance-within-3 m checks are unchanged. |
| **R24 (new)** | Any of these is rejected: a building without floor files that has no pin; two pins for one building; a pin on a building with floor files; a pin whose code has no CSV row; a pin more than 40 m from its own outline. |
| **W-pin-far (new)** | A pin more than 10 m from the nearest public outdoor line. This is a prompt to draw a door line (5.3), not an error. |
| **W-alias (new)** | One normalized alias key shared by two buildings, or an alias that matches the room-number pattern. The resolver already returns `.ambiguous` for both, so this is only a warning. |

The `destinations` layer can't hold an empty or duplicate code, because the GeoPackage itself enforces both (section 0). R24 still checks them, for files made some other way.

### 6.3 `graph.py`

The floor and outdoor graphs are built exactly as today. One step then runs before stable ids are assigned:

```
 floor graphs + outdoor graph (unchanged; R18 already guarantees one outdoor network)
        │
        ▼
 for each pin, in building_code order:
        nearest point on any public outdoor or entrance_link edge
             │ more than 40 m from the building's outline → R24 rejection (VCN-1 catches it first)
             │ existing node within 0.5 m → use it
             │ else split that edge there: new outdoor junction, two edges via finish_edge
        destination_node_id[building] = that node
        ▼
 R18 with destination nodes added as "arrive" targets
        ▼
 assign_ids (unchanged rules; new junctions sort with the other outdoor nodes)
```

- **Splitting after the graph.** A split of one finished edge is small and local: cut the shape at the offset, then let `finish_edge` recompute lengths and bearings for the two halves. The halves keep their parent's `step_free`, `covered` and `name`. Ids are assigned afterwards, so the build stays deterministic.
- **Which edges.** Only public `outdoor` and `entrance_link` edges. Never a corridor, so a destination can't land inside a mapped building. Ties are broken by sorted coordinates, like every other converter tie.
- **R18 as the acceptance check.** Destination nodes become `"arrive"` targets, so the existing `one_way_problems` proves that every public room reaches every destination.

### 6.4 `write.py`

- **`building_rows`** loops over `buildings.csv` instead of floor files.
  - `indoor_mapped` is 1 exactly when the building has a floor file.
  - `center_x` and `center_y` come from the hallway bbox for mapped buildings, as today, and from the footprint bbox otherwise. The schema comment on `center_x` changes to say so. This is a comment change, not a schema change.
  - `destination_node_id` comes from 6.3, and is NULL for mapped buildings.
- **Names:** `building_name_rows` and `alias_rows` read the CSV `aliases` column, and `ACCEPTED_BUILDING_NAMES` is deleted.
- **Unchanged:** `schema_version` stays 1, and the checksum spec and shipped test vector don't change.

## 7. App changes

`MapStore` needs no change. Everything below is in `RouteFinder`.

### 7.1 Building resolution

`resolve(buildingID:)` becomes a three-way choice. Only the middle branch is new:

```
 building has ≥1 marked entrance (ignoring constraints)?
   yes → entranceDestination (unchanged; may return noReachableEntrance)
   no  → destinationNodeID set?
           yes → resolved: outdoor_point at that node, no entranceEdgeID,
                 noIndoorDirections = !indoorMapped
           no  → unresolved(.noDestinationData)   "We don't have a walking destination for this building yet."
```

- **No `building` or `entranceEdgeID` on the endpoint.** It's a plain node endpoint, so `reroutingEntrance` leaves it alone. That's what NAV-6 needs: the arrival point never moves on a reroute.
- **"Already inside" stays first.** It can never fire for an unmapped building, because no indoor node belongs to one.
- **Constraints aren't checked here.** If step-free filters out every way to the node, the route search returns `no_route_under_constraints` as usual, and nothing is quietly relaxed.
- **Room numbers need no change.** "1005 FXB" already falls back through `resolve(buildingID:)`.
- **`noDestinationData` is a guard.** R24 makes it unreachable with a real package, but it keeps a broken one from crashing.
- **IOPE-1 doc:** `IOPE-1_Endpoint_Resolution_Implementation.md` says selection "never [uses] … `destination_node_id`". That sentence changes to describe this fallback.

### 7.2 GPS start and reroute points

`resolve(_:_:inBuilding:)` (`EndpointResolver.swift:253-274`) checks a fix against every outline. With the 17 new outlines in `buildings`, a fix within 10 m of any of them would return `.selectRoom`. Those buildings have no rooms, so the result would be `.noSelectableRooms`, and GPS starts would break across the engineering area.

The change:

- Only outlines of buildings with `indoorMapped` lead to a room choice.
- A fix *inside* an unmapped outline starts at that building's destination node, and the resolved start records which building the user is leaving (7.4). The same rule applies to `resolve(reroutePoint:)`, so a reroute requested from inside the building starts the same way.
- The "every building has an outline" guard (`rings.allSatisfy`) stays over all buildings. R23 guarantees it, so it keeps protecting against a broken package.

This also removes the reason `export_buildings.py` keeps outlines out of the package. Retiring `Buildings.json` and drawing outlines from the package is a natural follow-on, but it's not part of CX-A2.

### 7.3 Arrival text and the rest of navigation

- **Instructions.** The arrive step currently says "Arrive at your destination" unless the destination is a room (`Instructions.swift:165-167`). A building destination should say "Arrive at Francois-Xavier Bagnoud Building", with the name taken from the directory.
- **NAV-6.** No change. The destination is an `outdoor_point`, so the 15 m, 5 s GPS rule applies to the destination node. Because every pin sits at a door and far pins get a door line (5.3), that circle covers the door.
- **NAV-3 and NAV-4.** These aren't built yet. When built, NAV-3's "ignore fixes inside building outlines" should use every outline, which the package will now have. NAV-4 has nothing to do: a route to an unmapped building has no indoor leg.

### 7.4 Leaving an unmapped building

When a trip starts inside a building without an indoor map, the route begins at that building's destination point, at its main door. The first instruction tells the user which way to go to get there.

```
         N
         ▲             ┌──────────── FXB outline ────────────┐
                       │                                     │
                       │        ○ centroid                   │
                       │          ╲                          │
                       │           ╲  bearing 170° → "south" │
                       └────────────╲────────────────────────┘
                                     ● destination point (the pin at the main door)
                                     │
                                     └── route starts here

   Step 1: "Leave Francois-Xavier Bagnoud Building on its south side"
```

**When it applies.** Only when the start was resolved by the inside-an-unmapped-outline rule (7.2), at trip start or on a reroute from inside. `ResolvedEndpoint` gains `leavingBuilding: String?`, which only that rule sets. A picked point or a GPS fix just outside can land on the same node, but they never set it. The text describes where the user is, not which node the route starts at.

**How it gets to the text.** The session keeps `leavingBuilding` with the trip's origin, beside the destination room it already keeps. It hands both to `Route`'s initializer, which calls `instructions(in:destination:leaving:)` (`Route.swift:90`). A reroute from inside passes its own value and a reroute from outside passes nil, so the exit step only appears while the user is still inside.

**The wording.** The start step keeps its kind, `.start`, so nothing that reads the first step changes. Its text changes from "Start along the route" to:

- "Leave *building name* on its *side* side". *side* is one of eight compass directions (north, northeast, …), measured from the outline's centroid to the destination node. The map's grid north is about 2° off true north on North Campus, which doesn't matter for 45° sectors.
- ", toward *name*" is added when the route's first edge has a name. Few outdoor lines have one today, so this will be rare.

All of this comes from data the package already has: the footprint, the node and the edge name. It's a fixed template filled from the map, like every other instruction.

**Limits.** The walk from inside to the door isn't in the route, so the route's time and distance start at the door and the start step stays at 0 m.

**If the user leaves by another door.** NAV-3 ignores fixes inside building outlines, so nothing fires while they're still inside. Once they're outside and more than 15 m off the route for 10 s, they get one automatic reroute from where they are, as for any deviation. That reroute starts outside, so it has no exit step.

Mapped buildings are unaffected. A start inside one still asks for a room, and its indoor route already has its own "Exit" step at the real entrance.

## 8. Effects and risks

- **Graph size.** 17 new outdoor nodes at most, so CI time and the package barely change. The oracle limit from the third draft isn't needed.
- **Routes.** Splitting an edge doesn't change any route's cost or path, apart from millimetre rounding of the two lengths, which the oracle recomputes. Indoor node ids don't move, because outdoor nodes sort last. Outdoor node and edge ids shift, which README section 11 already allows.
- **Schedule.** The Dec 4 feature-complete date is tomorrow. The code can be built and tested against a synthetic world now, while the pins are placed.

## 9. Tests and acceptance

**Converter test world.** Extend CX-1's outdoor world with three unmapped buildings: one pinned mid-edge, one pinned within 0.5 m of a node, and one pinned 12 m from any path.

- **Snapping:** a mid-edge pin splits its edge, and the halves add up to the parent's length and keep its attributes. A pin within 0.5 m reuses the existing node. The 12 m pin gives `W-pin-far`.
- **Failing fixtures:** each R24 case (missing pin, two pins, a pin on a mapped building, an unknown code, more than 40 m), the widened R23 and `W-alias` each get one.
- **Building rows:** `indoor_mapped` follows floor files, the centres follow the right bbox, names and aliases come from the CSV, and `destination_node_id` is NULL for mapped buildings.
- **Stability:** the build is deterministic, and indoor node ids are unchanged.

**RouteFinder.**

- **Resolution:** a building without entrances resolves to its destination node. One with entrances is unchanged (existing tests). One with neither gives `noDestinationData`.
- **Rerouting:** a reroute never moves the destination node.
- **GPS starts:** a fix near an unmapped outline snaps outdoors, a fix inside one starts at its destination, and a fix near a mapped outline still asks for a room.
- **Arrival text:** it names the building.
- **Exit step:** a start inside an unmapped outline gives a first step naming the building and the right compass side, with one fixture per sector boundary. A picked point or an outside fix on the same node gives "Start along the route". A reroute from inside keeps the exit step, and one from outside drops it.

**Real package (the acceptance criterion).** A test over the real package asserts, for each of the 17 unmapped buildings:
- it resolves from a fixed GGBL room to an `outdoor_point` within 40 m of its outline;
- a route exists to it from every public room. R18 already proves this, so the test only confirms that R18 ran with destination targets.

## 10. Decisions

All decided Dec 3:

1. **Coverage is the 21 buildings in `footprints`.** There's no wider import, light review, boundary, island rule or "not verified" label.
2. **Every unmapped building has a pin at its main door,** and there's no automatic fallback.
3. **40 m** is the limit between a building's outline and its destination point.
4. **DOW uses its Dow 1 entrances.** The fallback is only for buildings without indoor maps.
5. **A GPS start inside an unmapped building starts from its destination point,** and the first instruction says which side to leave by (7.4).
6. **No address search.**

## 11. Order of work

1. **Pins and door lines:** Map lead, in QGIS, alongside steps 2–4.
2. **Converter directory:** the `buildings.csv` aliases column, `building_rows` over the CSV, R23, R24, `W-pin-far`, `W-alias`, and their fixtures.
3. **Converter graph:** pin snapping and edge split, and R18 targets.
4. **RouteFinder:** resolver fallback, the GPS-start outline rule and `leavingBuilding`, exit step text, arrival text.
5. **Nicknames** in `buildings.csv`.
6. **Wrap-up:** the real-package acceptance test; update the IOPE-1 doc and the converter README.

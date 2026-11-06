# UI/UX Prerequisites: Things to Fix

Nov 5, 2026 · Checked against `master` at `84b9c4a` · Fixes on stacked branches from `fix/ui-instructions` to `fix/ui-search`

Everything in the Status table is done except entrance and connector names, with 262 tests passing on the CI recipe. The sections below keep each item's original problem statement. See "Found while fixing" for what the UI still has to plan around.

The team fixes these backend gaps before UI work starts. The app is a recorded, controlled demo for a course grader: a real native UI for skeletal features, IOPE-A2 and tap-to-advance. MVP and stretch features go in the Figma mockup, not the app.

All 222 tests pass on `master` with the CI recipe in `.github/workflows/route.yml`. Plain `swift test` fails with 63 issues because it needs that recipe's environment variables and a built package. This is setup, not a bug. Only one test calls `rankRoutes`, at `BuildingResolutionTests.swift:150`.

## Scope

Nothing here is stretch-goal work. Each item carries one of these tags:

- **Skeletal fix:** a bug or gap in existing skeletal code.
- **Skeletal, unbuilt:** a skeletal requirement with no code yet.
- **MVP, chosen:** MVP scope the team chose to include in the demo.
- **Demo plumbing:** in no feature's scope, but the demo needs it.
- **Demo plumbing, optional:** cut these first if time gets tight.

## Status

| Prerequisite | Scope | Status | Where it stands |
| --- | --- | --- | --- |
| Instruction text | Skeletal fix | Done | `InstructionSynthesizer` |
| Room-number landmarks | Skeletal, unbuilt | Done | `RouteInstruction.landmark`, `session.lastConfirmedLandmark`, `session.routeLandmarks` |
| Undo arrival | Skeletal, unbuilt | Done | `session.undoArrival()` |
| Route record and legs | Skeletal, unbuilt | Done | `Route.legs`, `Route.instructions`, `RouteMetrics.stairs`, `.elevators`, `.connectors` |
| Time per step | Demo plumbing | Done | `RouteInstruction.timeMS`, `session.remainingTimeMS`, `session.lastRerouteChangeMS` |
| Step progress | MVP, chosen; final-leg detection is skeletal | Done | `session.currentInstruction`, `.remainingInstructions`, `.isOnFinalStep`, `.isOnFinalIndoorLeg`, `.offersManualArrival` |
| Trip-planning call | Demo plumbing | Done | `NavigationSession.planTrip` |
| Route ranking | Skeletal fix | Done | `rankRoutes` is the one path; `rankedRoutes` is removed |
| Thin GPS | MVP, chosen | Done; live GPS untested | `LocationFeed`, `session.receive`, `resolver.resolve(fix:)`. Needs a device |
| Map drawing | Demo plumbing | Done | `Route.geometry`, `BundledMap`, `sync_map_assets.sh` |
| Search | Demo plumbing, optional | Done | `resolver.suggestions(for:includingEntrances:)` |
| Entrance and connector names | Demo plumbing, optional | Not started | Needs tracing; room-number landmarks stand in |

## Found while fixing

- **Wheelchair accessible can't route the demo trip.** From the start east of GGBL it returns `noRouteUnderConstraints([.stepFree])`, for every room tested. Only 83 of the 261 outdoor junctions have a step-free route to DOW-2114; the 23 stepped outdoor edges cut off the rest. To show the toggle changing a route, use a start west of GGBL such as (276183, 4685858), which goes from 1:27 to 1:56 with two Balanced options. When it fails, `PlanFailure.message` has the text. Check on site that the stepped edges are right.
- **Hallways to block in the video**, tapping to the step and rerouting from its start on the trip to DOW-2114. These reroute: "Turn left toward room 1370" (+30 s), "Turn right toward room 1540" (+55 s), "Turn left toward room 1571" (+65 s) and, in Dow, "Turn left toward room 2114" (+58 s). These keep the route with `blockedByExclusions`: the last GGBL step, the connector, and the first Dow hallway.
- **Reroute time can drop.** Blocking the first outdoor step moved the origin's snap and gave -15 s, so the notice needs a "-N min" form as well as "+N min".
- **A short outdoor turn can join the door step**, as in "Turn right, then enter GG Brown Laboratory, floor 1". That step belongs to the indoor leg, so outdoor progress stops one step before it and "I'm inside" jumps to it.
- **Landmarks are straight-line nearest**, so one could sit behind a wall. Check the steps used in the video.
- **Run `sync_map_assets.sh` after every map rebuild.** `theBundledMapMatchesAFreshBuild` fails in CI otherwise.

## Instructions

All in `app/RouteFinder/Sources/RouteFinder/Instructions.swift`. Seen in real output, from an outdoor start to DOW-2001.

- **Outdoor wording.** `flushRun` emits "Continue along the hallway" on outdoor edges too.
- **Joined sentences.** The connector step reads "Take connector Enter Herbert H. Dow Building, floor 2, the same level as GG Brown Laboratory floor 1". Keep the same-level text, which is the demo's best moment, but make it one sentence.
- **Step order.** "Enter GG Brown Laboratory, floor 1" comes before "Pass through the entrance".
- **Short steps.** IOPE-4 says to merge them, but the code doesn't. This matters more with tap-to-advance: the indoor part of that trip has seven steps, including 2 m and 0 m ones.
- **Rounding.** IOPE-4 says to round distances to 5 m. Output shows 19, 14 and 3 m.
- **Arrival.** The last step says "Arrive at your destination" and doesn't name the room.

## Room-number landmarks

IOPE-4 requires landmarks; using room numbers is the team's approach, since the data has nothing else.

- The package has 0 room names, 0 edge names and 0 entrance names, so Figma's "I'm at GGBL lobby" has nothing to name.
- Attach the nearest public room number to each indoor step, such as "I'm near 2010".
- The same data drives the advance button, "last confirmed" text, the "Fix my location" list and the reroute start. The session has no last confirmed place yet.
- Never show IDs such as `GGBL-E-SOUTH-1`. Show `floors.label`, never the level: Dow floor 2 and GGBL floor 1 are both level 2.

## Session

All in `NavigationSession.swift`.

- **Undoing an arrival** (skeletal, unbuilt; NAV-1 and NAV-6) needs a new `arrived` → `started` move in `move`. It returns to the final step and clears `arrivalResult`. An undone arrival records nothing. An outdoor destination re-arms only after GPS leaves the 15 m radius.
- **Step progress** (MVP, chosen; NAV-4 tap-to-advance). `advanceStep` has no upper bound, and `advanceLeg` resets `stepIndex` to 0, so it counts within a leg while instructions cover the whole route. Expose the current instruction, the remaining instructions, and whether the final step or final indoor leg has been reached. That last part is skeletal, because NAV-6 offers "I've arrived" there.

## Route record

- **Legs** (skeletal, unbuilt; IOPE-3). `Route` has none (`Route.swift:4` says IOPE-3 adds them). Split routes by floor and mode, and map instructions to legs.
- **Metrics** (skeletal, unbuilt; IOPE-3). `RouteMetrics` (`RouteFinder.swift:108`) lacks stairs, elevators and connectors.
- **Time per step** (demo plumbing). `RouteInstruction` has distance but no time, and "N min left" and the "+N min" reroute notice both need it.

## Ranking

All in `Ranking/RouteRankingEngine.swift`, unless noted. Items 2 to 6 are skeletal fixes to RANK-2 through RANK-6.

1. **One trip-planning call** (demo plumbing). `rankRoutes` (line 276) searches for alternatives, then returns route IDs only. It drops the paths and `baselineLabels` that `NavigationSession.attachOptions` needs. Add one call from origin, destination, constraints and preference to a session with ranked options and explanations, without searching twice.
2. **Near-duplicates get through.** Line 322 calls `alternativeRoutes`, which removes only exact repeats. RANK-2's 80% overlap and slow-route filter exists only in the older `rankedRoutes` (`Ranking.swift:21`), which only tests call. Settle on one ranking path.
3. **All-indoor is often skipped.** Line 315 requests that search only for Stay Indoors. RANK-2 requires all-indoor and mostly-outdoor options whenever both exist.
4. **Stairs never count.** Lines 288 and 330 build `RouteCandidate(path:)` without `stairFloors`, which defaults to 0. This is hidden today because the map has no stairs.
5. **The budget has a gap.** The 1.5 s limit starts at line 333, after the alternatives search, so a slow search isn't covered.
6. **A lone baseline.** `fallbackResult` compares the baseline with itself (line 353), so it reads "about the same time". It needs its own text.

## Thin GPS

There is no CoreLocation code. The session has hooks only: `gpsFix`, `reportOffRoute` and `arrivalGPS`.

**In scope:**
- A real start location, through the existing `EndpointResolver.resolve(latitude:longitude:)`. (MVP, chosen; NAV-3)
- A live outdoor dot. (MVP, chosen; NAV-3)
- Outdoor steps that advance from position. This logic doesn't exist, and `advanceStep` refuses on a GPS-enabled leg and in `tracking`, so it needs its own path. (MVP, chosen; NAV-3)
- NAV-6 GPS arrival. The rule and its session code are skeletal; feeding it live positions is MVP work from NAV-3. (MVP, chosen)
- A manual "I'm inside" switch through `advanceLeg`. (MVP, chosen; NAV-4)
- A manual "Reroute from here". This skeletal IOPE-A3 trigger already works in the session and only needs live GPS as its origin.
- Replaying a recorded walk as fake data, in case campus GPS is noisy on filming day. (Demo plumbing, optional)

**Out of scope:** automatic door switching, automatic off-route detection, background tracking and GPS while indoors.

## Map drawing

Demo plumbing. The app can't draw a route or load the map without it. The whole map is one custom canvas in map metres, indoors and outdoors, so no MapKit and no conversion from metres back to latitude and longitude.

- **Route geometry.** `RoutePath` exposes half-edge IDs but no drawable line. A route from a snapped outdoor start uses part of an edge, so add one call that returns the route's points. Outdoor step progress can use it too.
- **Map assets.** `build/a2b_map.sqlite` and `build/floorplans/` aren't committed and aren't package resources. The app needs a repeatable way to bundle them.
- **Attribution.** Keep the OpenStreetMap attribution visible.

## Search

Demo plumbing, optional. The demo can type the full room number and start from GPS.

- **Prefix matching.** `resolve(text:)` (`EndpointResolver.swift:74`) matches whole keys, so a partly typed room number returns `.notFound`. Add prefix matching for as-you-type results.
- **Start choices.** It searches rooms and buildings. Picking a start also needs entrances.
- **Plain text.** `UnresolvedReason.message` can reach students, including "map zone 17N" (`EndpointResolver.swift:38`). Replace these with plain text.

## Map data

- **Names** (demo plumbing, optional). Trace names for the four entrances and one connector. Room-number landmarks can stand in.
- **Coverage** (a limit, not a fix). Only Dow 2 and GGBL 1 exist, with four GGBL entrances, one connector and no `vertical_links`. Floor changes, Elevator out and EECS trips can't run on real data. Dow floor 2 has no exterior doors, so there is no real indoor-versus-outdoor choice on these trips.

## Demo behavior the backend must support

- **Reroute.** Switches immediately with a "+N min" notice and no preview, which the session already does. The origin defaults to the start of the current step and can be changed. Always pass one, because `reportUnavailable` with none holds for 60 s (`noKnownOrigin`).
- **Blocked step.** Use `RouteInstruction.edgeOccurrences` through `path.halfEdges` to get edge IDs. `Route.edgeIDs(of:)` does this. Being in GGBL doesn't guarantee a detour; "Found while fixing" lists what was tested.
- **Reroute messages.** The UI needs text for every `RerouteResult`, plus `usesExcludedEdges` ("head back the way you came").
- **Presets.** Fastest, Balanced and Stay Indoors, with Fastest preselected. Send it explicitly: no preference and Fastest both gave one route in testing.
- **Avoid stairs.** Shown in the app but held in UI state only. Never send it as `fewerFloorChanges`: Fastest with that modifier went from one option to three, which would look as if the app found stair-free routes.
- **Wheelchair accessible.** Applies immediately. One tested trip went from 4:42 to 5:27.

## Demo trip

Start east of GGBL at map point (276498, 4685981) and go to DOW-2114.

| Option | Time | Outside | Explanation |
| --- | --- | --- | --- |
| Alternative | 7:33 | 4:46 | about the same time, 1 min less outside |
| Alternative | 7:28 | 4:55 | about the same time |
| Baseline | 7:17 | 5:21 | about the same time |

- **Presets on this map.** Across 1,755 sampled trips, Balanced and Stay Indoors offered the same set of routes every time, and all 1,153 trips starting in a room had one option. Of the 201 trips with several options, Stay Indoors reordered 33 and changed the top pick on 25. It doesn't visibly change this trip, so the real indoor comparison comes from Figma.
- **Rerun after the ranking fixes.** Done: both Balanced and Stay Indoors still give these three options, and Fastest gives the baseline alone, reading "Fastest route".
- **Check on site.** This trip hasn't been checked on the map or walked.

## Deferred to Figma or later

These aren't needed for the skeletal demo:

- **Restore (NAV-2).** `Codable`, the restore path, the 2-hour arrived timeout and the Resume card.
- **Typed preferences (NLP).** The "Keeping you indoors:" prefix in `TradeoffExplainer`, and removing `today` and `untilChanged` from `Preference.swift:21-22` and `PreferenceLifetime.swift` so preferences last one trip.
- **Weather (WX).**
- **Full NAV-3 and NAV-4.** Automatic switching, off-route detection and GPS while indoors.
- **Step back.** `previousIndoorStep` isn't implemented.
- **End reason.**
- **Stretch goals.** A way back to manual steps below 0.8 confidence, and a bus `Leg` case.

## Fixed since the last check

- End trip works from every active state, and manual "I've arrived" works from `deviated` and `paused`.
- Reroutes reset `stepIndex`.
- The session holds its destination, constraints and exclusions, and `attachOptions` replaces the options fixed at init.
- `RouteRankingEngine` blocks the weather trigger on Fastest.
- `MapCoordinates.swift` no longer needs a reverse conversion, because the map is a canvas.

## Docs still out of date

- **Exhibit E-J** isn't in this repo. Its NLP-1–4 and NAV-6 scenarios likely still expect the old behavior.
- **Exhibit E-DA** still describes the replacement preview (S5), and passive indoor steps.
- **Proposal lifecycle diagram** is an embedded image and doesn't show the way back from `arrived`.
- **Proposal text:** "I'm here" remains at line 1588.

# A2B Native UI: Technical Implementation Proposal (Second Draft)

Nov 6, 2026 · Based on `master` at `07979c2`, which includes PR #17 and PR #18. Updated after a technical review. Due in one week, so this draft keeps the app as simple as the video allows.

## 1. Summary

I propose a small SwiftUI app target that sits on top of the existing `RouteFinder` and `MapStore` packages. The backend keeps every navigation rule. The app adds four things:

- one observable model that owns the trip
- five screens derived from the trip's state
- one custom map canvas in map metres
- a swappable location source

The app is a recorded, controlled demo for a grader. It covers the skeletal features, IOPE-A2, tap-to-advance and thin GPS. Everything else stays in Figma. Because of that, I've left out persistence, background tracking and a mode switch inside the app. No backend changes are planned.

## 2. What exists today

| Exists | Doesn't exist yet |
|---|---|
| `NavigationSession`, a value-type state machine with step progress, reroutes and arrival rules | An Xcode project, app target or `Info.plist` |
| `planTrip`, which returns a session with ranked, explained options (at most 6 ms in my sampled trips) | Any SwiftUI code |
| `Route` with `instructions`, `legs` and `geometry` | A map renderer |
| `EndpointResolver`, including as-you-type `suggestions` | Screens and sheets |
| `LocationFeed.live()`, `replay` and `simulatedWalk` | A tested live GPS run on a phone |
| Bundled map and two floorplans, with OSM attribution text | |

The package has compiled for iOS Simulator, but no iOS app has been built on it.

## 3. Architecture

```
┌───────────────────────── A2B app target ─────────────────────────┐
│                                                                  │
│  Screens and sheets (SwiftUI)                                    │
│  Home · Search · Route · Navigate · Arrival                      │
│        │ read state, send intents                                │
│        ▼                                                         │
│  TripModel (@MainActor, @Observable)                             │
│  origin · destination · preset · wheelchair · options            │
│  session · latest fix · notice                                   │
│        │                         │                               │
│        ▼                         ▼                               │
│  MapCanvas                 LocationSource                        │
│  draws MapScene + trip     live or replay, chosen at launch      │
└────────┼─────────────────────────┼───────────────────────────────┘
         ▼                         ▼
┌───────────────────── existing Swift packages ────────────────────┐
│  RouteFinder: NavigationSession · EndpointResolver · RouteSearch │
│               RouteRankingEngine · LocationFeed                  │
│  MapStore:    BundledMap · MapGraph · a2b_map.sqlite · floorplans│
└──────────────────────────────────────────────────────────────────┘
```

**Project location:** the app goes at `app/A2B/`, with `app/RouteFinder` as a local package dependency, on a branch from `master`. It needs `NSLocationWhenInUseUsageDescription`, but no background location mode. Add `xcuserdata` and the app's `DerivedData` to `.gitignore`, keep each person's signing team out of commits, and film with a Release build.

**`TripModel`:** `NavigationSession` is a struct with mutating methods, so the model holds one copy and every action goes through it:

```
intent:  session.mutatingCall(...)   → result or message → UI updates
stream:  for await fix in source     → session.receive(fix)
```

Every trip uses `Positioning(outdoor: true, indoor: false)`, which gives GPS outdoors and taps indoors. Presets are listed explicitly as Fastest, Balanced and Stay Indoors, not read from `Preset.allCases`, which also holds Avoid Bus.

**Failures:** rerouting runs synchronously, so the UI never sees the `rerouting` state and needs no loading screen for it. The app never calls `pause`, so it never sees `paused` either. Controls are enabled only when the session allows them. If a call still throws, nothing has changed, so the app shows "That didn't work. Try again." and stays on the same screen. If the map fails to load at launch, the app shows a plain error screen, since it can do nothing without the map.

**Name collision:** a bare `Edge` clashes between SwiftUI and `MapStore`, so write `MapStore.Edge` wherever it's needed.

## 4. Screens and state

The screen is derived from the trip, so the two can't disagree. Route depends on having a destination, not on having a session, because a replan can fail and leave no session:

```
           ┌──────┐  tap "Where to?"  ┌────────┐
    ┌─────▶│ Home │ ─────────────────▶│ Search │
    │      └──────┘                   └───┬────┘
    │                                     │ pick room
    │                                     ▼
    │ Back to Home                   ┌─────────┐ ◀─ preset, wheelchair,
    ├─────────────────────────────── │  Route  │    start or destination
    │                                └────┬────┘    change → replan
    │                                     │ Go: session.start()
    │                                     ▼
    │ End trip: cancel()            ┌──────────┐ ◀─┐
    ├────────────────────────────── │ Navigate │   │ undoArrival():
    │                               └────┬─────┘   │ "Not here?
    │                                    │         │ Continue directions"
    │                                    ▼         │
    │ Finish trip: finishArrival()  ┌─────────┐    │
    └────────────────────────────── │ Arrival │ ───┘
                                    └─────────┘

no destination                  → Home or Search
destination, session nil        → Route, with a message and "Change start"
.planned                        → Route
.started/.tracking/.deviated    → Navigate
.arrived                        → Arrival
.ended                          → clear the trip → Home
```

| Screen | What it shows | Backend calls |
|---|---|---|
| **Home** | Map, "Where to?", starting point | `resolve(fix:)`, handled as in section 6 |
| **Search** | Live results, or "No matching rooms" | `suggestions(for:)` while typing; `resolve(text:)` on submit; `resolve(roomID:)` on a pick |
| **Route** | Map plus one sheet: options, explanations, presets, Preferences | `planTrip`, `selectOption`, `start` |
| **Navigate** | Current step, "Step 3 of 9", time left, map, "Something wrong?", End trip | `advanceStep`, `advanceLeg`, `arrive`, `cancel` |
| **Arrival** | Destination, Finish, "Not here? Continue directions" | `finishArrival`, `undoArrival` |

Some behavior needs spelling out:

- **Search filtering:** the app shows public rooms and GG Brown Laboratory. `suggestions` also returns Dow and all 14 private rooms, and a Dow building destination fails because Dow has no exterior doors.
- **Building destination:** GG Brown Laboratory resolves through `resolve(buildingID:from:)`, which needs the start. Changing the start resolves it again. With no start yet, Route shows the resolver's message and "Change start".
- **Replanning:** changing a preset, the wheelchair toggle, the start or the destination calls `planTrip` again through `.task(id:)`, so a late result can't overwrite a newer one. This happens before Go, because the session can't add a wheelchair rule later.
- **A failed replan:** the previous session stays, the toggle goes back to its old value, and the sheet shows `PlanFailure.message`. If there's no previous session, Route shows the message and "Change start". This is what happens when Wheelchair is turned on from the east start.
- **Selection after a replan:** it moves to the new top pick. A manual selection isn't kept.
- **Avoid stairs:** this is a chip held in the view only, and it never reaches `Preference`. Sending it would turn one Fastest option into three. It stays unselected on camera.
- **Typed preferences:** the "In your own words" box stays in Figma, since it's an MVP feature with no backend yet. Removing it leaves the sheet with Wheelchair accessible and Avoid stairs.

**Time format:**

| Where | Format |
|---|---|
| Route options | m:ss, because rounding to minutes can contradict the explanation beside it |
| Time left while navigating | Whole minutes |
| Reroute notice, under 30 s either way | "About the same time" |
| Reroute notice, otherwise | "+N min" or "-N min" |

**Navigate has two modes, driven by the current leg:**

| | Outdoors (GPS) | Indoors (tap) |
|---|---|---|
| **Step moves by** | `session.receive(fix)` | `advanceStep()` |
| **Step card** | Current step plus "Next: Turn left", from `remainingInstructions` | Current step |
| **Main button** | "I'm inside" → `advanceLeg(to: .indoor)` | "I'm near 1370", using the step's `landmark`, or "Next step" if it has none |
| **Second button** | "Reroute from here" | "I've arrived" on the final indoor leg |
| **Final step** | Only on a building trip: "I've arrived", and GPS can also arrive by itself within 15 m for 5 s | Only "I've arrived", because `advanceStep` throws there |
| **Map marker** | Live dot with accuracy ring | Last completed step, no live dot |

The "I'm near" label repeats on about a fifth of adjacent steps, so a tap could look as if it failed. The step text and "Step 3 of 9" still change on each tap, which is enough.

Display rules: hide any distance of 0 m, show `floorLabel` and never the level, and don't show step icons, because `kind` can disagree with merged text such as "Turn right, then turn left".

**Known limit on undo:** undoing always lands on the final step, with no way to step back. Undoing from the start of the final indoor leg skips the remaining directions, so the video undoes from the last step.

## 5. Map canvas

There's one SwiftUI `Canvas` for both outdoors and indoors, with no MapKit. All coordinates are map metres (EPSG:32617), and there's no conversion back to latitude and longitude.

```
 prepared once at launch             changes during the trip
┌──────────────────────┐            ┌─────────────────────────┐
│ MapScene             │            │ active route & stepIndex│
│ · outdoor path lines │            │ latest fix · camera     │
│ · floorplan images   │            └───────────┬─────────────┘
│   and metre bounds   │                        │
└──────────┬───────────┘                        │
           └──────────────┬─────────────────────┘
                          ▼
              transform: metres → points
              (y flipped; camera fits the current view)
                          ▼
   draw order: background → outdoor paths → floorplans
   → walked route → route ahead → current step
   → dot or last-step marker
```

- **Outdoor paths:** the app parses `edge.shape` itself for `outdoor` and `entrance_link` edges, since both are already public. Without `entrance_link`, the paths wouldn't connect to the doors.
- **Floorplans:** the app always draws both. Dow 2 and GGBL 1 are at the same level, at about 20 px per metre, and overlap by roughly 2.6 m. Check the connector crossing at full zoom.
- **Route styling:** each instruction's `edgeOccurrences` picks out its segments in `Route.geometry`. The current step draws last, so a double-back or "Head back" route can't hide it.
- **Camera:** Home fits the whole map, Route fits the whole route, and Navigate fits the current and next steps. It uses a minimum span, because door and connector steps can be under 1 m and the start and arrive steps have no geometry, and it leaves room for the sheet.
- **Attribution:** it's a SwiftUI overlay placed above the sheet, so it stays visible.
- **Interaction:** there are no gestures in this draft, and pinch and drag are the first thing to add if time is left. Places are picked from lists, so the map needs no hit-testing or dropped pin.

## 6. Location source

```
no launch argument          → LocationFeed.live()
--start x,y                 → fixed start, then replay at Go
--start x,y --walk file     → fixed start, replay a recorded walk
                 │
                 ▼
     AsyncStream<LocationFix>  → TripModel → session.receive + dot
```

The stream runs from Go until arrival or the end of the trip. Replay is chosen with an Xcode launch argument, which respects our decision to have no mode switch in the app. The main video is planned as live GPS, and replay is its fallback.

- **Replay:** with no walk file, `simulatedWalk` follows the active route. A reroute restarts it on the new route, because the old walk stops advancing steps. Launch arguments are lost on a home-screen relaunch, so replay clips must be started from Xcode.
- **Recording:** a small logger writes one real campus walk to a file on day 1, since `LocationFix` is `Codable`. That gives replay real GPS noise. In my simulation, 8 m of noise made steps appear up to 26 m early or occasionally skip.

**Getting a start from GPS on Home:**

| What comes back | What the app does |
|---|---|
| A fix older than 10 s | Ignores it, because iOS can deliver cached locations first |
| `.resolved` | Uses it as the start |
| `.selectRoom` | "Choose a room", with the room list |
| `.unresolved` | Shows its `message` and "Choose a room" |
| No usable fix after 10 s | "Choose a room", because `LocationFeed.live()` stays silent on no signal |
| Permission denied or approximate location | "Choose a room" at once, read from the authorization status, because neither produces a usable fix |

**On a live take:** the app sets `isIdleTimerDisabled` during a trip, because about 5:22 outdoors with no taps would otherwise let the phone lock and stop GPS. If the app is backgrounded, fixes stop, the session stays as it is, and guidance carries on when it returns.

## 7. Recovery flow

This is the most complex path through the system:

```
"Something wrong?" → "Path blocked" → remaining steps that have edges
                                               │ user picks a step
                                               ▼
      route.edgeIDs(of: step)  ──▶  session.reportUnavailable(
                                      .edges(ids),
                                      origin: currentStepOrigin)
                                               │
           ┌───────────────────────────────────┼─────────────────┐
           ▼                                   ▼                 ▼
      .switched                          .keptRoute(...)    .recorded etc.
   new route is live at once;           banner with         banner with
   notice from lastRerouteChangeMS;     result.message;     result.message
   usesExcludedEdges → "Head back…"     old route stays
```

The list leaves out steps with no edges, such as start and arrive, because reporting one throws `emptyReport`.

The Figma "Detour found / Use this route" preview goes away, because reroutes now switch immediately with a notice.

**"I'm somewhere else":** it lists `routeLandmarks` without the destination, because picking the destination returns `.atDestination`. The chosen room goes through `resolve(roomID:)` and then `rerouteFromHere`.

**"Reroute from here":** on an outdoor leg, it passes the latest fix through `resolve(reroutePoint:)` and then `rerouteFromHere`. This is the only outdoor recovery on a live take, because outdoor steps only move forward and off-route detection is out of scope.

**A mistake on camera:** there's no confirmation or undo for a report, since the video is scripted. An exclusion lasts for the trip, so ending the trip and retaking clears it.

## 8. Skeletal coverage on video

**Clips:**

| Clip | Start | What it shows | Location |
|---|---|---|---|
| Main trip | East of GGBL → DOW-2114 | The full trip, navigated on **Fastest** | Live, with replay as fallback |
| Wheelchair | (276183, 4685858) → DOW-2114 | 1:27 becomes 1:56 | Replay, Route screen only |
| Stay Indoors | (276212, 4685980) → GGBL-1010 | Top pick changes from 7:19 with 5:09 outside to 8:04 with 4:25 outside | Replay, Route screen only |
| Outdoor arrival | East of GGBL → GG Brown Laboratory | Automatic arrival at the door, then undo | Replay, end of the walk only |

**The video has a 7-minute limit,** and the main walk alone takes about 7:17, so it can't run as one take. The script needs to cut most of the outdoor walk in editing and keep the moments that show something changing: the first GPS step, a turn with its "Next:" line, and "I'm inside". A starting budget, to adjust once the Figma section is planned:

| Part | Time |
|---|---|
| Search, Route and presets | 1:00 |
| Outdoor walk, cut down | 0:45 |
| Indoor steps, block, reroute, arrive and undo | 1:30 |
| The three extra clips, about 20 s each | 1:00 |
| Figma mockups for everything else | 2:30 |
| Margin | 0:15 |

On the main trip, the script shows Fastest, taps Balanced to show the options, then goes back to Fastest before Go. Balanced selects a route that has no 1540 step, so the script depends on navigating Fastest. The video script shouldn't quote exact times for the live take, because they change with where the walk starts: nearby starts ranged from 6:36 to 7:17, and some near the east edge of the map don't resolve at all. A rehearsal should settle where to stand.

| Skeletal feature | Where the grader sees it |
|---|---|
| VCN-1–3, CX-1 | Indoor corridors and outdoor paths on the route line, over the floorplans |
| VCN-4, IOPE-1 | Typing "dow 21", picking 2114, and a query with no match |
| IOPE-2, IOPE-3 | Route line, time, outside time |
| IOPE-4 | Step text, including "the same level as GG Brown Laboratory floor 1" |
| RANK-1, RANK-2 | Fastest gives one route, Balanced gives three, Stay Indoors changes the top pick in its clip |
| RANK-3, 4, 6 and RANK-5 | Option order and "about the same time, 1 min less outside" |
| NAV-1 | Plan → Go → steps → arrive → finish |
| IOPE-A3 (with IOPE-A2) | Tap to "Turn right toward room 1540", block it, and read the notice |
| NAV-6 | "I've arrived" on the last step of the main trip, plus automatic GPS arrival in the outdoor arrival clip |

## 9. Backend changes

None are planned. `graph.edges` and `edge.shape` are already public, and the rest lives in the app, so no CI run is needed and the Trello line ranges don't move.

## 10. Build order

| Day | Work | Done when |
|---|---|---|
| 1 | Xcode project, `.gitignore`, `TripModel`, map loading, `--start`, location sources and logger, written video script | A Release build on a phone shows a live fix, and one real walk is recorded |
| 2–3 | Map canvas with floorplans, paths, attribution | Both floorplans align; route draws over them |
| 2–3 | Search and Route screens, including failed replans | Demo trip shows correct options for all three presets; Wheelchair from the east shows its message |
| 3–4 | Navigate in both modes, Arrival and undo | A trip finishes using the recorded walk and taps, and returns to Home |
| 4–5 | Something wrong?, messages, reroute notice | The hallways used in the video behave as listed |
| 5 | Full live trip on campus | Live GPS advances steps and reaches the door |
| 6 | Light polish to match Figma, on-site rehearsal | Video script runs with no bugs |
| 7 | Buffer | App is ready for the team to film |

The two day 2–3 items can run in parallel once day 1 lands, since the canvas only needs the route and step index. Day 1 must also confirm that the filming phone runs iOS 26, which the package requires.

**Cut for time:** starting from an entrance, dark mode, map gestures, building outlines, confirming or undoing a blocked report, and any CI for the app. These IOPE-A3 triggers are also cut from the app, though the backend has them: "Different door" and "Elevator out". The map has no elevators, so "Elevator out" couldn't run on real data anyway.

## 11. Testing

The backend keeps its 263 tests. The app gets no new test target this week. The real test is the written video script, run on the simulator after each day's work and on a phone from day 5. `route.yml` only watches backend paths, so CI won't cover app changes.

## 12. Risks

| Risk | Response |
|---|---|
| Live GPS has never run on a phone | Test on day 1; replay is the fallback |
| Outdoor turns show about 10–13 m late | "Next:" line; rehearse |
| A landmark sits behind a wall, because it's straight-line nearest | Check the steps used in the video |
| Stepped paths and the demo trip haven't been walked | Walk them before filming |
| Xcode project merge conflicts | Use folder-synced groups, and keep signing settings out of commits |
| App killed mid-trip loses the trip, since NAV-2 is deferred | Acceptable for a controlled recording |
| Weather or building hours on filming day | Keep replay ready |

## Decided

- **"Next:" line:** outdoor steps show "Next: Turn left". There's no distance to the turn, and noisy GPS can still rush or skip a step.
- **Main video:** planned as live GPS, with replay as the fallback. The team films it together after the app is ready, and the video can be finished later than the app.
- **Video length:** 7 minutes at most, so the main walk gets cut in editing.
- **Stay Indoors clip:** the video gets a short extra clip, using the trip in section 8. It needs no walking and no app work beyond `--start`.
- **NAV-6 outdoor rule:** covered by a short clip with GG Brown Laboratory as a building destination.
- **Deadline:** one week, so keep the app simple.
- **Ownership:** not assigned for now.

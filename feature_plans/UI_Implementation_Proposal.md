# A2B Native UI: Technical Implementation Proposal (Fourth Draft)

Nov 6, 2026 · Based on `master` at `07979c2`, which includes PR #17 and PR #18. Updated after three technical reviews. Due in one week, so this draft keeps the app as simple as the video allows.

## 1. Summary

I propose a small SwiftUI app target that sits on top of the existing `RouteFinder` and `MapStore` packages. The backend keeps every navigation rule. The app adds four things:

- one observable model that owns the trip
- five screens derived from the trip's state
- one custom map canvas in map metres
- one location loop with a swappable source

The app is a recorded, controlled demo for a grader. It covers the skeletal features, IOPE-A2, tap-to-advance and thin GPS, except "Elevator out", which has no data to run on. Everything else stays in Figma. Because of that, I've left out persistence, background tracking and a mode switch inside the app. No backend changes are planned.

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
│  MapCanvas                 Location loop                         │
│  draws MapScene + trip     live or replay, chosen at launch      │
└────────┼─────────────────────────┼───────────────────────────────┘
         ▼                         ▼
┌───────────────────── existing Swift packages ────────────────────┐
│  RouteFinder: NavigationSession · EndpointResolver · RouteSearch │
│               RouteRankingEngine · LocationFeed                  │
│  MapStore:    BundledMap · MapGraph · a2b_map.sqlite · floorplans│
└──────────────────────────────────────────────────────────────────┘
```

**Project location:** the app goes at `app/A2B/`, with `app/RouteFinder` as a local package dependency, on a branch from `master`. It needs `NSLocationWhenInUseUsageDescription`, but no background location mode. Add `xcuserdata` and the app's `DerivedData` to `.gitignore`, and film with a Release build. The app forces light mode, since dark mode is cut.

**Signing:** the project includes `Signing.xcconfig` with `#include?`, so a missing file doesn't break the build. That file is gitignored and holds `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER`, because free Apple IDs may not be able to share one bundle ID. A tracked `Signing.example.xcconfig` shows the format.

**`TripModel`:** `NavigationSession` is a struct with mutating methods, so the model holds one copy and every action goes through it:

```
intent:  session.mutatingCall(...)   → result or message → UI updates
stream:  for await fix in source     → latest fix, then session.receive(fix)
```

**Keeping the leg in step:** after every session change, if `session.leg` and `currentRouteLeg.mode` disagree, `TripModel` calls `advanceLeg(to: currentRouteLeg.mode)`. They can disagree when a route's first step is a door: blocking a hallway from "Turn right, then enter GG Brown" gives a route starting at "Enter GG Brown Laboratory" with `session.leg` still outdoor, so the screen shows tap mode, `advanceStep()` throws, and GPS can't move the step either. This fix cleared all four hallways in testing, and each trip then tapped through to the final step.

Every trip uses `Positioning(outdoor: true, indoor: false)`, which gives GPS outdoors and taps indoors. Presets are listed explicitly as Fastest, Balanced and Stay Indoors, not read from `Preset.allCases`, which also holds Avoid Bus. Fastest is preselected.

**Failures:** rerouting runs synchronously, so the UI never sees the `rerouting` state and needs no loading screen for it. The app never calls `pause`, so it never sees `paused` either. Controls are enabled only when the session allows them, and any open sheet or dialog closes when the session's state changes, because automatic arrival can happen while one is open. If a call still throws, nothing has changed, so the app shows "That didn't work. Try again." and stays on the same screen. If the map fails to load at launch, the app shows a plain error screen, since it can do nothing without the map.

**Name collision:** a bare `Edge` clashes between SwiftUI and `MapStore`, so write `MapStore.Edge` wherever it's needed.

## 4. Screens and state

The screen is derived from the trip, so the two can't disagree. Route depends on having a destination, not on having a session, because the first plan can fail and leave no session:

```
           ┌──────┐  tap "Where to?"  ┌────────┐
    ┌─────▶│ Home │ ─────────────────▶│ Search │
    │      └──────┘                   └───┬────┘
    │                                     │ pick room or building
    │                                     ▼
    │ Back to Home                   ┌─────────┐ ◀─ preset, wheelchair,
    ├─────────────────────────────── │  Route  │    start or destination
    │                                └────┬────┘    change → replan
    │                                     │ Go: session.start()
    │                                     ▼
    │ End trip: confirm, cancel()   ┌──────────┐ ◀─┐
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
.ended                          → clear the trip, start back to current location → Home
```

| Screen | What it shows | Backend calls |
|---|---|---|
| **Home** | Map, "Where to?", starting point | `resolve(fix:)`, handled as in section 6 |
| **Search** | Live results, or "No matching rooms" | `suggestions(for:)` while typing; `resolve(roomID:)` or `resolve(buildingID:from:constraints:)` on a pick |
| **Route** | Map plus one sheet: destination, options, explanations, presets, Preferences | `planTrip`, `selectOption`, `start` |
| **Navigate** | Current step, steps left, time left, map, steps list, "Something wrong?", End trip | `advanceStep`, `advanceLeg`, `arrive`, `cancel`; `remainingInstructions` for the steps list |
| **Arrival** | Destination, Finish, "Not here? Continue directions" | `finishArrival`, `undoArrival` |

**Panels and sheets:** Home, Route and Navigate use a custom bottom panel over the map, because the attribution and camera need to know its height and an overlay can't sit on top of a native `.sheet`. Native `.sheet` is only for pickers and lists: search, start picker, Preferences, "Something wrong?", "Path blocked" and "I'm somewhere else". The steps list expands inside the step banner, as the board shows.

**Search and start picking:**

- **Filtering:** results show public rooms and GG Brown Laboratory. `suggestions` also returns Dow and all 14 private rooms, and a Dow building destination fails because Dow has no exterior doors.
- **Submit:** pressing return picks the result if exactly one is visible, and otherwise leaves the list up. The app doesn't call `resolve(text:)`, because it bypasses this filter: "1156" would route to a private room.
- **Start picker:** "Change start" and "Choose a room" open the same search as a sheet, with the same filter, and "Current location" as the first row. A start from an entrance is cut. Under `--start`, "Current location" means the fixed start point.
- **Changing the destination:** the Destination row on Route reopens the search.
- **Destination name:** a room shows as "Room 2114". A building comes back with no room, so `TripModel` keeps the name from the suggestion.

**Planning and replanning:**

- **When it runs:** a user change to the preset, wheelchair toggle, start or destination bumps a request ID, and `.task(id:)` calls `planTrip`. So does the first GPS start, for someone who picked a room before GPS resolved. Until then Route shows "Finding your location" with "Choose a start". Reverting after a failure doesn't bump the ID, so a rollback can't start a new plan.
- **A GPS start stays fixed:** once resolved, it doesn't follow the user until they choose "Current location" again, so the routes on screen don't change while someone reads them.
- **Late results:** the task checks `!Task.isCancelled` before writing, because a cancelled plan still returns a baseline-only result. Go is disabled while a plan runs, and a result is written only while the session is `.planned`.
- **A failed replan:** whichever input changed goes back to its old value, the previous session stays, and the sheet shows `PlanFailure.message` until the user's next change. With no previous session, Route shows the message and "Change start".
- **Building doors:** a building destination is resolved again whenever the start or wheelchair setting changes, passing the constraints, because the right door depends on both.
- **Resolver results:** `.alreadyThere` shows "You're already here". `.unresolved` shows its `message`. With no start yet, a room destination shows "Choose a starting point".
- **Wheelchair:** it sets `stepFree` only, not `minWidthM`. It's only offered before Go, because the session can't add the rule later.
- **Selection after a replan:** it moves to the new top pick. A manual selection isn't kept.

**On the Route sheet:**

- **Not wheelchair accessible:** an option that uses any edge with `stepFree` false says so. The usability deck's slide 14 asks to "explicitly indicate when a route is not wheelchair accessible". The deck isn't on `master`, so that wording is quoted here. The app reads this from `path.halfEdges` and `graph.edges`.
- **Avoid stairs:** this is a chip held in the view only, and it never reaches `Preference`. Sending it would turn one Fastest option into three. It stays unselected on camera.
- **Typed preferences:** the "In your own words" box stays in Figma, since it's an MVP feature with no backend yet. Removing it leaves the sheet with Wheelchair accessible and Avoid stairs.

**Time format:**

| Where | Format |
|---|---|
| Route options | m:ss, with explanations rounded to whole minutes by RANK-5 |
| Time left while navigating | Whole minutes, or "Under 1 min" |
| Reroute notice, under 30 s either way | "About the same time" |
| Reroute notice, otherwise | "+N min" or "-N min" |

**Navigate has two modes.** `currentRouteLeg.mode` is the only source for which mode to show:

| | Outdoors (GPS) | Indoors (tap) |
|---|---|---|
| **Step moves by** | `session.receive(fix)` | `advanceStep()` |
| **Step card** | Current step plus "Next: Turn left", from `remainingInstructions`; "Waiting for GPS" as below | Current step plus "Last confirmed: near 1370" once there is one |
| **Main button** | "I'm inside" → `advanceLeg(to: .indoor)`, shown only when a later indoor leg exists | "I'm near 1370", using the step's `landmark`, or "Next step" if it has none |
| **Second button** | "Reroute from here" | "I've arrived" on the final indoor leg |
| **"I've arrived"** | Always shown on a route that ends outdoors | The only button on the final step, because `advanceStep` throws there |
| **Map marker** | Live dot with accuracy ring | Last completed step, no live dot |

**"Waiting for GPS"** shows on an outdoor leg when the session is still `.started`, or when the last fix is over 10 s old. A `TimelineView` refreshes it once a second, because no new fix arrives to trigger an update. Otherwise a poor signal looks like a frozen app: at 25 m accuracy, a whole walk stays on step 0.

**Building trips:** on the East → GG Brown trip, GPS stops advancing at step 7 of 9, and with 4 s gaps between fixes the walk never arrives. "I've arrived" is therefore always available on these trips. `arrive(by:)` accepts it, and NAV-6 requires it. These trips have no indoor leg, so "I'm inside" doesn't appear. Showing it would switch GPS off with no way back.

**Steps left:** the card shows "9 steps left", counting steps after the current one, including arrive, which is `remainingInstructions.count - 1`. At zero it shows "last step". The "I'm near" label repeats on some adjacent steps, including the first indoor tap, so a tap could look as if it failed. The step text and this count still change. A count of steps left also reads naturally after a reroute, where "Step 14 of 20" would jump to "Step 2 of 9".

**Steps list:** tapping the step banner expands it to show the remaining steps. It's read-only, and it comes from a usability finding: only 2 of 4 participants completed Task 12, viewing the remaining directions.

**End trip:** it asks "End this trip?" before calling `cancel()`, with "Keep navigating" as the way back.

Display rules: hide any distance of 0 m, show `floorLabel` and never the level, and don't show step icons, because `kind` can disagree with merged text such as "Turn right, then turn left".

**Known limit on undo:** undoing always lands on the final step, with no way to step back. Undoing from the start of the final indoor leg skips the remaining directions, so the video undoes from the last step.

## 5. Map canvas

There's one SwiftUI `Canvas` for both outdoors and indoors, with no MapKit. All coordinates are map metres (EPSG:32617), and there's no conversion back to latitude and longitude.

```
 prepared once at launch             changes during the trip
┌──────────────────────┐            ┌─────────────────────────┐
│ MapScene             │            │ active route & stepIndex│
│ · floorplan images   │            │ latest fix · exclusions │
│   and metre bounds   │            │ camera                  │
│ · outdoor path lines │            └───────────┬─────────────┘
└──────────┬───────────┘                        │
           └──────────────┬─────────────────────┘
                          ▼
              project points: metres → screen
                          ▼
   draw order: background → floorplans → outdoor paths
   → blocked edges → walked route → route ahead → current step
   → dot or last-step marker
```

- **Projection:** each point is projected into view coordinates, with y flipped in the math and not on the graphics context, which would mirror the images.
- **Outdoor paths:** the app parses `edge.shape` itself for `outdoor` and `entrance_link` edges, since both are already public. Without `entrance_link`, the paths wouldn't connect to the doors. They draw above the floorplans, because the floorplans are largely opaque and some outdoor paths cross their bounds.
- **Floorplans:** the app always draws both. Dow 2 and GGBL 1 are at the same level, at about 20 px per metre, and overlap by roughly 2.6 m. Check the connector crossing at full zoom.
- **Blocked edges:** edges in `constraints.excludedEdges` draw in red, so the grader can see what a report did.
- **Route styling:** each instruction's `edgeOccurrences` picks out its segments in `Route.geometry`. The current step draws last, so a double-back or "Head back" route can't hide it.
- **Camera:** Home fits the whole map, Route fits the whole route, and Navigate fits the current and next steps, animating between them. It uses a minimum span, because door and connector steps can be under 1 m and the start and arrive steps have no geometry, and it leaves room for the sheet. The whole map is about 540 × 404 m, so the floorplan only becomes readable once Navigate zooms in.
- **Attribution:** it's a SwiftUI overlay placed above the sheet, so it stays visible.
- **Interaction:** there are no gestures in this draft, and pinch and drag are the first thing to add if time is left. Places are picked from lists, so the map needs no hit-testing or dropped pin.

## 6. Location

`TripModel` owns one location loop for the life of the app, because Home needs GPS before Go, and an undo needs it after arrival to re-arm outdoor arrival. NAV-1 says GPS starts at Go, so this is a deliberate difference for the demo. The session itself still ignores positions until Go. An `AsyncStream` splits its elements between consumers, so there's exactly one loop, and everything reads from it:

```
no launch argument          → LocationFeed.live(), from launch
--start x,y                 → fixed start, then replay from Go
--start x,y --walk name     → fixed start, then a recorded walk from Go
                 │
                 ▼
   one loop in TripModel
     ├─ log the fix, if logging is on
     ├─ ignore it if older than 10 s
     ├─ update the latest fix and the dot
     └─ session.receive(fix)
```

The 10 s age check sits in the loop, so it covers Navigate as well as Home. Without it, one 10-minute-old fix near the door jumps a trip to step 9, and steps can't go back.

- **Live video:** the main video is planned as live GPS, with replay as its fallback. Launch arguments are lost on a home-screen relaunch, which returns the app to live GPS, so replay clips must be started from Xcode.
- **Replay:** with no walk file, `simulatedWalk` follows the active route, and a reroute restarts it on the new route. It doesn't restart after an undo. A recorded walk only matches its original route, so a reroute switches to `simulatedWalk`.
- **Recording:** `--log-walk` makes the loop append each `LocationFix` as one JSON line to `Documents/walk-<time>.jsonl`, so a crash doesn't lose the walk. Xcode's Devices window downloads the app's container to get the file off the phone. `--walk name` reads `Documents/name.jsonl`. One real campus walk recorded early gives replay real GPS noise. In my simulation, 8 m of noise made steps appear up to 26 m early or occasionally skip.
- **Live GPS testing:** an Xcode GPX route runs `live()` without walking. The package has no metres-to-latitude conversion, so a one-off script outside the app makes the GPX, using `pyproj` from the `tools/convert` environment. It's also worth walking up to a door and stopping on day 1, because the SDK header says live updates may pause until the user next moves, while NAV-6 needs a fix at least every 2 s. If they pause, "I've arrived" still works.

**Getting a start from GPS on Home:** a 10 s timer starts once the permission prompt has been answered, and it stops when a start is chosen.

| What comes back | What the app does |
|---|---|
| `.resolved` | Uses it as the start |
| `.unresolved(.inaccurateFix)` | Keeps waiting |
| `.selectRoom` | "Choose a room", with the room list |
| Any other `.unresolved` | Shows its `message` and "Choose a room" |
| No usable fix after 10 s | "Choose a room", because `LocationFeed.live()` stays silent on no signal |
| Permission denied or approximate location | "Choose a room" at once, read from `CLLocationManager`'s `authorizationStatus` and `accuracyAuthorization`, because `LocationFeed.live()` hides both and neither produces a usable fix |

**On a live take:** the app sets `isIdleTimerDisabled` during a trip, because the outdoor part has no taps and the phone would otherwise lock and stop GPS. If the app is backgrounded, fixes stop, the session stays as it is, and guidance carries on when it returns.

## 7. Recovery flow

This is the most complex path through the system:

```
"Something wrong?" → "Path blocked" → remaining steps that have edges
                                               │ user picks a step
                                               ▼
      route.edgeIDs(of: step)  ──▶  session.reportUnavailable(
                                      .edges(ids),
                                      origin: see below)
                                               │
           ┌───────────────────────────────────┼─────────────────┐
           ▼                                   ▼                 ▼
      .switched                          .keptRoute(...)    .recorded etc.
   new route is live at once;           banner with         banner with
   notice from lastRerouteChangeMS;     result.message;     result.message
   usesExcludedEdges → "Head back…"     old route stays
```

The list leaves out steps with no edges, such as start and arrive, because reporting one throws `emptyReport`. The origin is `currentStepOrigin` indoors. Outdoors it's the latest fresh fix through `resolve(reroutePoint:)`, falling back to `currentStepOrigin`, which can be up to 125 m behind the user.

The Figma "Detour found / Use this route" preview goes away, because reroutes now switch immediately with a notice.

**Notices and messages:** a reroute notice appears on every switch, lasts 5 s, and is replaced by any newer one. Other messages stay until the next tap.

- **Choosing a location:** `.keptRoute(.noRoute)`, `.keptRoute(.noKnownOrigin)` and `.keptRoute(.unresolvedEndpoint)` have a "Choose location" button on their banner that opens "I'm somewhere else". IOPE-A3 says no route at all asks the user where they are.
- **Already at the destination:** `.atDestination` keeps the route and shows its message with an "I've arrived" button. IOPE-A3 keeps the old route and still requires NAV-6, so it doesn't jump to Arrival.

**"I'm somewhere else":** it has two sections.

- **Rooms:** `routeLandmarks` without the destination, because picking the destination returns `.atDestination`. The chosen room goes through `resolve(roomID:)` and then `rerouteFromHere`.
- **Doors ("Different door"):** the four GGBL doors, named as `suggestions` names them, such as "GG Brown Laboratory entrance near room 1596". The chosen door goes through `rerouteFromDoor`, using the entrance node's `refID`, and all four switched routes on the main trip. The IDs are never shown. This section is hidden on building trips, where every door returns "You're already at your destination".

**"Reroute from here":** on an outdoor leg, it checks that the latest fix is accurate and fresh, then passes it through `resolve(reroutePoint:)` and `rerouteFromHere`. This is the only outdoor recovery on a live take, because outdoor steps only move forward and off-route detection is out of scope.

| Result | What the app does |
|---|---|
| `.resolved` | Reroutes |
| `.selectRoom` | Opens "I'm somewhere else" |
| `.unresolved` | Shows its `message` |
| No accurate, fresh fix | "Waiting for GPS. Try again in a moment." |

**A mistake on camera:** there's no confirmation or undo for a report, no step back and no "I'm outside", since the video is scripted. An exclusion lasts for the trip, so ending the trip and retaking clears it. The video gets cut anyway, so outdoor and indoor parts can be filmed as separate takes.

## 8. Skeletal coverage on video

**Clips:**

| Clip | Start | What it shows | Location |
|---|---|---|---|
| Main trip | (276335, 4685821) → DOW-2114 | The full trip, navigated on **Fastest**: 3:43, with 1:48 outside | Live, with replay as fallback |
| Wheelchair | (276183, 4685858) → DOW-2114 | 1:27 becomes 1:56 | Replay, Route screen only |
| Stay Indoors | (276212, 4685980) → GGBL-1010 | Top pick changes from 7:19 with 5:09 outside to 8:04 with 4:25 outside | Replay, Route screen only |
| Outdoor arrival | (276183, 4685848) → GG Brown Laboratory | A 0:39 walk ending in automatic arrival at the door, then undo | Replay at normal speed |

**Why this main start:** the first draft's east start sits at the map's edge, takes 7:17, and 19 of 81 nearby points fail when GPS drifts. This start has 3 of 81 fail, and all the points that resolve keep the 1540 step. In exchange, Balanced shows two options there, and wheelchair fails, which already has its own clip. It hasn't been checked on site.

**Outdoor arrival speed:** replay above about 2× never arrives, because time inside the radius falls under 5 s.

**The video has a 7-minute limit.** The main trip now nearly fits uncut, but the budget below still trims the walking. The script should keep the moments that show something changing: the first GPS step, a turn with its "Next:" line, and "I'm inside". A starting budget, to adjust once the Figma section is planned:

| Part | Time |
|---|---|
| Search, Route and presets | 1:00 |
| Outdoor walk, cut down | 0:45 |
| Indoor steps, block, reroute, arrive and undo | 1:30 |
| The three extra clips, about 20 s each | 1:00 |
| Figma mockups for everything else | 2:30 |
| Margin | 0:15 |

The Figma mockups come from the same board as the UX flow diagram, which holds every MVP and stretch screen.

On the main trip, the script shows Fastest, taps Balanced to show the options, then goes back to Fastest before Go. The script depends on navigating Fastest, because the 1540 step is on that route. It shouldn't quote exact times for the live take, because they change with where the walk starts: nearby starts range from 3:13 to 4:40. A rehearsal should settle where to stand.

| Skeletal feature | Where the grader sees it |
|---|---|
| VCN-1–3, CX-1 | Indoor corridors and outdoor paths on the route line, over the floorplans |
| VCN-4, IOPE-1 | Typing "dow 21", picking 2114, and a query with no match |
| IOPE-2, IOPE-3 | Route line, time, outside time |
| IOPE-4 | Step text, including "the same level as GG Brown Laboratory floor 1" |
| RANK-1, RANK-2 | Fastest gives one route, Balanced gives two, Stay Indoors changes the top pick in its clip |
| RANK-3, 4, 6 and RANK-5 | Option order and "about the same time, 1 min less outside" |
| NAV-1 | Plan → Go → steps → arrive → finish |
| IOPE-A3 (with IOPE-A2) | Tap to "Turn right toward room 1540", block it, see it turn red, and read the notice. "Different door" and "I'm somewhere else" are also real. "Elevator out" is **Figma only**, because the map has no elevators |
| NAV-6 | "I've arrived" on the last step of the main trip, plus automatic GPS arrival in the outdoor arrival clip |

## 9. Backend changes

None are planned. `graph.edges` and `edge.shape` are already public, and the rest lives in the app, so no CI run is needed and the Trello line ranges don't move.

## 10. Build order

| Day | Work | Done when |
|---|---|---|
| 1 | Xcode project, `.gitignore`, `TripModel`, map loading, location loop, `--start`, logger, written video script | A Release build on a phone shows a live fix, the GPX route runs, the door-stop test is done, and one real walk is recorded |
| 2–3 | Map canvas with floorplans, paths, attribution | Both floorplans align; route draws over them |
| 2–3 | Search and Route screens, including failed replans | Main trip shows correct options for all three presets; Wheelchair from a failing start keeps its message |
| 3–4 | Navigate in both modes, steps list, End trip confirmation, Arrival and undo | A trip finishes using the recorded walk and taps, and returns to Home |
| 4–5 | Something wrong?, messages, reroute notice, blocked edges | The hallways used in the video behave as listed |
| 5 | Full live trip on campus | Live GPS advances steps and reaches the door |
| 6 | Light polish against section 14, on-site rehearsal | Video script runs with no bugs |
| 7 | Buffer | App is ready for the team to film |

The two day 2–3 items can run in parallel once day 1 lands, since the canvas only needs the route and step index. Day 1 must also confirm that the filming phone runs iOS 26, which the package requires.

**Cut for time:** starting from an entrance, dark mode, map gestures, building outlines, confirming or undoing a blocked report, step back, "I'm outside", keeping the walked route on the map after a reroute, and any CI for the app. "Elevator out" is cut from the app and shown in Figma.

## 11. Testing

The backend keeps its 263 tests. The app gets one test: a headless run of the main trip's video script through `TripModel`, using `simulatedWalk`, in a unit test target hosted by the app and run on the simulator. The script itself is also run by hand after each day's work, and on a phone from day 5. `route.yml` only watches backend paths, so CI won't cover app changes.

## 12. Filming notes

- **Screen capture:** decide between iOS Screen Recording and a tethered phone through QuickTime, and test it during rehearsal.
- **Permission prompt:** grant location before filming, so it doesn't appear on camera.
- **Daylight and doors:** check mid-November sunset and building door hours before choosing a time.
- **Signing:** an app signed with a free Apple ID expires after 7 days, so rebuild it just before filming.

## 13. Risks

| Risk | Response |
|---|---|
| Live GPS has never run on a phone | Test on day 1; replay is the fallback |
| Live updates may pause when standing still | Door-stop test on day 1; "I've arrived" always works |
| Outdoor turns show about 10–13 m late | "Next:" line; rehearse |
| A landmark sits behind a wall, because it's straight-line nearest | Check the steps used in the video |
| Stepped paths and the main trip haven't been walked | Walk them before filming |
| Xcode project merge conflicts | Use folder-synced groups, and keep signing settings out of commits |
| App killed mid-trip loses the trip, since NAV-2 is deferred | Acceptable for a controlled recording |
| Weather or building hours on filming day | Keep replay ready |

## 14. Visual design

**Source of truth:** the [A2B UX Flow Diagram](https://www.figma.com/design/dL3q8eDGYOGudtxtPdOehU) board in Figma, which has every screen by ID, such as S3 and S4a. The older Figma Make prototype is superseded: it still has the detour preview and fictional rooms. Where the board and this proposal differ on behavior, this proposal wins. Bus and indoor-position screens aren't built in the app.

These values come from the prototype's stylesheet, which the board uses, so the app doesn't need Figma open:

| Token | Value |
|---|---|
| Font | SF Pro (the system font) |
| Blue, soft blue | `#0877EF`, `#EAF4FF` |
| Step banner green, success green | `#15995E`, `#16A066` |
| Text, muted text | `#18212F`, `#667085` |
| Lines, control surface | `#E5E8EC`, `#F3F5F7` |
| Warning, danger | `#8A5A00`, `#C9342F` |
| Map background, path, path edge | `#EDF0EB`, `#FFFFFF`, `#D5DBD7` |
| Screen margin | 18 pt |
| Radius: panel, button, option | 26, 14, 12 pt |
| Step banner | 10 pt from the sides, 18 pt radius, 17 pt bold step text |
| Route time, time left | 40 pt bold, 30 pt bold |
| Main button height | 51 pt on Route, 47 pt on Navigate |

## 15. Usability evidence

The design follows `Usability Test Results.pptx`: four participants ran 17 tasks on the Figma Make prototype. 57 of 68 attempts succeeded, but only 8 of the 17 tasks were completed by every participant. Each problem below comes from the deck's task table or its "Changes to UI/UX Design" slides, numbered here as Change 1–7.

**Findings that shaped the app:**

| Finding | Evidence | Decision in this proposal |
|---|---|---|
| Finding, comparing and choosing routes took too many steps | Tasks 1, 4 and 5: 3/4 each. Task 1 took 4 clicks, against 3 expected | Route is one map with one sheet holding options, explanations and presets (Change 1). Fastest is preselected, so Task 1 needs no preset tap |
| The Preferences screen and "Edit wording" confused people | Task 6: 7 clicks, against 3 expected. Task 7: 2/4 | The sheet keeps two chips and drops the typed-preference flow. The deck's fix of editing the text in place (Change 2) stays in Figma, because there's no backend for typed preferences |
| "Step-free" was overlooked, and "Fewer floor changes" was mistaken for wheelchair access | Task 8: 3/4 | The toggle is called "Wheelchair accessible", and any option that uses a stepped edge says "Not wheelchair accessible" (slide 14). The presets are named Fastest, Balanced and Stay Indoors, so none of them sounds like an accessibility setting |
| "Path blocked" was hidden under "More", and two different "More" buttons showed different things | Task 13: 3/4, 8 clicks against 4 expected | Navigate has one visible "Something wrong?" button, which leads to "Path blocked" and then the step that's blocked (Changes 3 and 6). There's no second menu. Blocked edges draw in red, so it's clear the report took effect |
| "End trip" was hidden in a menu | Task 17: 4 clicks, against 3 expected | "End trip" sits on the Navigate panel itself (Change 3). A single confirmation guards it, because the button is now easy to hit by accident |
| The Directions tab was overlooked | Task 12: 2/4 | No tab. Tapping the step banner expands the remaining steps (Change 5). Outdoor steps also show "Next: Turn left", so the next step can be read without opening anything |
| "Resume directions" read as restarting the trip | Task 16: 3/4, and one participant gave up after 22 clicks | The button on Arrival says "Not here? Continue directions" (Change 4), and it returns to the last step without replanning |
| Participants didn't know how the app knew where they were indoors | Post-test questionnaire | Indoors there's no live dot, only a marker on the last completed step. The card says "Last confirmed: near 1370", and the button says "I'm near 1370", so it's clear that a tap moves the step. Outdoors, "Waiting for GPS" shows when there's no fresh fix. The map draws the real floorplans in place of the prototype's schematic (Change 7) |

**Things that tested well and stay:**

| Task | Result | Kept as |
|---|---|---|
| 3: Identify buildings and floors | 4/4, 0 clicks | Steps name the building and `floorLabel`, such as "GG Brown Laboratory floor 1" |
| 9: Start the recommended route | 4/4 | Go on the Route sheet |
| 11: Identify last confirmed location | 4/4 | "Last confirmed" line on the indoor step card |
| 14: Correct current location | 4/4 | "I'm somewhere else", with rooms and doors |
| 15: Confirm arrival | 4/4 | "I've arrived" on the last step |

**Where this proposal differs from the deck:**

- **Detour preview (Change 6):** the deck shows the detour and its added time before the user confirms it. The app switches at once and shows the change in time as a notice, because rerouting now runs synchronously and Task 13 was already twice the expected clicks. That keeps a report at three taps (Something wrong?, Path blocked, the step), under the 4 clicks expected for Task 13, and still shows the new time.
- **"Help" label:** slide 15 renames "More" to "Help", and the later Change 3 slide uses "Something wrong?". The app follows the later slide, which describes the reason the user is looking for it.
- **Resume after reopening (Task 10, 4/4):** this tested well, but the app doesn't build it, since NAV-2 is deferred and the video is a controlled recording (section 13).
- **Typed preferences (Tasks 6–7):** the deck's fix is shown in Figma only, as above.

## Decided

- **Design source:** the Figma board, with the values in section 14 copied here.
- **"Next:" line:** outdoor steps show "Next: Turn left". There's no distance to the turn, and noisy GPS can still rush or skip a step.
- **Main video:** planned as live GPS, with replay as the fallback. The team films it together after the app is ready, and the video can be finished later than the app.
- **Main start:** (276335, 4685821), replacing the east start.
- **Video length:** 7 minutes at most.
- **Stay Indoors clip:** the video gets a short extra clip, using the trip in section 8. It needs no walking and no app work beyond `--start`.
- **NAV-6 outdoor rule:** covered by a short clip with GG Brown Laboratory as a building destination.
- **"Different door":** built in the app, as part of "I'm somewhere else".
- **Deadline:** one week, so keep the app simple.
- **Ownership:** not assigned for now.

# A2B UI Demo Script

Nov 9, 2026 · The plan for the recorded demo. It follows section 8 of `UI_Implementation_Proposal.md`.

The video shows every feature in the story map (`A2B_User_Experience_Stages.md`), either directly or through the UI that depends on it. It has two parts:

- **The app** (about 4:15): the skeletal product, plus the MVP pieces already built: step-free routing, thin GPS, tap-to-advance indoors and trip exclusions.
- **The Figma prototype** (about 2:30): every remaining MVP and Stretch screen, clicked through on the `Prototype` page of the [A2B UX Flow Diagram](https://www.figma.com/design/dL3q8eDGYOGudtxtPdOehU/A2B-UX-Flow-Diagram?node-id=33-2).

The limit is 7 minutes. The times below come from the app on the simulator. The route hasn't been walked on campus, so don't quote exact times on a live take: nearby starts range from 3:13 to 4:40. Settle where to stand at the rehearsal.

## Before filming

**App:**
- Open `app/A2B/A2B.xcodeproj`. The Run action already uses Release.
- Copy `Signing.example.xcconfig` to `Signing.xcconfig` and fill it in. A free Apple ID's build expires after 7 days, so rebuild just before filming.
- Grant location before filming, so the prompt stays off camera.
- The main trip is live GPS, filmed on campus. `--start 276335,4685821` is the fallback for its start, but nothing moves the outdoor steps after Go, so outdoor walking is always filmed live.
- Launch arguments are in the scheme's Run > Arguments, unticked. A home-screen relaunch loses them and returns to live GPS, so start fixed-start clips from Xcode.

| Argument | Effect |
|---|---|
| `--start x,y` | Fixed start. **Outdoors** on the start screen means this point |
| `--log-walk` | Appends every fix to `Documents/walk-<time>.jsonl`. Get it from Xcode's Devices window |

To test live GPS without walking, use Debug > Simulate Location > Add GPX File and pick `app/A2B/MainTrip.gpx`. To make another from a recorded walk, run `tools/gpx/walk_to_gpx.py` in the `tools/convert` environment.

**Prototype:**
- Open the `Prototype` page, set the device to an iPhone in the Prototype panel, and press **Present**.
- Start from the **A2B Figma-only flows** starting point. Each row on that screen opens one flow, and every flow ends back there.
- Three screens advance on their own after 3–4 s: S4k, S4i, and S4m/S4n in the indoor flow. Wait for them rather than tapping.

## Part 1: The app

### Scene 1: Open and plan (0:00–0:35)

| Do | Say | Shows |
|---|---|---|
| Open the app on **"Where are you starting?"** and tap **Outdoors** | "You start outdoors, using GPS, or indoors, from a room." | Outdoor GPS tracking and deviation (NAV-3): start from GPS; Endpoint resolution and typing (IOPE-1) |
| On Home, pinch into the map, drag it, then tap **Recenter** | "The map is our own: walkways from OpenStreetMap, plus georeferenced floorplans for Dow and GG Brown." | GGBL and Dow graph construction (VCN-1–3); Outdoor walkway network (CX-1) |
| Tap **Where to?** and type "zzz" | "Search covers rooms and buildings. A typo just finds nothing." | Endpoint resolution and typing (IOPE-1): no match |
| Clear it, type "dow 21" and pick **Room 2114** | "Building and room number in either order, matched as you type." | Directory and floor normalization (VCN-4); Endpoint resolution and typing (IOPE-1) |

### Scene 2: Review the route (0:35–1:00)

| Do | Say | Shows |
|---|---|---|
| Route shows **Fastest**: 3:43, 1:48 outside, "Fastest route" | "Fastest gives one route: the baseline." | Route search (IOPE-2); Route metrics and canonical route (IOPE-3); Preset model (RANK-1); Scoring, ranking and fallback (RANK-3/4/6) |
| Tap **Balanced**: two options, "about the same time, 1 min less outside" | "A preference finds genuinely different routes and explains the trade-off." | Alternative route generation (RANK-2); Tradeoff explanation (RANK-5) |
| Note "Not wheelchair accessible" on each option | "Routes say when they aren't step-free." | Step-free routing (IOPE-A1) |
| Tap **Fastest** again, then **Go** | Nothing | Navigation session lifecycle (NAV-1): planned → started |

**Fastest before Go is required.** The 1540 step is only on the Fastest route.

### Scene 3: Outdoors (1:00–1:40, cut down)

| Do | Say | Shows |
|---|---|---|
| Walk, and keep the first GPS step and a turn with its "Next:" line | "Outdoors, GPS moves the steps along." | Outdoor GPS tracking and deviation (NAV-3): tracking |
| Tap the step banner to open the steps list, then close it | "The whole list is one tap away." | Instruction synthesis (IOPE-4) |
| At the door, tap **I'm inside** | "At the door, guidance switches to the floorplan." | Leg switching and static indoor guidance (NAV-4): leg switch |

When rehearsing with the GPX file, tap "I'm inside" within 10 s of the walk ending. Otherwise "Waiting for GPS" appears.

### Scene 4: Indoors, block, reroute, arrive (1:40–3:00)

| Do | Say | Shows |
|---|---|---|
| Tap **I'm near 1332** twice (the label repeats while the step changes), then **I'm near 1370** | "Indoors, you confirm landmarks. The last one you confirmed stays on screen." | Leg switching and static indoor guidance (NAV-4): tap-to-advance |
| On "Turn right toward room 1540", tap **Something wrong? → I'm somewhere else**, show the Rooms and **Different door** lists, then go back | "If you're not where it thinks, pick a room or the door you came in." | Rerouting (IOPE-A3): manual triggers; Leg switching and static indoor guidance (NAV-4): Different door |
| **Path blocked →** "Turn right toward room 1540" | "Report a blocked hallway: it turns red and the route switches at once." The notice reads "Route updated. +1 min" | Trip exclusions (IOPE-A2); Rerouting (IOPE-A3) |
| Tap through. Pause on "Take the connector into Herbert H. Dow Building, floor 2, the same level as GG Brown Laboratory floor 1" | "Crossing buildings, it names the floor and the matching level." | Instruction synthesis (IOPE-4); GGBL and Dow graph construction (VCN-1–3): connector |
| On "Arrive at room 2114", the **last** step, tap **I've arrived** | Nothing | Arrival rules (NAV-6): manual arrival |
| **Not here? Continue directions**, then **I've arrived**, then **Finish trip**. The app returns to "Where are you starting?" | "Arrival can be undone; a trip only counts once you finish it." | Arrival rules (NAV-6): undo; Navigation session lifecycle (NAV-1): ended |

**Undo only from the last step.** Undoing from earlier skips the remaining directions. A report can't be undone either, so after a mistake, end the trip and retake.

### Scene 5: Extra clips (3:00–4:15, about 25 s each)

Each clip starts with **Outdoors** on the start screen.

| Clip | Arguments | Do | Shows |
|---|---|---|---|
| Wheelchair | `--start 276183,4685858` | Room 2114. **Preferences > Wheelchair accessible**: 1:27 becomes 1:56, and "Not wheelchair accessible" disappears | Step-free routing (IOPE-A1) |
| Stay Indoors | `--start 276212,4685980` | Search "ggbl 1010". Tap **Stay Indoors**: the top pick changes from 7:19 with 5:09 outside to 8:04 with 4:25 outside, "+1 min, 1 min less outside" | Preset model (RANK-1); Alternative route generation (RANK-2); Scoring, ranking and fallback (RANK-3/4/6); Tradeoff explanation (RANK-5) |
| Outdoor arrival | None, live on campus, starting about 40 s' walk from GG Brown | Search "gg brown" and pick the building. Tap **Go** and walk to the door: it arrives on its own. Then tap **Not here? Continue directions** | Arrival rules (NAV-6): GPS arrival; Endpoint resolution and typing (IOPE-1): building destination |

## Part 2: The Figma prototype (4:15–6:45)

Say once at the start: "Everything from here is designed in Figma but not built: the rest of the MVP and both stretch goals."

The flows run in trip order. Each row is one flow on the prototype's start screen.

| Time | Flow | Do and point out | Shows |
|---|---|---|---|
| 0:04 | Start screen | Show the MVP and Stretch lists | Nothing |
| 0:08 | **Resume a trip** (MVP) | Home offers "Resume trip · Room 2114 · 2 min remaining" | Session persistence and restore (NAV-2) |
| 0:12 | **North Campus building** (MVP) | Search "fxb": "Francois-Xavier Bagnoud Building · North Campus building · outdoor directions". The route is 2:02, all outdoors, flagged "Step-free not verified near this building". **Go** jumps to arrival: "You reached Francois-Xavier Bagnoud Building" | North Campus building destinations (CX-A2) |
| 0:12 | **BBB and EECS mapped** (MVP) | Search "bbb 16": Room 1670 and Room 1690 in Beyster. The route to Room 1670 runs 5:07 through GG Brown and Dow. **Go** jumps to "Take the connector into Bob and Betty Beyster Building, floor 1" | BBB and EECS graph construction (VCN-A1) |
| 0:10 | **Start off the map** (Stretch) | "You're outside the mapped area": Apple Maps walks you to the map edge, then A2B takes over | Off-network walking leg (CX-A1) |
| 0:10 | **Indoor start estimate** (Stretch) | "Are you near room 1370? Estimated from your motion, compass and the door you came through" | Starting-position estimate, indoor (LOC-4+5); Position evidence (LOC-3); Step and heading estimation (PDR-2+3) |
| 0:10 | **Weather reason** (MVP) | With no preference set, the recommendation explains itself: "Why: Cold today: about the same time, 1 min less outside" | Weather context (WX-1–3); Tradeoff explanation (RANK-5): weather reason |
| 0:15 | **Typed preference** (MVP) | Tap the "In your own words" box, then **Apply Changes**. The route explains "Keeping you indoors:", and the preset buttons stay beside it | Natural-language preferences and lifetime (NLP-1–4); Provider integration and evaluation (NLP-5): fallback; Tradeoff explanation (RANK-5) |
| 0:22 | **Walk or bus** (Stretch) | The bus beats walking: "Why: 7 min faster, 3 min less outside" and "4 min walk, 8 min ride, 3 min walk". Note "Scheduled time. Live bus data is unavailable." Tap **Go**: walk to the Bursley Hall stop. Wait 4 s: "On the bus · 2 stops left" | Transit trip candidates (MM-1+2); Walk vs. bus comparison (MM-3–5); Transit feed (TR-1+4); Stop linking and reliability (TR-2+3); Bus ride tracking (NAV-5) |
| 0:13 | **Off route** (MVP) | GPS sees you leave the route: "OFF ROUTE · Finding a new route from here…". Wait 3 s: the new route brings you back, "Route updated · About the same time" | Outdoor GPS tracking and deviation (NAV-3): deviation; Rerouting (IOPE-A3): automatic reroute |
| 0:12 | **Elevator out** (MVP) | **Something wrong? → Elevator out**: "Avoiding the elevator · +2 min" | Rerouting (IOPE-A3): elevator trigger; Trip exclusions (IOPE-A2): vertical link |
| 0:22 | **Indoor positioning** (Stretch) | The dot follows you indoors, with "Estimated position: near room 2075". Wait 4 s: you walk past the turn, "You missed a turn · Finding a new route from here…". Wait 3 s: the route turns you back. Wait 4 s: "You've arrived · Detected from your indoor position" | Map-constrained tracking (LOC-1+2); Indoor deviation detection (LOC-A1); Automatic indoor arrival (LOC-A2) |

**Sample data:** the FXB route is real map data. FXB isn't in the directory, so the route ends at the nearest walkway point within 40 m of its outline, as CX-A2 specifies. In the BBB flow, the route through GG Brown and Dow is real, but BBB's rooms, its hallway and the last 31 s are sample data until BBB is traced. The start screen labels that flow "(sample data)".

Close with "That's A2B: one route that works across buildings, outdoors and in" (0:00–0:15 of margin).

## Story map coverage

**Direct:** a feature you can see working. **Indirect:** the UI that depends on it is visible, but the feature itself isn't on screen.

| Stage | Feature | Tier | Where | How |
|---|---|---|---|---|
| 0 | VCN-1–3 GGBL and Dow graph construction | Skeletal | App, scenes 1 and 4 | Indirect: floorplans on the map, routes through hallways, the connector step |
| 0 | VCN-4 Directory and floor normalization | Skeletal | App, scene 1 | Indirect: "dow 21" and "ggbl 1010" find rooms; floors are named by label |
| 0 | CX-1 Outdoor walkway network | Skeletal | App, scenes 1 and 3 | Indirect: walkways on the map, the outdoor route to the GG Brown door |
| 0 | VCN-A1 BBB and EECS graph construction | MVP | Prototype, BBB and EECS mapped | Indirect: BBB rooms in search, and the route and connector into BBB (sample data) |
| 0 | CX-A2 North Campus building destinations | MVP | Prototype, North Campus building | Direct: FXB found by search, routed to its nearest walkway, "Step-free not verified" |
| 0 | PDR-1 Sensor logging, replay and ground truth | SG2 | Not shown | See below |
| 1 | NAV-2 Session persistence and restore | MVP | Prototype, Resume a trip | Direct |
| 1 | VCN-5 Packaging and versioning | MVP | Not shown | See below |
| 2 | IOPE-1 Endpoint resolution and typing | Skeletal | App, scenes 1 and 5 | Direct: GPS start, room search, no match, building destination |
| 2 | RANK-1 Preset model | Skeletal | App, scenes 2 and 5 | Direct: presets, and Fastest as baseline only |
| 2 | IOPE-A1 Step-free routing | MVP | App, scenes 2 and 5 | Direct: the wheelchair clip and "Not wheelchair accessible" |
| 2 | NLP-1–4 Natural-language preferences and lifetime | MVP | Prototype, Typed preference | Direct: "Keeping you indoors:" |
| 2 | NLP-5 Provider integration and evaluation | MVP | Prototype, Typed preference | Indirect: the preset buttons stay as the fallback |
| 2 | LOC-4+5 Starting-position estimate (indoor) | SG2 | Prototype, Indoor start estimate | Direct: "Are you near room 1370?" with confirmation |
| 3 | IOPE-2 Route search | Skeletal | App, scene 2 | Indirect: the route line |
| 3 | IOPE-3 Route metrics and canonical route | Skeletal | App, scene 2 | Direct: total time and time outside |
| 3 | IOPE-4 Instruction synthesis | Skeletal | App, scenes 3 and 4 | Direct: step text, the steps list, the connector sentence |
| 3 | RANK-2 Alternative route generation | Skeletal | App, scenes 2 and 5 | Direct: Balanced and Stay Indoors options |
| 3 | RANK-3, 4, 6 Scoring, ranking and fallback | Skeletal | App, scenes 2 and 5 | Direct: option order, the top pick, Fastest alone |
| 3 | RANK-5 Tradeoff explanation | Skeletal | App, scene 2; prototype | Direct: "about the same time, 1 min less outside", plus the weather and typed prefixes |
| 3 | WX-1–3 Weather context | MVP | Prototype, Weather reason | Direct: "Cold today:" |
| 3 | CX-A1 Off-network walking leg | SG1 | Prototype, Start off the map | Direct |
| 3 | TR-1+4 Transit feed | SG1 | Prototype, Walk or bus | Indirect: bus times, and the fallback to scheduled times |
| 3 | TR-2+3 Stop linking and reliability | SG1 | Prototype, Walk or bus | Indirect: the Bursley Hall stop, "Live bus data is unavailable" |
| 3 | MM-1+2 Transit trip candidates | SG1 | Prototype, Walk or bus | Direct: walk, ride, walk times |
| 3 | MM-3–5 Walk vs. bus comparison | SG1 | Prototype, Walk or bus | Direct: "7 min faster, 3 min less outside" |
| 4 | NAV-1 Navigation session lifecycle | Skeletal | App, scenes 2 and 4 | Direct: Go, steps, arrive, undo, finish |
| 4 | IOPE-A3 Rerouting | Skeletal | App, scene 4; prototype | Direct: Path blocked, I'm somewhere else, Different door, Elevator out, automatic reroute |
| 4 | NAV-3 Outdoor GPS tracking and deviation | MVP | App, scenes 1 and 3; prototype, Off route | Direct: the GPS start and GPS steps; deviation in Figma |
| 4 | NAV-4 Leg switching and static indoor guidance | MVP | App, scenes 3 and 4 | Direct: I'm inside, tap-to-advance, floor labels, Different door |
| 4 | IOPE-A2 Trip exclusions | MVP | App, scene 4; prototype, Elevator out | Direct: the blocked hallway in red |
| 4 | NAV-5 Bus ride tracking | SG1 | Prototype, Walk or bus | Direct: boarding after 4 s, "2 stops left" |
| 4 | PDR-2+3 Step and heading estimation | SG2 | Prototype, Indoor start estimate and Indoor positioning | Indirect: "estimated from your motion, compass" and the moving dot |
| 4 | PDR-4 Level-change evidence | SG2 | Not shown | See below |
| 4 | LOC-1+2 Map-constrained tracking | SG2 | Prototype, Indoor positioning | Direct: the estimated position along the hallway |
| 4 | LOC-3 Position evidence | SG2 | Prototype, Indoor start estimate | Indirect: "the door you came through" |
| 4 | LOC-A1 Indoor deviation detection | SG2 | Prototype, Indoor positioning | Direct: "You missed a turn" and its reroute |
| 5 | NAV-6 Arrival rules | Skeletal | App, scenes 4 and 5 | Direct: "I've arrived", undo, automatic outdoor arrival |
| 5 | LOC-A2 Automatic indoor arrival | SG2 | Prototype, Indoor positioning | Direct: "Detected from your indoor position" |

That is 36 of the 39 features: all 14 skeletal, 10 of 11 MVP, all 6 of SG1, and 6 of 8 SG2.

### Not shown

None of these three has a screen of its own, and the video doesn't pretend otherwise. To cover them, say one line over the matching moment.

| Feature | Why there's nothing to film | Optional line |
|---|---|---|
| VCN-5 Packaging and versioning | Works behind the scenes, with nothing visible when it succeeds | Over scene 1: "The map ships in the app as one checked package." |
| PDR-1 Sensor logging, replay and ground truth | A team tool by design, with no user screen | Over the indoor positioning flow: "Positioning is tuned on recorded walks." |
| PDR-4 Level-change evidence | No mockup changes floors | None, or add a floor-change screen to the indoor flow |

## Time budget

| Part | Time |
|---|---|
| Scenes 1–2: open, plan, review | 1:00 |
| Scene 3: outdoors | 0:40 |
| Scene 4: indoors through finish | 1:20 |
| Scene 5: three extra clips | 1:15 |
| Part 2: prototype | 2:30 |
| Margin and close | 0:15 |
| **Total** | **7:00** |

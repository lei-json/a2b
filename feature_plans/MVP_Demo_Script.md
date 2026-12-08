# A2B MVP Demo Script

Dec 7, 2026 · The plan for the recorded MVP demo. It replaces `UI_Demo_Script.md`, which covered the skeletal product and the Figma prototype.

The video shows only the MVP features in the story map (`A2B_User_Experience_Stages.md`). Skeletal features appear only because the MVP screens use them, such as the route line, the step text and "I've arrived". Don't narrate them. Stretch features are not shown.

It has two parts, both in the app:

- **The main trip** (about 4:25): live GPS on a phone, on campus, on a simulated rainy day, from outside GG Brown to Room 1670 in Beyster.
- **Three short clips** (about 1:50): wheelchair routing, a typed preference, and a North Campus building, each from a fixed start.

Target length is about 6:30, under the 7-minute limit. The times below come from the app's route model, not a walk. The route hasn't been walked on campus, so don't quote exact times on a live take. Settle where to stand at the rehearsal.

## Before filming

**App:**
- Open `app/A2B/A2B.xcodeproj`. The Run action already uses Release.
- Copy `Signing.example.xcconfig` to `Signing.xcconfig` and fill it in. A free Apple ID's build expires after 7 days, so rebuild just before filming.
- The build must include the North Campus building work (CX-A2). Clip 3 depends on it.
- Grant location before filming, so the prompt stays off camera.
- Launch arguments are in the scheme's Run > Arguments, unticked. A home-screen relaunch loses them, so start each take from Xcode.

| Argument | Effect |
|---|---|
| `--rain` | Fake weather: a fresh, moderate-rain reading (12 °C, discomfort 0.6) replaces the National Weather Service reading. It lasts until the app is killed |
| `--start x,y` | Fixed start. **Outdoors** on the start screen means this point |
| `--log-walk` | Appends every fix to `Documents/walk-<time>.jsonl`. Get it from Xcode's Devices window |

**Fake rain:** discomfort 0.6 is above the 0.5 weather threshold, so with no preference set the app finds alternatives, scores them with Balanced weights and starts the explanation with "Rain now:". Without `--rain` the app uses the real Ann Arbor reading, so a dry day shows Fastest alone.

**Main trip launch:** tick only `--rain`, run on the phone from Xcode, then unplug. The argument stays until the app is killed. Scene 4 kills the app on purpose, which drops `--rain`, but by then the trip's route is saved.

**Where to stand:** at the scheme's demo start, `276339.9,4685831.3`, on the walkway between GG Brown and EECS. Check on the Home map at the rehearsal that the start dot is on the path and not inside an outline.

To rehearse without walking, use Debug > Simulate Location > Add GPX File in the simulator. `MainTrip.gpx` follows the old Dow 2114 route, so make a BBB 1670 track from a recorded walk with `tools/gpx/walk_to_gpx.py` in the `tools/convert` environment.

## Part 1: The main trip, live on campus

### Scene 1: Open and start from GPS (0:00–0:30)

| Do | Say | Shows |
|---|---|---|
| Open on **"Where are you starting?"** | "Before anything else, packaging and versioning makes sure the map is safe to use. It ships as one package with a complete manifest, and at launch a bad checksum or a newer schema is refused safely, never a crash." | Packaging and versioning (VCN-5): verbal only |
| Tap **Outdoors**. Home shows "From: Current location" | "I'm starting outdoors, so outdoor GPS tracking takes over. An accurate fix outside any building snaps to the nearest walkway, and anything less accurate asks you for a classroom instead." | Outdoor GPS tracking and deviation (NAV-3): GPS start |

### Scene 2: Plan in the rain (0:30–1:20)

| Do | Say | Shows |
|---|---|---|
| Tap **Where to?**, type "bbb 16" and pick **Room 1670** | "Room 1670 is in Beyster, which our BBB and EECS graph construction added to the map, inside and out, with connectors to Dow and GG Brown. Every public room in all four buildings can now reach every other." | BBB and EECS graph construction (VCN-A1) |
| The route screen opens with two options. **Recommended**, 4:59, 1:18 outside, is selected. The Why line reads "Why: Rain now: +1 min, 1 min less outside". The other option is **Fastest**, 4:27, 2:16 outside | "It's raining, and even though I haven't set a preference, weather context notices. A fresh reading this bad is enough for A2B to offer alternatives, put the one with a minute less outside first, and tell me why. If the weather service is down, I still get the fastest route, without waiting." | Weather context (WX-1–3) |
| Tap **Fastest**: one route, 4:27. Tap **Balanced** to bring the options back | "Choosing Fastest yourself always wins over the weather." | Weather context (WX-1–3): explicit Fastest blocks the trigger |
| Keep **Recommended** and tap **Go** | Nothing | Nothing new |

If the screen shows Fastest alone, the rain didn't load: check that `--rain` was ticked and relaunch from Xcode.

### Scene 3: Outdoors (1:20–2:30, cut down)

| Do | Say | Shows |
|---|---|---|
| Walk and keep the first GPS step and its "Next:" line | "Outdoors, GPS moves the steps along." | Outdoor GPS tracking and deviation (NAV-3): tracking |
| Lock the phone, walk on, then unlock: the step has moved on | "Thanks to session persistence, tracking keeps going even with the phone locked, using only 'While Using' location permission." | Session persistence and restore (NAV-2): background tracking |
| At a junction, walk the wrong way about 20 m and wait about 10 s. The off-route banner shows, then the notice reads "Route updated" | "Now I'll take a wrong turn. The deviation check in outdoor GPS tracking waits until I'm more than 15 metres off the route for about 10 seconds, then reroutes once from where I am. Staying on the path, or walking through a building, never triggers it." | Outdoor GPS tracking and deviation (NAV-3): deviation |
| Walk to the door. The panel switches to the floorplan on its own | "Leg switching splits the route into outdoor and indoor legs, so reaching the route's own door switches to the floorplan exactly once, while passing other doors doesn't. If it ever misses, 'I'm inside' and 'I'm outside' always work." | Leg switching and static indoor guidance (NAV-4): automatic switch |

If the switch doesn't happen within about 10 s of reaching the door, tap **I'm inside** and say "or you can tell it yourself." Indoors, GPS never moves the steps.

The off-route reroute can bring you back the way you came. Pick the junction at the rehearsal so the new route still enters the same door.

### Scene 4: Indoors, resume, block, arrive (2:30–4:25)

| Do | Say | Shows |
|---|---|---|
| Tap **I'm near …** for two steps. Point at the floor label and "Last confirmed: near …" | "Inside, static indoor guidance has me confirm landmarks one step at a time. Steps never skip, and the floorplan always shows the floor of the current step." | Leg switching and static indoor guidance (NAV-4): tap-to-advance, floor |
| Swipe the app away. Reopen it from the home screen. Home shows **Resume trip · Room 1670 · N min remaining**. Tap it: the same step is back | "Say I close the app mid-trip. Session restore saved the trip, so within two hours I pick up right where I left off. Older trips are ended, never restored." | Session persistence and restore (NAV-2): restore |
| **Something wrong? → Path blocked**, then pick an upcoming hallway step. The blocked hallway turns red and the notice reads "Route updated" with the time change | "This hallway is blocked, so I'll report it. Trip exclusions switches the route at once, never uses that hallway again on this trip, and forgets it when the trip ends." | Trip exclusions (IOPE-A2) |
| Tap through. Pause on "Take the connector into Bob and Betty Beyster Building, floor …" | "That connector into Beyster is part of the new BBB and EECS map." | BBB and EECS graph construction (VCN-A1): connector |
| On "Arrive at room 1670", tap **I've arrived**, then **Finish trip** | Nothing | Nothing new |

**Resume before blocking.** The resume and the block are both checked separately, but not together, so keep this order. After a mistake, end the trip and retake.

**Pick the blocked step at the rehearsal.** It must have a detour. Blocking the only connector into BBB keeps the old route and asks where you are, which is correct but off script.

## Part 2: Short clips (4:25–6:15)

The wheelchair and North Campus clips take about 30 s each, the typed-preference clip about 50 s. Each clip starts from Xcode with only `--start 276339.9,4685831.3` ticked, then **Outdoors** on the start screen. The simulator is fine. Leave `--rain` off, or the weather options get in the way.

| Clip | Do | Say | Shows |
|---|---|---|---|
| Wheelchair | Search "dow 2114" and pick **Room 2114**: 3:50, "Not wheelchair accessible". **Preferences → Wheelchair accessible**: 4:21, 1:18 outside, "Wheelchair accessible", and the button reads "Preferences · Wheelchair accessible" | "Turning on wheelchair access switches on step-free routing, so no route uses a stair or a step. Step-free on its own still gives one route, and if none exists, it says so instead of quietly falling back." | Step-free routing (IOPE-A1) |
| Typed preference | Room 2114 again. **Preferences**, type "Keep me indoors, I'm carrying a model" and tap **Apply Changes**. "Reading your preference" shows, then the route changes and the Why line starts "Keeping you indoors:" | "With natural-language preferences, I can say what I want in my own words. The language model turns it into a valid preference, and the route names what it applied." | Natural-language preferences and lifetime (NLP-1–4) |
| | Type "purple" and apply: "Preference unchanged. You can use the preset buttons." The Why line still starts "Keeping you indoors:" | "If the text makes no sense, it's ignored. It never asks a follow-up question, and it never changes where you're going." | Natural-language preferences and lifetime (NLP-1–4): ignore, no clarifying question |
| | Turn off Wi-Fi. Type "Prefer walking outside" and apply: the same message, and the Why line still starts "Keeping you indoors:". Tap **Fastest**: one route. Turn Wi-Fi back on | "Our provider integration plans for failure too. If the language model fails, times out or there's no network, my last preference stays and the preset buttons still work. And requests never include my location or who I am." | Provider integration and evaluation (NLP-5): failure keeps the preference, presets work |
| North Campus building | **Back to Home**. Search "fxb" and pick **Francois-Xavier Bagnoud Building**: 1:54, all outside. Point at the Preferences button: "Keeping you indoors" is gone. Turn on **Wheelchair accessible**: "Accessible entrance not verified" | "Notice the typed preference is gone, because it lasts for this trip only. With North Campus building destinations, any building on North Campus is now a destination, even without indoor maps, routed to a point within 40 metres of it. Where step-free access hasn't been verified, it says so." | Natural-language preferences and lifetime (NLP-1–4): lifetime; North Campus building destinations (CX-A2) |

**Typed preference timing:** the reply takes a few seconds and the result depends on the language model, so don't quote its route time. Rehearse the exact sentences. Wi-Fi off means the Mac's Wi-Fi on the simulator, or airplane mode on the phone.

Close with "That's the A2B MVP: weather-aware routes across four connected buildings, outdoors and in" (0:00–0:15 of margin).

## Story map coverage (MVP only)

| Stage | Feature | Where | How |
|---|---|---|---|
| 0 | VCN-A1 BBB and EECS graph construction | Main trip, scenes 2 and 4 | Indirect: "bbb 16" finds Room 1670, the route through the buildings, the connector into Beyster |
| 0 | CX-A2 North Campus building destinations | Clip 3 | Direct: FXB found, routed outdoors, "Accessible entrance not verified" |
| 1 | NAV-2 Session persistence and restore | Main trip, scenes 3 and 4 | Direct: tracking with the phone locked, the Resume trip row |
| 1 | VCN-5 Packaging and versioning | Main trip, scene 1 | Verbal only: nothing is visible when the package passes its checks |
| 2 | IOPE-A1 Step-free routing | Clip 1 | Direct: stairs gone, one route only |
| 2 | NLP-1–4 Natural-language preferences and lifetime | Clips 2 and 3 | Direct: "Keeping you indoors:", "purple" ignored with no clarifying question, gone on the next trip |
| 2 | NLP-5 Provider integration and evaluation | Clip 2 | Direct: with Wi-Fi off, the preference stays and Fastest still works |
| 3 | WX-1–3 Weather context | Main trip, scene 2 | Direct: "Rain now:" with no preference set, and Fastest blocking it |
| 4 | NAV-3 Outdoor GPS tracking and deviation | Main trip, scenes 1 and 3 | Direct: GPS start, GPS steps, off-route reroute |
| 4 | NAV-4 Leg switching and static indoor guidance | Main trip, scenes 3 and 4 | Direct: automatic switch at the door, tap-to-advance, floor labels; "I'm inside" named as the override |
| 4 | IOPE-A2 Trip exclusions | Main trip, scene 4 | Direct: the blocked hallway in red |

That is all 11 MVP features: 10 on screen, and packaging and versioning (VCN-5) said aloud over scene 1, because nothing is visible when it works.

## Time budget

| Part | Time |
|---|---|
| Scenes 1–2: start, plan in the rain | 1:20 |
| Scene 3: outdoors | 1:10 |
| Scene 4: indoors through finish | 1:55 |
| Part 2: three clips | 1:50 |
| Margin and close | 0:15 |
| **Total** | **6:30** |

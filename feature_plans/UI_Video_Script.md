# A2B Native UI: Video Script

Follows section 8 of `UI_Implementation_Proposal.md`. The times below come from the app on the simulator. The route is untested on campus, so settle where to stand at the rehearsal, and don't quote exact times for a live take: nearby starts range from 3:13 to 4:40.

## Setup

- Open `app/A2B/A2B.xcodeproj`. The Run action already uses Release.
- Copy `Signing.example.xcconfig` to `Signing.xcconfig` and fill it in. A free Apple ID's build expires after 7 days, so rebuild just before filming.
- Grant location before filming, so the prompt stays off camera.
- Launch arguments are in the scheme's Run > Arguments, unticked. A home-screen relaunch loses them and returns to live GPS, so start replay clips from Xcode.

| Argument | Effect |
|---|---|
| `--start x,y` | Fixed start, with replay from Go |
| `--walk name` | Replays `Documents/name.jsonl` instead of a simulated walk |
| `--log-walk` | Appends every fix to `Documents/walk-<time>.jsonl`. Get it from Xcode's Devices window |

To test live GPS without walking, use Debug > Simulate Location > Add GPX File and pick `app/A2B/MainTrip.gpx`. To make another from a recorded walk, run `tools/gpx/walk_to_gpx.py` in the `tools/convert` environment.

## Main trip: (276335, 4685821) → Room 2114

Live GPS, with `--start 276335,4685821` as the fallback.

1. **Start screen:** tap **Outdoors**. Under `--start`, this means the fixed start point. Then tap "Where to?" on Home.
2. **Search:** type "zzz" to show "No matching rooms", then "dow 21", and pick Room 2114.
3. **Route:** Fastest shows one route (3:43, 1:48 outside).
4. Tap **Balanced** to show two options, with "about the same time, 1 min less outside".
5. **Go back to Fastest before Go.** The 1540 step is only on this route.
6. **Outdoors:** film the first GPS step and a turn with its "Next:" line, then tap **I'm inside**.
7. **Indoors:** tap "I'm near 1332" twice, since the label repeats while the step text changes, then "I'm near 1370", to reach **"Turn right toward room 1540"**.
8. **Something wrong? → Path blocked →** "Turn right toward room 1540". The hallway turns red, and the notice reads "Route updated. +1 min".
9. Tap through. The connector step reads "the same level as GG Brown Laboratory floor 1".
10. On "Arrive at room 2114", the **last** step, tap **I've arrived**. Undoing from any earlier step skips the remaining directions.
11. **Not here? Continue directions**, then **I've arrived** again, then **Finish trip**. The app returns to the start screen.

On a replay take, tap "I'm inside" within 10 s of the walk ending, because the screen shows "Waiting for GPS" once fixes stop.

**A mistake on camera:** a report can't be undone and lasts for the trip. End the trip and retake.

## Extra clips, about 20 s each

Each clip starts with **Outdoors** on the start screen.

| Clip | Arguments | Destination | What to show |
|---|---|---|---|
| Wheelchair | `--start 276183,4685858` | Room 2114 | Preferences > Wheelchair accessible: 1:27 becomes 1:56, and "Not wheelchair accessible" goes away |
| Stay Indoors | `--start 276212,4685980` | Room 1010 (GG Brown) | Stay Indoors changes the top pick from 7:19 with 5:09 outside to 8:04 with 4:25 outside |
| Outdoor arrival | `--start 276183,4685848` | GG Brown Laboratory | Go, then automatic arrival at the door after about 0:39, then "Not here? Continue directions" |

Search "ggbl 1010" for the Stay Indoors room.

## Figma only

"Elevator out", since the map has no elevators, plus every MVP and stretch screen. They come from the UX flow board.

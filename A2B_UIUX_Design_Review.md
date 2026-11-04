# A2B UI/UX plan: technical review

Review of `A2B_UIUX_Design_Implementation.html`, November 4, 2026.

**Verdict: the plan's evidence is accurate, but it isn't ready to build from.** Its engine assumptions are wrong in several places, and its three team decisions create hazards it doesn't cover. The worst is that a false arrival can silently end a trip.

**What I checked:** the StoryMap, E-DA, proposal, deck, engine source, `build/a2b_map.sqlite` and the Figma captures embedded in the doc.

**What I didn't check:** the videos, the live prototype, and `output.pdf` beyond the crops in the doc. Exhibit E-J isn't in the repo. Where I say "the doc is silent", I searched its text for that topic.

## A. Wrong assumptions about the engine

1. **More than two session transitions are missing.** End trip also throws from `deviated` and `rerouting`, and S4 is on screen in both (`app/RouteFinder/Sources/RouteFinder/NavigationSession.swift:164-172`). Manual "I've arrived" throws from `deviated` and `paused`, though NAV-6 says it always works.
2. **GPS can't advance steps.** The state table says it does, but `advanceStep` only works in `started` with positioning off (`NavigationSession.swift:88-91`). Nothing moves `stepIndex` during `tracking`.
3. **Reroutes keep the old step index.** `rerouteSucceeded` never resets `stepIndex` (`NavigationSession.swift:118-125`), though the proposal restarts at step one. After a detour S4 shows the wrong step, or an index past the end.
4. **"NavigationSession exists" overstates what's there.**
   - It has no destination, constraints, exclusions, last-confirmed place, `end_reason`, `timed_out` or `replaced`, and isn't `Codable`.
   - The plan says to store exclusions on the session and save it in SwiftData.
   - `options` is fixed at init, so re-ranking on S3 makes `selectOption` throw unless you rebuild the session and lose its log.
5. **The green "RANK-2–4, 6" box is wrong.** The package has no scoring, discomfort, dominance removal, budget or modifiers. `rankedRoutes` returns the baseline first, so "Recommended · More indoors" can't happen yet.
6. **IOPE-3 is mostly missing too.** Legs exist only as a session enum, and there's no route record. `RouteMetrics` has no stair or step-free data, which R1 needs. None of this is in the build order.
7. **Results while typing won't work.** `resolve(text:)` matches exact keys only (`app/RouteFinder/Sources/RouteFinder/EndpointResolver.swift:65-83`), so "EECS 10" returns `.notFound`. It also searches rooms only, not the entrances and checkpoints that SH-Start and SH-Loc list.
8. **MapKit can't draw routes yet.** `app/RouteFinder/Sources/RouteFinder/MapCoordinates.swift` converts lat/lon to UTM, but nothing converts back.
9. **Indoor GPS requirements contradict each other.**
   - `positioningRuns` is false indoors, but NAV-4 needs GPS to detect leaving a building or using a different door.
   - If GPS stops, a locked phone gets suspended. After 2 minutes in a pocket, the student lands on S1 and must resume.
10. **The SG2 "hooks already exist" claim is false.** Below 0.8 confidence, `indoorPosition` throws and `advanceStep` refuses. Changing leg goes through `advanceLeg`, which resets the step. So "any doubt returns to the button" has no code path.
11. **The state table is inconsistent.**
    - `rerouting` shows S5, but S5 computes the detour before `requestReroute`, so it appears in `started` or `tracking`.
    - GPS or arrival events while SH3 or S5 is open are undefined.
    - A killed app restores as `tracking` or `arrived`, while `resume()` only accepts `paused`.

## B. Consequences of the three team decisions

These accept the decisions and flag what they cause.

12. **R12 can end a trip silently.** Outdoor arrival fires while the phone is pocketed, and "end on background" closes the session at once. The student never sees S6, can't use **Not here?**, and a false arrival seeds the next start.
    - Keep `arrived` through backgrounding.
    - End it on Finish, on a new trip, or after a timeout.
    - Restore into S6, and add a local notification.
13. **The undo window is too short indoors.** Tap arrive, reply to a text, walk on, and the undo is gone. That is the T16 scenario. S6 also has no way to start a new trip, so that end condition can't occur from it.
14. **Outdoor students can get stuck after an undo.** The rule re-arms only after leaving the 15 m radius, and the plan hides the button outdoors. NAV-6 and the proposal both require a manual "I've arrived", but SH4 doesn't list one.
15. **R7: Figma's hints promise things the schema can't do.** "Avoid Dow", "Take me to EECS via Dow" and "Prefer walking outside" have no fields in proposal 4.7.2. With no clarifying question, they get silently misread or dropped. "Take me to…" also invites destination input, which the model must never touch.
16. **R7: accessibility typed as text is the dangerous misread.** "I use a wheelchair" or "no stairs" can only map to `fewer_floor_changes`, the exact confusion T8 found. Use a fixed keyword check that points to the toggle. It isn't a clarifying question.
17. **R7: the Why line can't catch every misread.** It says nothing useful in these cases:
    - The reading produces the same route.
    - The text is ignored.
    - A provider failure keeps the old preference while the field shows the new text.
    - The sheet stays open over it (does **Update route** close the sheet?).
18. **A preference can't be removed.** Proposal rule 6 keeps the previous preference when the reply is empty, and deleting the text is undefined. Add an explicit clear behavior.
19. **Why-line copy is undefined in common cases.**
    - Baseline only: Figma's "Balances time, weather, and your preferences" is false, and RANK-5 has nothing to compare against.
    - Weather and typed prefixes together.
    - Figma's "No fully indoor route" warning, which has no template.
    - E-DA's one-sentence conflict explanation, which the plan drops.
20. **Fastest conflicts across sources.** The plan says baseline-only matches the prototype, but its own "After Fastest" capture shows two options. The weather block depends on a "Fastest tap", but presets are hidden while online, so that tap doesn't exist. `rankedRoutes` also lets `weatherTriggered` override `.fastest` unless the caller guards it.
21. **R13's "trip" boundary is undefined.** If S3b's **Change destination** clears Wheelchair, the retry silently shows a stairs route. Clear it only when a started session ends.

## C. Safety and accessibility

22. **"Wheelchair accessible" overclaims more than the "ramps and elevators" line the plan flagged.**
    - The filter is `step_free`.
    - `min_clear_width_m` is NULL on all 734 edges.
    - No UI sets `minWidthM`.
    - The proposal's "width not surveyed" marking is missing.
    - The accessibility survey (open question 7) is unresolved.
    - Keep the findable name, but state what was actually checked.
23. **R1 is binary, so no label reads as "accessible".** It needs three states: not accessible, not verified, and width not surveyed.
24. **S3b is a dead end, and this isn't in the register.** Figma offers Change start, Change destination and Back to Home, with no Preferences. E-DA requires **Edit preferences**, and the proposal requires an explicit relax option. The engine already returns which constraint to relax.
25. **"Keep current trip" leaves the student on a route they reported blocked.**
    - IOPE-A2 says replace at once and never reuse the path, but the plan says declining leaves the session untouched. Is the exclusion kept or dropped?
    - `.blockedByExclusions` has no screen.
    - "Choose another segment" has no button.
    - A 60 s hold means little on a manual indoor leg.
26. **Wheelchair can't be changed mid-trip.** The doc defines no path to it from S4.

## D. Missing flows and states

27. **There's no back step, and location permission never appears in the doc.** R4 makes tapping constant, so a mis-tap needs recovery. Proposal 4.6.9 defines `previousIndoorStep`, but neither the engine nor the plan has it.
28. **Hiding the outdoor button creates a dead end.** No 20 m fix means staying in `started` with no control. This covers denied permission, Precise Location off, location turned off mid-trip and poor GPS. The proposal requires tap-to-advance as the fallback.
29. **Permission timing contradicts the proposal.** S1 and S3 need a fix before Go, but the proposal asks at first trip start and promises no sensors before `start`. There's also no state for the 10 s wait.
30. **Starting from a classroom is underdesigned.**
    - The StoryMap names it as one of two start types, yet Figma lists only doors and lobbies, with no room search across 234 rooms.
    - There's no way back to current location.
    - The "2 taps" path applies only to GPS starts.
    - Off-network starts, and fixes within 10 m of a building (likely on many sidewalks), have no design.
31. **Engine outcomes have no screen.** These are `samePlace`, `privateAccessOnly` (14 private rooms), `unresolvedEndpoint`, `.ambiguous` and `.selectRoom`. Resolver messages also leak diagnostics such as "map zone 17N". For `destinationReached`, the StoryMap says go to arrival, while the proposal says stay on the old route indoors.
32. **"Which segment is blocked?" doesn't map to exclusions.** Merged steps span several edges, so which ones get excluded? The plan also doesn't cover a student standing on the blocked step, or using a GPS origin outdoors. Exclusions must persist by stable keys per the proposal, while the engine takes edge IDs.
33. **Resume gaps.**
    - The card has no decline, though the proposal ends the trip on "no".
    - Age checks run on launch, not on return from suspension.
    - The changed-package re-plan has no defined origin or dropped-exclusion notice.
    - `replaced` is never set.
34. **Nothing guides a locked phone.** The StoryMap promises locked-phone guidance, but the doc has no notifications or haptics for reroutes, leg switches or arrival.
35. **"Last confirmed by you" can be false.** GPS starts and automatic entrance switches were never confirmed. Its row on outdoor legs and its chevron's target are also undefined.
36. **Text drafts are still lost on close.** R6 fixes this for the toggle only. In-flight model replies during toggles, sheet close or Go are also undefined, and so is weather arriving after the baseline and reshuffling options.
37. **The core feature is now hidden.** S3 gives no hint that options exist, and reaching them takes typing plus a network connection. T4 and T5 went from 2 taps to several, yet the retest treats this as a "new baseline". The deck only removed preset suggestions from the clarification, so consider visible presets while online.

## E. The map data can't support this UI yet

38. **No names exist.** That covers 0 of 234 room display names, 0 of 257 corridor names, and all entrances and connectors. "I'm at GGBL lobby" can't be generated, and E-DA bans a generic "I'm here". IOPE-4 needs a naming fallback, and without one, IDs like `GGBL-E-SOUTH-1` could reach the UI.
39. **There's nothing vertical.** `vertical_links` is empty, with two floors at one level. Floor sequences, Elevator out and floor switching can't be exercised yet. Those two floors are also the only buildings, so every EECS example and T1 wait for week 8.
40. **Don't show "level".** Dow floor 2 and GGBL floor 1 are both level 2, so showing the level would mislabel GGBL 1 as "Level 2". Display `floors.label`.
41. **Floorplan questions are open.** These include bundling permission (open question 6, more pressing with outside testers), dark-mode images, zoom and orientation, stair-step floor choice, and the S3 floor control the plan removed.

## F. Conflicts between sources the plan didn't flag

42. **Floorplans:** the proposal puts them in skeletal, while the plan puts them in MVP.
43. **The conflict rule has no threshold.** T17 passed 4/4, yet a red End trip sits beside the ETA, which competes with E-DA's single dominant action. The removed sheet's T4 and T5 hit expected clicks. Define what counts as "shows failure".
44. **Copy and thresholds disagree.** "No extra time" conflicts with RANK-5's "about the same time". Off-route is 15 m in one place and 25 m in proposal 4.6.9. The proposal still says "I'm here" at lines 1573 and 1639.
45. **The byline is stale.** It says StoryMap rev. Oct 29, but the file has a Nov 4 revision.
46. **The amendments aren't shared yet.** The StoryMap and proposal are uncommitted, and E-DA, the deck, the PDF and this plan are untracked. The "E-DB is `output.pdf`" assumption is also still unverified.
47. **WeatherKit is drawn as chosen, but the provider is still open.** The language model is drawn directly on the app, while the proposal requires a key-holding relay, spending cap and first-use disclosure. None of those three appear in the doc. The "Walking" chip also looks tappable with only one mode.

## G. Evidence and retest

48. **Failures may cluster.** T1, T2, T4, T5 and T8 are all 3/4, possibly the same participant. The deck has no per-person breakdown, so check the recordings before treating these as separate evidence.
49. **Removing Plan Trip rests on one extra click.** It also removed the visible origin step before E-DA's "understand the origin" criterion was ever tested.
50. **Clicks are the wrong measure.** They exclude typing, time and wrong-path errors, and R4's burden is exactly what they miss. Add time on task and errors.
51. **"First working build" can't run this retest.** Skeletal has no text input, Wheelchair, blocked flow or GPS. Real text-model behavior also needs the real model.
52. **The retest table has gaps.**
    - No row covers forgetting Wheelchair, though Decision R13 promises to watch for it.
    - Nothing covers stale reroute starts, no-GPS starts, accidental End trip, or T2, T9–T11, T14 and T17, despite "same tasks".
53. **Participants and setting need decisions.** Use new participants to avoid learning effects. Run it walking in the buildings, since R4, R5 and NAV-4 can't be judged otherwise. Include a wheelchair user or Services for Students with Disabilities. Outside testers on TestFlight need about a week of Beta App Review, unless you use team phones.

## H. Build plan and document

54. **There are no owners or dates.** November 4 is week 4, skeletal is due about Nov 20, and MVP freezes about Dec 11 with Thanksgiving in between. The skeletal list omits SH-Start, though every skeletal trip needs it because there's no GPS. It also omits the IOPE-3 and RANK-3, 4 and 6 work and place naming.
55. **Smaller UI gaps.**
    - R14 covers light mode only, though the plan follows system appearance.
    - Which detent holds Go at large Dynamic Type sizes?
    - Map VoiceOver behavior is undefined.
    - ETAs assume walking speed even with Wheelchair on.
    - Steps in the expanded banner shouldn't look tappable.
56. **Diagram errors.** The stretch diagrams use green, which the key defines as "exists", for unbuilt things. The bus legs also need a `Leg` case the engine lacks. SG2 has no hysteresis, so the button can flicker in and out at 0.8.

## What checked out

- All deck numbers (57/68, 8/17 and the task table).
- The R11 finding as far as it goes, and the `reroute` candidate approach.
- R14's two replacement contrast ratios.
- The StoryMap amendments the plan lists.

## Open decisions

1. **When does an arrived trip end?** Recommendation: Finish, a new trip or a timeout, never backgrounding. This closes the worst hazard (#12).
2. **Should Wheelchair last beyond one trip?** Recommendation: revisit this before outside testing. A wheelchair user would see a non-compliant route first on every trip, and a single retest session won't reveal that. At minimum, fix #21.
3. **Should presets be visible while online?** Recommendation: yes (#37), since the proposal leaves it as a UI decision and it keeps the core feature discoverable.
4. **Should GPS run for the whole trip, including indoors?** Recommendation: yes (#9). It's the only way NAV-4's switching works, and it reduces suspensions.
5. **What should the accessibility toggle promise?** Recommendation: keep the label with a subtitle stating what was checked, and decide on `minWidthM` (#22).

Before any screen work, fix #1–5 in the engine and add a place-naming rule.

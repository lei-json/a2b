# UI/UX Prerequisites: Things to Fix

Nov 4, 2026 · Checked against `master` at `b3878da`

The UI can't be built on the engine and map data as they stand. This is the list of what to fix first. The full reasoning is in `A2B_UIUX_Design_Implementation.html`, under Build plan.

With its test data generated as `app/RouteFinder/README.md` describes, the suite passes all 118 tests. None of them exercise `rankRoutes`.

## Status

| Prerequisite | Status | Where it stands |
| --- | --- | --- |
| Route ranking | Mostly built, has bugs | Scoring, removal of inferior routes, top 3 and the 1.5 s budget are in; see the next section |
| Why text (route explanations) | Partly built | RANK-5 wording and weather prefixes are in; the typed-preference prefix isn't |
| Fastest overriding weather | Fixed in the new code | `RouteRankingEngine` blocks the weather trigger; the older `rankedRoutes` doesn't |
| Session transitions | Not started | See Session below |
| Step progress | Not started | See Session below |
| Session contents | Not started | See Session below |
| Positioning | Not started | See Session below |
| Route record, legs, stair and step-free data | Not started | Candidates have a stair field, but nothing fills it from a route |
| Search | Not started | See Search and map drawing below |
| Map drawing | Not started | See Search and map drawing below |
| Map data | Not started | See Map data below |

## Fix in `rankRoutes`

All four are in `app/RouteFinder/Sources/RouteFinder/Ranking/RouteRankingEngine.swift`. `rankRoutes` connects search to ranking, has no tests, and has no callers yet. Add tests against the map package as part of the fix.

1. **Stairs never count.** Lines 288 and the alternatives mapping build `RouteCandidate(path:)` without `stairFloors`, which defaults to 0 (`RouteCandidate.swift:44`). The stair weight has no effect on real routes.
2. **All-indoor is often skipped.** Line 315 requests that search only for Stay Indoors, so Balanced and weather-triggered options can miss it. RANK-2 requires all-indoor and mostly-outdoor options whenever both exist.
3. **Near-duplicates get through.** Line 322 calls `alternativeRoutes` directly, which removes only exact repeats. RANK-2's 80% overlap and slow-route filter exists only in the older `rankedRoutes` (`Ranking.swift:35-41`). Settle on one ranking path.
4. **The budget has a gap.** The 1.5 s limit starts at line 333, after the alternatives search, so a slow search isn't covered.

## Conflicts with the team decisions

The merged code follows the docs as they were before the Nov 4 amendments.

- **Preference lifetime.** Preferences last one trip, so remove `today` and `until_changed` from `Preference.swift:21-22` and `PreferenceLifetime.swift`.
- **Why text names the preference.** With no clarifying questions, this is how a student catches a misread preference. `TradeoffExplainer` needs a fixed prefix chosen from the validated fields, such as "Keeping you indoors:".
- **A lone baseline.** `fallbackResult` compares the baseline with itself (`RouteRankingEngine.swift:353`), so it reads "about the same time". It needs its own text.

## Session

All in `app/RouteFinder/Sources/RouteFinder/NavigationSession.swift`. Update the NAV-1 plan and tests with these.

- **End trip** throws from started, tracking, deviated and rerouting (`cancel`, line 154; transition table, line 164). Allow it from every active state, with reason `cancelled`.
- **Manual "I've arrived"** throws from deviated and paused, though NAV-6 says it always works (`arrive`, line 148).
- **Undoing an arrival** needs a new `arrived` → `started` transition. The session stays `arrived` through backgrounding and ends on finish or after 2 hours.
- **GPS can't advance steps.** `advanceStep` refuses during `tracking` (line 88).
- **Reroutes keep the old step.** `rerouteSucceeded` doesn't reset `stepIndex` (line 118).
- **No step back.** Proposal `previousIndoorStep` isn't implemented.
- **Missing contents.** There's no destination, constraints, exclusions, last confirmed place or end reason, and the session isn't `Codable`. Options are fixed at init, so re-ranking on the route screen breaks `selectOption`.
- **Restoring a killed app.** `resume()` accepts only `paused` (line 141), so it needs a restore path.
- **GPS for the whole trip.** `positioningRuns` is false indoors (line 55). Indoors, GPS should detect leg changes only and never show a position.
- **Stretch Goal 2.** Below 0.8 confidence, `indoorPosition` throws and `advanceStep` refuses, so there's no way back to manual steps. Stretch Goal 1 also needs a bus `Leg` case.

## Route record

- Build IOPE-3: a route record and legs. Legs exist only as a session enum today.
- `RouteMetrics` (`RouteFinder.swift:101`) needs stair and step-free data. Both the stair weight and the route accessibility labels depend on it.
- Build IOPE-4 step text, with the naming fallback below.

## Search and map drawing

- `resolve(text:)` (`EndpointResolver.swift:65`) matches exact keys, so "EECS 10" returns `.notFound`. Add prefix matching.
- It searches rooms only. The start and location sheets also need entrances and checkpoints.
- Resolver messages can reach students, including "map zone 17N" (`EndpointResolver.swift:30`). Replace them with plain text.
- `MapCoordinates.swift` converts latitude and longitude to map metres but not back, which MapKit needs to draw routes.

## Map data

- **Names.** The package has 0 of 234 room names and 0 of 257 corridor names, and no entrance or connector names. Trace names for entrances and connectors. Otherwise fall back to room numbers and "hallway near 2150", and never show IDs such as `GGBL-E-SOUTH-1`.
- **Floors.** Show `floors.label`, never the level. Dow floor 2 and GGBL floor 1 are both level 2.
- **Coverage.** Only Dow 2 and GGBL 1 exist, and `vertical_links` is empty. Floor changes, Elevator out and EECS trips can't run on real data until the other floors and buildings are traced.

## Docs still out of date

- **Exhibit E-J** isn't in this repo. Its NLP-1–4 and NAV-6 scenarios likely still expect the old behavior.
- **Proposal lifecycle diagram** is an embedded image and doesn't show the way back from `arrived`.
- **Proposal text:** the 25 m off-route figure at line 1273 disagrees with the 15 m rule, and "I'm here" remains at lines 1573 and 1639.
- **NAV-1 plan** (`feature_plans/NAV-1_Navigation_Session_Implementation_Proposal.md`) still shows the old transitions.

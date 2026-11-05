# IOPE-A2 + IOPE-A3 Rerouting and Trip Exclusions: Implementation Proposal

Draft 6 · Nov 5, 2026 · implemented; see [As built](#as-built) for what changed

## Summary

The search already knows how to reroute and how to avoid excluded edges. What's missing is a session that owns the trip and a route record it can keep.

The work has three parts:

1. **Route record:** add a thin immutable `Route` that wraps `RoutePath`.
2. **Trip data:** have `NavigationSession` build itself from a plan and hold the destination, constraints, exclusions and route history.
3. **Reroute path:** send every reroute, manual or automatic, through one private function in the session.

`RouteSearch`, `RouteIndex` and `EndpointResolver` need small additions, and nothing here requires UI. IOPE-A2 and IOPE-A3 are built together. Their milestone labels in the story map don't change.

Exhibit E-J is out of date, so this plan follows the story map and the technical proposal.

## Decisions

| Topic | Decision |
| --- | --- |
| Switching routes | A reroute switches the active route immediately, with no preview or accept step. This overrides E-DA S5. |
| Route record | The thin `Route` is built in this work. IOPE-3 extends it later. |
| Blocked report with no known position | Record the exclusion, set the hold and return `keptRoute(.noKnownOrigin)`. The session doesn't guess from `stepIndex`. |
| Passage blocked scope | Exclude the edges the caller reports, after the expansion rules in Trip exclusions. A whole step can be excluded even though it contains many doors. |
| Inside a blocked span | When no route exists without it, anyone inside the span, including in a room, may walk out against the recorded direction of travel. Walking forward stays blocked. |
| Destination door with an excluded approach | It stays reachable from any side that isn't excluded. With every approach reported, the result is `blockedByExclusions`. |
| Undoing an exclusion | Not offered. Cancelling and replanning is the recovery, and an exclusion stays for the rest of the trip. This also rules out E-DA SH3's "Edit start or blockage". |
| Baseline labels | A baseline keeps all-indoor and exclude-stairs but not mostly-outdoor. `rankRoutes` requests those two only when the user asks, while it requests mostly-outdoor on every run. |
| Relaxing a constraint | The constraint is dropped only if a route is found, so a failed attempt never removes an accessibility rule. |
| Already at the destination | The session never arrives on a reroute. NAV-6 is the only owner of arrival, for both destination types. |
| Cancelling | Allowed from every active state, as 4.6.8's `end` already implies. |
| Location off | Treated as manual mode with NAV-3, not `paused`, so manual reroutes stay available. |
| Off route with no usable position | A separate GPS rule applies to reroutes, and if it finds nothing the session records `noKnownOrigin` with a hold. |
| Deviation metric | Measured from the snapped position, as 4.8.14 says, so a reroute can't loop on a user standing off the network. |
| Go before ranking returns | Go doesn't wait. A late result applies the baseline's labels only. |

## Where it fits

```
  Callers (later: UI, NAV-3 GPS)          say what happened
  rerouteOffRoute · rerouteBlockedRoute · rerouteFromHere
  rerouteFromDoor · reportUnavailable · relaxConstraint
        │  origin, reason, time, search
        ▼
┌────────────────────────────────────────────────┐
│ NavigationSession                       CHANGED│
│ plan · attachOptions · selectOption            │
│ destination · constraints · labels per option  │
│ active route · route history · hold · failure  │
│ last reroute time · state machine              │
└───────┬───────────────────────────────┬────────┘
        │ origin + session's            │ Outcome.path
        │ destination + constraints     ▼
        ▼                      ┌───────────────────┐
┌──────────────────────────┐   │ Route         NEW │
│ RouteSearch              │   │ immutable record  │
│ reroute (now internal)   │   │ wraps RoutePath   │
│ exclusionMask · helpers  │   └───────────────────┘
└───────┬──────────────────┘
        ▼
   RouteIndex (adds refOf) / MapGraph (unchanged)
```

Two rules from the proposal become enforced rather than conventions: only the session can ask for a reroute, and only the Route Finder makes routes. `requestReroute`, `rerouteSucceeded` and `rerouteFailed` become private, `RouteSearch.reroute` becomes internal since the session is in the same module, and `Route`'s initializer is internal.

**The session call is synchronous.** It takes `RouteSearch` as a parameter, and each operation runs request, search and install in one mutating call. Immediate switching then needs no waiting state, and tests need no actors or mocks. The worst measured `reroute` was about 0.5 ms in a release build on a Mac on today's 695-node map, with a targeted profile and an exclusion. Re-measure on a phone and on the MVP map; moving off the main thread would mean splitting the API.

`rerouting` stays as a logged state, because the proposal's lifecycle and event log name it, but nothing outside the call can observe it. `rerouting → paused`, `paused → rerouting` and `rerouting → arrived` are removed, and `pause()` and `positioningRuns` stop listing `rerouting`.

**Time is passed in as `now`,** including to `reportOffRoute` and `reportBackOnRoute`, so the 10 s and 60 s rules can be tested without a clock.

## The route record

`RoutePath` describes a walk, but it doesn't say why the route exists or what it replaced. `Route` is a new immutable record in `Route.swift`:

| Field | Purpose |
| --- | --- |
| `routeID` | New random ID per record, even when the path repeats |
| `tripID` | The session ID, as 4.4.6 defines it |
| `path` | The `RoutePath`, including `pathID`, nodes, edges, metrics and labels |
| `role` | Baseline, alternative or reroute |
| `origin` | The plain `Endpoint` this route was requested from, since a door origin has no `EndpointType` |
| `supersedes`, `rerouteReason` | Set when the role is reroute |
| `costProfile` | The first of `path.labels`: the search that first found the path |
| `firstLegIsOutdoor` | True when the first edge's kind is `.outdoor` or `.entranceLink`, the kinds `outdoorTimeMS` counts, whether or not they're covered |
| `usesExcludedEdges` | True on a walk out of a blocked span, so the caller can say so rather than present an ordinary route |
| `packageChecksum` | Stands in for `package_version` until VCN-5 exposes the version string |
| `createdAt` | The `now` passed to the call |

**Left out on purpose:** full `legs` and the remaining metrics (IOPE-3), and `instructions` (IOPE-4).

## Session changes

### Planning

The session no longer takes a caller-supplied route or leg. A single factory sets its starting invariants:

```
plan(origin, destination, constraints, positioning, search, now)
    → Result<NavigationSession, PlanFailure>
```

`PlanFailure` is a small error type wrapping the `baselineRoute` outcome, because `Outcome` isn't an `Error`.

- `origin` and `destination` are `ResolvedEndpoint` values, which carry the endpoint and its indoor/outdoor type.
- Only `stepFree` and `minWidthM` are copied from `constraints`. A session always starts with no exclusions, so nothing can carry over from an earlier trip.
- `positioning` holds the outdoor and indoor flags: outdoor is false in the skeletal product and true with NAV-3, and indoor is false until Stretch Goal 2.
- The first leg comes from the baseline's `firstLegIsOutdoor` and those flags. `advanceLeg` takes only outdoor or indoor, so a caller can't contradict the session's flags.

The proposal attaches options "when ranking returns", and `alternativeRoutes` needs the baseline path first, so options arrive in a second step:

```
attachOptions(offeredPaths, baselineLabels, now)
selectOption(pathID)                              only in planned
```

`attachOptions`:

- **Takes only the paths ranking offered,** at most 3, so `selectOption` can't accept a route that was never offered, as 4.6.8 requires. Ranking always includes the baseline, so it's removed from the list rather than getting a second record.
- **Stores the effective labels per option,** keyed by `pathID`, including the baseline's labels minus mostly-outdoor. It never edits a route record. Without this, selecting an alternative and then the baseline would lose the baseline's all-indoor label.
- **Replaces earlier options** when called again, keeping the existing record of a path that's offered again. If the selected option is gone, the selection returns to the baseline.
- **Works after Go, for the baseline's labels only.** Go doesn't wait for ranking's 1.5 s budget, so a late result updates the baseline's labels and ignores the options. This includes `paused`, so the labels aren't lost for later reroutes.
- **Does nothing in `arrived` or `ended`.** `rankRoutes` is async, so a late result there isn't a caller mistake and doesn't throw.
- **Treats more than 3 paths as a programming error,** with a precondition failure, as `CostProfile` does.

`pickedLabels` is always the stored labels of the option in `selectedPathID`, which stays set after a reroute replaces the active route. Options are keyed by `pathID` because `RankedOption.routeId` is really a `pathID` and `routeID` is random. `selectOption` also rederives the leg, so an all-indoor option can't keep an outdoor first leg. Selecting back to the baseline appends the same record to `routeHistory`, as the current code does.

### New and changed fields

| Field | Why |
| --- | --- |
| `destination: ResolvedEndpoint` | Never supplied by a reroute caller. Fixed for the trip, unless a blocked selected entrance gives way to another door (see As built) |
| `constraints` | Exclusions accumulate here |
| `optionLabels`, `selectedPathID`, `pickedLabels` | Reroutes never overwrite them. A reroute can fall back to `standard`, and reading the active route's labels would lose the user's choice after one fallback |
| `options`, `routeHistory: [Route]` | The old route stays unchanged and available |
| `holdUntil: Date?`, read through `isHeld(at:)` | A boolean can't expire |
| `lastRerouteFailure` | The specific cause. It clears on any new route, return to the old route unless that route is known to be blocked, leg change or `atDestination` |
| `activeRouteBlocked` | True when a reported element is on the active route, cleared when a route is installed. This keeps a known-blocked route visible and retried after the hold ends |
| `lastRerouteAt` | For the rate limit |
| `spanTravel` | The direction of travel on each individually excluded edge that was on the active route, for walking out. Vertical links and connectors never get one, so they stay fully blocked. On a repeat report, the first recorded direction stays, because re-reporting while walking out would otherwise flip it and block the way out |

### Which operations are valid where

An operation in the wrong state throws `invalidOperation` before anything changes, except `attachOptions`, as noted below.

| Operation | Valid from |
| --- | --- |
| `attachOptions` | `planned` (options and labels); `started`, `tracking`, `deviated`, `paused` (baseline labels only); `arrived`, `ended` (no-op) |
| `selectOption` | `planned` |
| `rerouteOffRoute` | `deviated`, so a reroute always follows a confirmed deviation |
| `rerouteBlockedRoute` | `started`, `tracking`, `deviated`, while `activeRouteBlocked` |
| `rerouteFromHere`, `rerouteFromDoor`, `reportUnavailable`, `relaxConstraint` | `started`, `tracking`, `deviated` |
| `reportOffRoute` | `tracking`; a no-op while held or already `deviated` |
| `reportBackOnRoute` | `started`, `tracking`, `deviated`; a no-op only when there's no active hold, no stored failure and the session isn't `deviated`, so a failure outlasting its hold still clears |
| `advanceLeg` | `started`, `tracking`, `deviated` (adds `deviated → started`). Clears the hold and failure, because a new leg shouldn't inherit them |
| `arrive(by:)` | Adds `deviated`, because manual arrival must work while off route |
| `cancel` | `planned`, `started`, `tracking`, `deviated`, `paused` (adds `started`, `tracking` and `deviated → ended`) |

`reportBackOnRoute` clears the hold in place with a same-state event, because `tracking → tracking` isn't a legal move.

## The reroute path

Every trigger ends up in this one private function:

```
reroute(origin, reason, constraints, now, search):
    move to rerouting
    outcome = search.reroute(origin, session.destination,
                             constraints, session.pickedLabels,
                             session.spanTravel)
    apply outcome (table below), return RerouteResult
```

Callers pass the session's constraints, except `relaxConstraint`, which passes the relaxed ones and commits them only on success.

| Search outcome | What the session does | `RerouteResult` | Logged trigger |
| --- | --- | --- | --- |
| `.path` | Install the new route, reset the step and leg, clear the hold and failure | `switched(route)` | `rerouteSucceeded` |
| `.destinationReached` | Keep the old route, set the hold, clear the failure | `atDestination` | `rerouteDestinationReached` |
| `.noRouteUnderConstraints` | Keep the old route, set the hold, store the failure | `keptRoute(failure)` | `rerouteFailed` |
| `.noRoute`, `.privateAccessOnly`, `.unresolvedEndpoint`, `.blockedByExclusions` | Keep the old route, set the hold, store the failure | `keptRoute(failure)` | `rerouteFailed` |

`.samePlace` can't occur because `reroute` already converts it.

The session never arrives from a reroute. `destination_reached` means within 5 m of walked length, while NAV-6 requires 15 m for 5 s outdoors and "I've arrived at room \_\_" indoors, and says the trip must never end before that. `atDestination` tells the caller to offer "I've arrived" while NAV-6 keeps ownership.

**`RerouteResult`:** `switched(route)`, `atDestination`, `suppressed`, `recorded` or `keptRoute(failure)`. `RerouteFailure` is `noRouteUnderConstraints(relaxations)`, `noRoute`, `privateAccessOnly`, `unresolvedEndpoint`, `blockedByExclusions` or `noKnownOrigin`.

**Throw or result:** a throw means the caller made a mistake, and nothing changed. A result means the trip reached an outcome, including a failed one. The new `SessionError` cases are `unknownElement`, `emptyReport`, `notAnEntrance`, `exitOnlyEntrance`, `constraintNotSet` and `notAnOutdoorOrigin`.

### Triggers

| Operation | Origin | Reason | Gated? |
| --- | --- | --- | --- |
| `rerouteOffRoute` | Outdoor point, or none if no path is nearby | `off_route` | Rate limit; hold unless it has an origin and the hold's failure was `noKnownOrigin` |
| `rerouteBlockedRoute` | Outdoor point | `exclusion_added` | Rate limit; hold only if its failure wasn't `noKnownOrigin` |
| `rerouteFromHere` | GPS point or picked room | `user_request` | No |
| `rerouteFromDoor` | Takes an entrance ID and starts from its inside node, so the door's 10 s isn't charged again | `different_entrance` | No |
| `reportUnavailable` | Optional resolved endpoint | `exclusion_added` | No |
| `relaxConstraint` | Resolved endpoint | `user_request` | No |

`rerouteOffRoute` with no origin goes through the same gate, then sets the hold and records `noKnownOrigin` without searching, so a user with no usable position is throttled and visible rather than silently stuck. No search ran, so this path logs a same-state `rerouteFailed` event, leaves the state unchanged, and doesn't set `lastRerouteAt`. A report with no origin follows the same rule. When a position becomes known, the retry runs at once, because a `noKnownOrigin` hold is waived for a call with an origin and no reroute started the rate-limit window. Further calls with no origin stay suppressed until the hold ends, so they don't extend it.

**Origins are `ResolvedEndpoint` values, using a rule for reroutes.** `EndpointResolver.resolve(point:)` was written for choosing a trip's start, and it rejects anything within 10 m of a building. That's wrong for someone walking past one: about 15% of points sampled along today's outdoor edges fail it (43 to 47 of 290, depending on where on each edge you sample). `resolve(reroutePoint:)` applies this instead:

- Inside a footprint: `selectRoom`, because GPS can't place someone indoors.
- Otherwise: snap within 20 m, or `noOutdoorPathNearby` if there's nothing that close.
- Unchanged from today: `outlinesUnavailable` when a footprint is missing or invalid, and `noSelectableRooms` for a building with no rooms to pick.

An `unresolved` result gives the caller no origin, so an automatic reroute passes none.

`rerouteFromDoor` throws `unknownElement` for an unknown ID, `notAnEntrance` for anything that isn't an entrance, and `exitOnlyEntrance` for an exit-only door, since nobody can have come in through one.

### State after a reroute

A reroute must not skip the check that a GPS fix is good enough. Today `rerouteSucceeded` and `rerouteFailed` both go to `tracking` on any positioned leg, so a manual reroute right after Go would count as a confirmed position.

| Before the reroute | Result | State afterward |
| --- | --- | --- |
| `tracking` or `deviated` | New route, first leg positioned and the same kind (outdoor or indoor) as the current leg | `tracking` |
| `tracking` or `deviated` | New route, any other first leg | `started` |
| `tracking` or `deviated` | Old route kept | `tracking` |
| `started` | New route or old route kept | `started` |

From `started`, the session reaches `tracking` only through the existing `gpsFix` or `indoorPosition` checks. This table covers paths that ran a search; a path with no origin leaves the state as it was.

## Hold and rate limit

```
                  rerouteOffRoute(origin?, now)
                          │
                 held (a noKnownOrigin hold is waived
                 if there's an origin now), or last ── yes ──► suppressed
                 reroute under 10 s ago?                       (no state change)
                          │ no
                          ▼
                     origin known? ── no ──► hold, noKnownOrigin
                          │                  (state unchanged)
                          │ yes
                          ▼
                       reroute
                       │     │
              new route│     │kept old route
                       ▼     ▼
             clear hold     holdUntil = now + 60 s
```

- **Boundaries:** a hold is over at exactly 60 s, and the rate limit reopens at exactly 10 s.
- **The hold clears** on a return to the old route, unless that route is known to be blocked, a successful relaxation, a successful manual reroute, a leg change, or expiry. Adding an exclusion doesn't clear it by itself.
- **Each failed attempt starts a new hold.** Automatic reroutes can't fail during a hold because they're suppressed, so only a user's own failed attempt extends it. "At most 60 s" counts from the last attempt.
- **Suppressed reroutes are dropped, not queued,** because a queued position would be stale.
- **Failed searches count** toward the 10 s window. A path with no origin doesn't, because nothing was attempted.
- **Manual reroutes also start the window,** so an automatic reroute can't replace a route the user just requested. They're never delayed themselves.
- **`deviated` can't get stuck,** given the NAV-3 contract below: `reportOffRoute` doesn't enter `deviated` during a hold, a session already there accepts `rerouteOffRoute` again once the window opens, and `advanceLeg`, `arrive` and `cancel` all work from there.

## What NAV-3 must do

NAV-3 isn't part of this work, but the session relies on it for these rules, because `isHeld(at:)` is passive and nothing fires when a hold ends.

- **Deviation metric.** Measure from the snapped position, as 4.8.14 says, using fresh fixes with accuracy of 20 m or better and ignoring fixes inside a footprint. Measured from the raw fix, about 30% of reroutes at 16–19 m left the user still over 15 m from the new route. Each one would succeed, so the hold wouldn't apply, and the route would restart every 10 s. A reroute starts at the snapped point, so the snapped metric can't loop.
- **No nearby path.** A qualifying fix with no outdoor path within 20 m counts as off route, with no origin.
- **Calls are level-based.** While the off-route condition holds, on each qualifying fix call `reportOffRoute(now)`, and then `rerouteOffRoute` only if the state is `deviated`. During a hold, `reportOffRoute` does nothing and `rerouteOffRoute` would throw from `tracking`. The session's gate decides the rest. An event fired only once would leave the user stranded when a hold ends.
- **Back on route.** Call `reportBackOnRoute(now)` when the condition ends.
- **Known-blocked routes.** While `activeRouteBlocked`, call `rerouteBlockedRoute` on each qualifying fix instead of the two calls above, so a position that becomes known later is used at once.
- **A good fix far from the leg.** In `started`, a fix beyond 30 m makes `gpsFix` throw `inaccurateFix`, and `reportOffRoute` and `rerouteOffRoute` aren't valid yet. Call `rerouteFromHere` from the snapped position instead, which stays in `started` until a fix qualifies.
- **Origin quality is the caller's duty.** The session doesn't see accuracy or fix age. It does reject a non-outdoor origin for `rerouteOffRoute` and `rerouteBlockedRoute`.

## Trip exclusions

```
reportUnavailable(report, origin?, now, search)
        │
        ▼
valid state? ── no ──► throw (nothing changes)
        │ yes
        ▼
expand the report
        │
        ▼
all known, not empty? ── no ──► throw (nothing changes)
        │ yes
        ▼
add to session constraints; log unavailableReported
        │
        ▼
active route uses a NEW element? ── yes ──► activeRouteBlocked = true
        │                                        │
        ▼ ◄──────────────────────────────────────┘
active route blocked? ── no ──► recorded
        │ yes
        ▼
origin known? ── yes ──► reroute (reason: exclusion_added)
        │ no
        ▼
NEW element on the route? ── yes ──► hold, keptRoute(.noKnownOrigin)
        │ no
        ▼
     recorded
```

**What a report can name.** Either edges or a reference ID. Callers don't need to know the difference between kinds, because the session expands by what each edge is:

| Reported | What gets excluded |
| --- | --- |
| Room spur | Nothing: it's removed. The room's door is handled by the span rules below |
| Elevator, stair or ramp edge, or its transition | The whole vertical link. The test map's elevator has 10 flight edges, and excluding one just rides it via another stop at the same cost |
| Connector line, or its transition | The whole connector. `DOW2-GGBL1` has three edges |
| Entrance transition, corridor, lobby, outdoor or entrance link | Exactly that edge |
| Reference ID | The vertical link, connector or entrance it names |

A report with no edges or only spurs throws `emptyReport`, and an unknown ID throws `unknownElement`, because `exclusionMask` silently ignores unknown IDs. Edges that aren't on the active route are accepted, but have no recorded direction, so they get no walk-out.

**Index addition.** `RouteIndex` drops `refID` when it builds `EdgeFacts`, so it gains `refOf`, an array of reference IDs by edge position. A separate array keeps `EdgeFacts`, which the search reads constantly, unchanged. Edge-to-reference is then a direct read, and reference-to-edges is a scan, which is fine for something this rare. The entrance's inside node is the `from` end of its transition edge.

**"Uses it" check.** A helper compares the route's edges against `exclusionMask` for the new element only. Checking every exclusion would make any later report trigger a reroute once a blocked route had been kept. It checks the whole route, because the session has no reliable progress on tap-to-advance legs. So an exclusion behind the user causes one unnecessary reroute, or a location prompt if no origin is known. If the route is already blocked, any report with an origin reroutes, so tapping again with a position isn't wasted. With no origin, only a new element on the active route sets the hold. A repeat or unrelated report is just recorded.

### Leaving and reaching a blocked span

Excluding a span has two side effects. Corridors are cut at every attach node, so a step usually contains room doors, and excluding the corridor on both sides of a door traps that room: on today's map, 105 of 105 GGBL rooms had no route out in that case. Split parts of an edge also inherit its exclusion, so a GPS origin on a blocked edge can look trapped.

The blockage could be anywhere in the span, but the direction the user came from is known to be passable. So one rule covers both cases:

```
Against the recorded direction of travel, an excluded edge is passable only:
  OUT   from the origin back to where the span began
Forward travel on an excluded edge is never allowed.
```

This is a last resort. `route()` first runs its normal searches with every excluded edge fully blocked, and retries at standard cost with these halves allowed only if those find nothing. So someone at the span's boundary who has a clean route takes it, rather than being sent back through the blockage because that happened to be cheaper.

`resolve` computes these halves once per request by walking outward from the origin over excluded edges that have a recorded direction. For a room, the walk starts by crossing its spur, which is never excluded, so that it reaches the door's attach node. Everything else stays blocked, so a route from elsewhere can't enter the span and pass through it, and nobody can walk out through an elevator, stairs, a ramp or a connector that was reported. Each edge's direction comes from the active route when the report is made, and edges with no recorded direction stay fully blocked, so an unknown-direction report returns `keptRoute(.blockedByExclusions)`.

This covers multi-edge reports, GPS origins and picked rooms. The cost is that a user with no other way out who is beyond the blockage, such as in a dead-end room or at the span's far end, may be sent back through it, because the session can't know where it is. A stricter rule would trap them instead. They can pick a different location or cancel. Reporting the same edge again is only recorded, and `usesExcludedEdges` on the route lets the caller say they're being sent back.

**When there's no detour:** the exclusion stays, `activeRouteBlocked` stays true, and the user keeps the old route under the hold. An exclusion is never relaxed and can't be undone mid-trip.

**Persistence:** exclusions stay in memory as edge IDs for now. NAV-2 will need to save them, and `spanTravel`, by stable traced keys, as the proposal says.

## Relaxing a constraint

`relaxConstraint(relaxation, origin, now, search)` searches with the named constraint dropped and commits the change only if a route is found.

- `.both` requires at least one of the two constraints to be set, and drops whichever are. Relaxing a constraint that isn't set throws `constraintNotSet`.
- A relaxation that returns `keptRoute` or `atDestination` leaves the constraint in place.
- It logs `constraintRelaxed` when it commits, and never touches exclusions.

## Implementation notes

- **`Trip.allows`:** the span rule must waive only the exclusion check. If it short-circuits `filter.passes`, a step-free user could be sent down a stepped edge.
- **Order in `route()`:** the targeted profile, then `standard`, then `standard` with span halves, then the existing failure diagnosis. The diagnosis stays last, so `blockedByExclusions` means the span rule was tried too.
- **`reachesGoal`** goes through `allows` too, and should see the span halves. That's correct: a destination within 5 m along a walk-out is still reachable.
- **Testing the resolver path:** `ResolvedEndpoint`'s initializer lets tests build an origin directly, but that skips `resolve(reroutePoint:)`. The new test graph below covers that gap.

## Assumptions and known limitations

- **One map per process.** `search` is passed per call and is assumed to match the session's routes. Only NAV-2's restore could break this, and it already discards routes on a version change.
- **Positioning flags** are fixed at planning for now. Location turned off mid-trip needs a way to change them, which arrives with NAV-3.
- **A pin route's end can shift.** Reroutes aim at the fixed `destinationPoint`, but excluding the edge under it re-snaps the route's end, up to 20 m away, while GPS arrival uses 15 m. It takes a blockage on the destination's own edge, and manual "I've arrived" still works. The session's stored destination doesn't change.
- **A blocked door can still be a building goal, for `buildingEndpoint()` only.** A route can end at a door through its entrance link when that door's transition is excluded. IOPE-1's building resolution doesn't use it.
- **GPS origins can snap to a nearby edge** within the 20 m limit when their own edge is excluded. This is the existing snap tolerance. Measured at the midpoint of all 290 outdoor edges on today's map with that edge excluded, the straight-line move has a median of 5.0 m and a maximum of 19.6 m, and 8 of 270 exceed 15 m. 20 midpoints have no other edge within 20 m, which is where the walk-out rule applies outdoors.

## Dependencies

- **IOPE-4 for `edge_span`.** Real Passage blocked reports need a step-to-edges mapping that only instructions provide. IOPE-4 has landed, and `RouteInstruction.edgeOccurrences` provides it, but `stepIndex` still maps to nothing, so the caller has to pick the step.
- **NAV-3** must follow the contract above.
- **Planning wiring.** Planning must go through `rankRoutes`, not `rankedRoutes`, which hard-codes `allIndoor: true` and would force an all-indoor profile onto any baseline that happens to be indoor. `rankRoutes` also needs a change: it reduces alternatives to `RouteCandidate` values and returns IDs, so both the offered paths and `Alternatives.baselineLabels` are lost. This work defines the contract and tests it by calling `alternativeRoutes` directly. The change isn't part of this work and has no owner yet, and until it lands, nothing passes real ranking results to `attachOptions`.

## Files changed

| File | Change |
| --- | --- |
| `Route.swift` (new) | Route record and builder |
| `NavigationSession.swift` | Everything in the session, reroute, hold and exclusion sections |
| `RouteFinder.swift` | `reroute` becomes internal and gains `spanTravel`, defaulting to empty so existing test callers keep working; add the span halves, the "route uses exclusion" check and report expansion |
| `Search.swift` | `Trip.allows` waives the exclusion check for span halves |
| `Index.swift` | Add `refOf` |
| `EndpointResolver.swift`, `MapCoordinates.swift` | Add `resolve(reroutePoint:)`, and split a strict inside-footprint check out of `nearOutline` |
| `Support.swift` | Add a test graph built from `outdoorGraph()` with edge references, a directory with rooms, and a footprint within 10 m of a path, leaving the 21 existing uses alone. `resolverGraph` in `EndpointResolverTests.swift` is private and its footprints are too far from the paths |
| `NavigationSessionTests.swift` | Move to sessions built with `plan` on that graph |
| `ReroutingTests.swift` (new) | Tests below |
| `feature_plans/NAV-1_Navigation_Session_Implementation_Proposal.md` | Update its tables and remove its pending-changes note when this work lands |
| `app/RouteFinder/README.md`, both `TRELLO_FEATURE_LINKS.md` copies | Update reroute usage, IOPE-3 status and line ranges when this work lands |

`Event` keeps its shape, because timestamps can come with NAV-2.

## Testing

All of these need a map, because sessions are now built from a real search. "New test graph" is the `Support.swift` addition above. It needs no environment variables, and it's the only small map with footprints and outdoor paths. The test map from `make_fixtures multi_floor` has vertical links but no outdoor edges or footprints, and the real package has no vertical links yet.

| Requirement | Test | Data |
| --- | --- | --- |
| New valid route to the same destination | Route ends at the session's destination; with no targeted label, its cost matches `baselineRoute` from the same origin | Test map |
| Previous route unchanged and kept | Old record is equal before and after; `supersedes` points to it | Test map |
| Targeted profile survives a fallback | A reroute that falls back to `standard` keeps `pickedLabels`, and the next one uses the profile again | New test graph |
| Baseline labels | All-indoor carries over; mostly-outdoor doesn't. Plan from the GPS start at (24, 1) to B-102, whose baseline picks up mostly-outdoor, then reroute from A-101: 21.9 s, or 48.1 s if the label were kept. (Planned from A-101, that baseline carries all-indoor instead) | New test graph |
| `selectOption` | Finds an option by `pathID`, rederives the leg, and rejects a path that wasn't offered | New test graph |
| Selecting back to the baseline | An alternative, then the baseline, keeps the baseline's all-indoor label | New test graph |
| `attachOptions` | Called twice replaces options, keeps a re-offered path's record and falls back if the selected one is gone; a baseline in the list gets no second record; after Go and in `paused` it updates labels only; in `arrived` and `ended` it does nothing | New test graph |
| Rate limit | Automatic reroutes at 0, 9.9 and 10 s; a manual reroute at 1 s still runs | New test graph |
| Hold | Suppresses, ends at exactly 60 s, and clears on each listed event, including a leg change; a failed manual attempt starts a new one | New test graph |
| `deviated` can't get stuck | Suppressed in `deviated`, then rerouted once the window opens; `advanceLeg`, `arrive` and `cancel` work from there; `reportOffRoute` does nothing while held | New test graph |
| No usable position | `rerouteOffRoute` with no origin sets the hold, records `noKnownOrigin`, respects the gate, and leaves the state and `lastRerouteAt` unchanged. A call with an origin 5 s later reroutes at once; another call with no origin is suppressed; a hold from a failed search isn't waived | New test graph |
| Reroute GPS rule | Near a wall resolves; inside a footprint gives `selectRoom`; nothing within 20 m gives `noOutdoorPathNearby` | New test graph and real map |
| GPS check not skipped | A manual reroute right after Go stays in `started` until a qualifying fix arrives, on both success and failure | New test graph |
| State after a reroute | Each row of the state table | New test graph |
| Wrong states | Every reroute operation from `planned`, `paused`, `arrived` and `ended` throws and changes nothing; `rerouteOffRoute` from `started` and `tracking` throws | New test graph |
| Stale failure | `lastRerouteFailure` clears on return to the old route, including at 70 s after the hold has expired, on a leg change and on `atDestination` | New test graph |
| Every outcome | One case per row in the outcome table; `atDestination` never ends the trip | Both |
| Exclusion never reused | Elevator out, then repeated reroutes never touch its edges, including from a floor the active route rode it to | Test map |
| Vertical promotion | Excluding one flight of `DOW-ELEV-1` blocks the whole elevator | Test map |
| Spur removal | A spur in a report isn't excluded; spurs alone throw | Real map |
| Empty and unknown reports | An empty list and a made-up ID throw and change nothing | Real map |
| New element only | With a blocked route kept, an unrelated or repeat report with no origin returns `recorded` and sets no hold | Test map |
| Repeat report | The same element reported again with an origin reroutes while the route is blocked, and keeps its first recorded direction | Test map |
| Known-blocked retry | `activeRouteBlocked` survives hold expiry and clears on a new route; `rerouteBlockedRoute` waives a `noKnownOrigin` hold | New test graph |
| No known position | Exclusion is recorded, the hold is set and `keptRoute(.noKnownOrigin)` is returned | Test map |
| Room inside a span | A room whose door has excluded corridor on both sides routes out against travel, never forward | Real map |
| Walking back | A GPS origin on an excluded outdoor edge with nothing else nearby routes back, found by searching the map rather than a hard-coded edge | Real map |
| Multi-edge walk-back | Two excluded edges meeting at a joint still get the user out | Real map |
| Destination door with an excluded approach | Reachable from the other side; `blockedByExclusions` once both are reported | New test graph |
| Span can't be crossed | A route from outside a span never passes through it, and neither does one from the span's far-end node when a clean route exists | Real map |
| Span rule is a last resort | A dead-end room past the blockage still gets out through the span | New test graph |
| Step-free in a span | Walk-out never uses a stepped edge under step-free | New test graph |
| Connector blocked | `DOW2-GGBL1` out returns `blockedByExclusions` in both directions | Real map |
| Different door | Reroute from every entrance on the map; an exit-only door and a non-entrance ID are rejected | Real map and test map |
| Relax a constraint | Step-free with the elevator out gives `noRouteUnderConstraints([.stepFree])`; relaxing finds the stair route; a failed relaxation keeps step-free; unset constraints throw; `.both` with one set drops it | Test map |
| Clears with the trip | Exclusions passed into `plan` are ignored, and a new session starts with none | New test graph |
| Pin destination | Excluding the edge under a pin leaves the session's stored destination unchanged | New test graph |

Elevator out needs a try on the real map once those floors are traced. The stationary-user test (exactly one reroute) belongs with NAV-3, because it exercises the deviation metric.

## As built

Where the code differs from the sections above, or from what they assumed at the time:

- **`attachOptions` also takes `search`,** because building an alternative's `Route` needs its first edge's kind, which `RoutePath` doesn't carry.
- **`requestReroute`, `rerouteSucceeded` and `rerouteFailed` were removed,** not made private. Their steps live in the one private `reroute`.
- **`arrive(by:)` accepts only `userArrived`,** from NAV-6. `arrivalGPS` and `indoorArrivalSignal` validate automatic evidence before recording `arrivalRule`, and `paused → arrived` is allowed for a manual tap.
- **`plan` carries NAV-6's inputs.** It sets `destinationPoint` from the baseline's `RoutePath.destinationPoint` and takes an optional `indoorPositioningMode`. That mode and `Positioning.indoor` stay separate for now: the mode can change mid-trip, while the flags are fixed at planning.
- **Reroutes aim at `destinationPoint` for a coordinate destination,** not the original request, as 4.8.14 requires.
- **`finishArrival` is guarded to `arrived`,** because the transition table now lets `cancel` end an active trip through the same `→ ended` move.
- **A blocked selected entrance gives way to another door.** This is a narrow exception to IOPE-1's fixed entrance and NAV-6's fixed arrival point. If another eligible door is reachable, the session switches to it, moves `destinationPoint` and restarts the arrival seconds, but only once a search succeeds. Otherwise the door stays the destination and routing to its outside continues with no failure, because the route never crosses it. With no origin, a report returns `keptRoute(.noKnownOrigin)` only if another eligible door exists; for a one-door building it's just `recorded`.
- **The "IN" half of the span rule was removed.** A route stops at its goal, so no session could record a direction running past the destination's door, and only a hand-crafted `spanTravel` reached that code.
- **Hold and rate-limit checks tolerate a clock moving back,** because `now` is a wall clock and a negative gap would otherwise silence reroutes.
- **`attachOptions` drops paths** that end somewhere other than `destinationPoint` or break a hard constraint, and the failure diagnosis now runs with the span halves, so a relaxation it names finds the route it promises.
- **`cancel` throws from `arrived`,** matching the operations table above.
- **`reportBackOnRoute` keeps the hold and failure while `activeRouteBlocked`.** Being near a route known to be blocked resolves nothing, and retrying sooner would only fail again. It still moves `deviated` to `tracking`.
- **A reroute honours every targeted label it can.** All-indoor no longer hides exclude-stairs, either from an outdoor origin or when a path carries both labels.
- **`attachOptions` also drops paths from a different origin.**
- **`DOW2-GGBL1` is still the only link between the real map's buildings,** so the connector test holds, but Dow's lack of an entrance is a tracing fact that may change.

## Out of scope

- GPS deviation detection (NAV-3)
- Instructions (IOPE-4)
- Full leg splitting (IOPE-3, NAV-4)
- Persistence (NAV-2)
- Arrival logic beyond the session's existing signal (NAV-6)
- Screens
- Indoor reroute reasons (`missed_turn`, `position_corrected`), which are Stretch Goal 2

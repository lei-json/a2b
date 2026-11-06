# NAV-1 Navigation Session: Design and Implementation

Completed · Nov 4, 2026 · updated Nov 5, 2026 for IOPE-A2 and IOPE-A3

This describes the session as built. The reasoning behind its reroute, hold and exclusion rules is in `IOPE-A2_A3_Rerouting_Implementation_Proposal.md`.

## Summary

`NavigationSession` owns the lifecycle of one trip from planning through closure. It creates the session ID when the baseline route is planned, holds the destination, constraints, exclusions, chosen route and route history, sends every reroute through one private function, selects manual or positioned guidance for the active leg, validates state changes against an explicit transition table, and records events with typed triggers.

The implementation lives in the existing Swift `RouteFinder` package as a platform-independent value type. UI, Core Location, and routing code provide inputs and consume session state; the session itself uses deterministic methods that are directly exercised by simulated fixes and manual actions.

## Acceptance behavior

- A session moves only along the transitions in its transition table.
- Positioning is false before `start`, after arrival, and after ending. During an active leg, it is enabled only when that leg's `positioningEnabled` setting is true; pausing disables it.
- Every state transition records its source state, destination state, and trigger.
- Arrival uses NAV-6 validation: manual confirmation for either endpoint type, valid GPS within 15 m for 5 continuous seconds for outdoor points, or the future LOC-A2 signal for indoor rooms in automatic mode. Routing proximity alone never completes a trip.
- Outdoor and indoor positioning inputs are gated by their accuracy thresholds; manual guidance advances steps without entering `tracking`.
- A reroute switches the active route immediately, with no preview or accept step, and never ends the trip.

## State model

```mermaid
stateDiagram-v2
    [*] --> planned: plan
    planned --> planned: selectOption
    planned --> started: go
    planned --> ended: cancelled
    started --> started: legEnded / stepAdvanced
    started --> tracking: gpsAccurate / indoorPositionConfident
    started --> rerouting: rerouteRequested
    started --> arrived: arrivalRule / userArrived
    started --> paused: appSuspended
    started --> ended: cancelled
    tracking --> started: legEnded
    tracking --> deviated: offRouteConfirmed
    tracking --> rerouting: rerouteRequested
    tracking --> arrived: arrivalRule / userArrived
    tracking --> paused: appSuspended
    tracking --> ended: cancelled
    deviated --> tracking: backOnRoute
    deviated --> started: legEnded
    deviated --> rerouting: rerouteRequested
    deviated --> arrived: arrivalRule / userArrived
    deviated --> paused: appSuspended
    deviated --> ended: cancelled
    rerouting --> tracking: rerouteSucceeded / rerouteFailed / rerouteDestinationReached
    rerouting --> started: rerouteSucceeded / rerouteFailed / rerouteDestinationReached
    paused --> started: resumed
    paused --> tracking: resumed
    paused --> deviated: resumed
    paused --> ended: cancelled
    paused --> arrived: userArrived
    arrived --> started: arrivalUndone
    arrived --> ended: arrivalScreenDismissed
```

The legal transition set is enforced centrally by `move(to:trigger:)`. The operation-level guards additionally ensure that a transition has a valid cause: for example, `gpsFix` can only be submitted while started on a positioned outdoor leg, and `arrive(by:)` accepts only `userArrived`. Callers cannot submit `arrivalRule` directly; `arrivalGPS` and `indoorArrivalSignal` validate automatic inputs before recording that trigger.

| State | Positioning | Meaning and exits |
| --- | --- | --- |
| `planned` | Off | Baseline route is active and options attach when ranking returns. Option selection stays here; Go starts the session; cancellation ends it. |
| `started` | Per active leg | Guidance has begun, but position is not yet confirmed. A qualifying fix enters tracking. Manual guidance advances `stepIndex` while staying here. A leg change returns here. Cancellation ends it. |
| `tracking` | Per active leg | Position is confirmed. The session can detect deviation, start a reroute, switch legs, pause, accept arrival, or cancel. |
| `deviated` | Per active leg | The positioned user is reported off route. Returning to the route returns to tracking; an automatic reroute is valid only here. A leg change, arrival and cancellation all work from here, so it can't get stuck. |
| `rerouting` | Off | Logged only: the search runs inside one synchronous call, so nothing outside can observe this state. A new route is installed and appended to route history; any other outcome keeps the current route and sets the hold. |
| `paused` | Off | The previous active state is retained and restored on resume. |
| `arrived` | Off | An accepted arrival signal has fired. Dismissing the arrival screen ends the session; `undoArrival` returns to the final step and records nothing. |
| `ended` | Off | Terminal state. |

## State and event records

The `NavigationSession` value stores:

| Property | Purpose |
| --- | --- |
| `id` | Stable UUID created by `plan`; also each route's `tripID`. |
| `destination` | The `ResolvedEndpoint`, never supplied by a reroute caller; fixed for the trip, unless a blocked selected entrance gives way to another door. |
| `destinationPoint` | The route's actual endpoint, which GPS arrival measures against; fixed through option changes and rerouting, unless a blocked selected entrance gives way to another door. |
| `indoorPositioningMode`, `arrivalResult` | Whether an indoor arrival signal can end the trip (`manual`, `suggest` or `automatic`), and the in-memory record of a completed arrival. |
| `constraints` | Step-free and width from planning; exclusions accumulate here. |
| `state` | Current lifecycle state. |
| `leg` | Outdoor or indoor guidance and whether positioning is enabled for it, derived from the route and the planning flags. |
| `activeRoute`, `routeHistory` | Active `Route` and ordered records used; old records stay unchanged and the baseline is always included. |
| `options`, `optionLabels`, `selectedPathID`, `pickedLabels` | Offered routes with the baseline first, effective labels by `pathID`, the picked option, and its labels. Reroutes never overwrite them. |
| `stepIndex` | Progress through `activeRoute.instructions`, across every leg. |
| `holdUntil`, `isHeld(at:)` | When the reroute hold ends; a hold is over at exactly 60 s. |
| `lastRerouteFailure` | The specific cause; clears on a new route, a return to the old route unless that route is known to be blocked, a leg change or `atDestination`. |
| `activeRouteBlocked` | A newly reported element is on the active route; clears when a route is installed. |
| `lastRerouteAt` | Start of the 10 s window for automatic reroutes. |
| `spanTravel` | Direction of travel on each individually excluded edge that was on the active route, for walking out of a blocked span. The first recorded direction stays. |
| `events` | Ordered lifecycle events, each with `from`, `to`, and typed `trigger`. |

Planning records a `plan` event. Selecting an offered option records `selectOption` while remaining planned. Every actual state change is appended by the same guarded transition function that updates `state`, keeping the log in step with the lifecycle. Triggers include `go`, `gpsAccurate`, `indoorPositionConfident`, `stepAdvanced`, `legEnded`, `offRouteConfirmed`, `backOnRoute`, reroute outcomes, `unavailableReported`, `constraintRelaxed`, suspension/resume, arrival, and ending. An operation in the wrong state throws `invalidOperation` before anything changes.

## Operations

| Operation | Valid use | Result |
| --- | --- | --- |
| `plan` | Origin, destination, constraints, positioning flags, search, time, and optionally the indoor positioning mode | Returns a session with its UUID in `planned`, the baseline active and a `plan` event, or a `PlanFailure` wrapping the `baselineRoute` outcome. Exclusions passed in are ignored; positioning is off. |
| `attachOptions` | `planned` (options and labels); `started`, `tracking`, `deviated`, `paused` (baseline labels only); `arrived`, `ended` (no-op) | Stores at most 3 offered paths and the labels per option, minus a baseline's mostly-outdoor. Replaces earlier options, keeping the record of a path offered again; if the selected option is gone, the selection returns to the baseline. |
| `selectOption` | Planned state; `pathID` of the baseline or an offered option | Makes the option active, rederives the leg and appends to route history. Unknown options and selection after start are rejected. |
| `start` | Planned state | Enters `started` with trigger `go`. |
| `gpsFix` | Started outdoor leg with positioning enabled | Requires accuracy ≤20 m and distance to leg ≤30 m; then enters tracking. Invalid or misplaced fixes are rejected without transition. |
| `indoorPosition` | Started indoor leg with positioning enabled | Requires confidence ≥0.8; then enters tracking. |
| `advanceStep` | Started leg with positioning disabled, before the last step | Increments `stepIndex`, records `stepAdvanced`, and remains started. A tap past a leg's last step also ends that leg. |
| `advanceLeg` | Started, tracking, or deviated; outdoor or indoor | Replaces the active leg using the session's flags, jumps to the first step of the next leg of that kind if one is ahead, clears the hold and failure, and enters started. |
| `reportOffRoute` | Tracking; a no-op while held or already deviated | Enters deviated. |
| `reportBackOnRoute` | Started, tracking, or deviated; a no-op with no active hold, no stored failure and not deviated | Clears the hold and failure, unless the route is known to be blocked; returns to tracking from deviated, otherwise records a same-state event. |
| `rerouteOffRoute` | Deviated | Automatic. Gated by the 10 s limit and the hold, which is waived if an origin is now known after a `noKnownOrigin` hold. With no origin, sets the hold and records `noKnownOrigin` without searching. |
| `rerouteBlockedRoute` | Started, tracking, or deviated, while `activeRouteBlocked` | Automatic retry from an outdoor point, gated the same way. |
| `rerouteFromHere` | Started, tracking, or deviated | Manual, from a GPS point or picked room. Never delayed. |
| `rerouteFromDoor` | Started, tracking, or deviated; entrance ID | Manual, from the entrance's inside node. Rejects unknown IDs, non-entrances and exit-only doors. |
| `reportUnavailable` | Started, tracking, or deviated; edges or a reference ID; optional origin | Expands the report, adds the exclusion, and reroutes if the active route is blocked and an origin is known. With no origin, a new element on the route sets the hold; anything else is only recorded. |
| `relaxConstraint` | Started, tracking, or deviated; a constraint that is set; origin | Searches without it and drops it only if a route is found. Never touches exclusions. |
| `pause` / `resume` | Started, tracking, or deviated / paused | Pausing remembers the prior state and turns positioning off; resuming restores that state. |
| `arrive(by:)` | Started, tracking, deviated, or paused; user action only | Enters arrived and turns positioning off. Planned trips are rejected; arrived or ended trips ignore repeated signals. |
| `arrivalGPS` | Started, tracking, or deviated, for an outdoor destination | Records `arrivalRule` after valid fixes within 15 m of `destinationPoint` for 5 continuous seconds. Anything else resets the interval. |
| `indoorArrivalSignal` | Not paused, for an indoor destination in automatic mode | Records `arrivalRule` from the future LOC-A2 signal. |
| `undoArrival` | Arrived | Returns to started on the final step, clears `arrivalResult` and records nothing. An outdoor destination re-arms only after GPS leaves the 15 m radius. |
| `receive` | Started, tracking or deviated on a positioned outdoor leg | Takes a `LocationFix`: starts tracking on a good fix, moves outdoor steps forward and feeds `arrivalGPS`. Bad fixes change nothing, and it never ends a leg. |
| `finishArrival` / `cancel` | Arrived / planned, started, tracking, deviated or paused | Ends after the arrival screen, or ends a session as cancelled. An arrived trip can't be cancelled. |

Reroute operations return a `RerouteResult`: `switched(route)`, `atDestination`, `suppressed`, `recorded` or `keptRoute(failure)`. After a reroute, a session in `tracking` or `deviated` stays in `tracking` if it kept the old route or the new first leg is positioned and the same kind; everything else goes to `started`, so a reroute never skips a leg's accuracy check.

## Leg guidance and positioning

`Leg` records both the type of space and the positioning switch. This keeps lifecycle decisions independent of a sensor implementation:

- A positioned outdoor leg starts GPS when the session starts. It stays in `started` until a simulated GPS fix satisfies both accuracy limits.
- A positioned indoor leg enters tracking when its confidence reaches 0.8.
- A manual indoor or outdoor leg leaves positioning off. `advanceStep()` updates its manual progress while the state stays `started`.
- Positioning is exposed as the derived `positioningRuns` property. It is true only in `started`, `tracking` or `deviated`, and when the active leg enables it. It is false in planned, paused, arrived, and ended.

The session receives manual confirmation through `arrive(by: .userArrived)`, GPS through `arrivalGPS`, and the future LOC-A2 signal through `indoorArrivalSignal`. All share one guarded arrival operation. Automatic arrival records `arrivalRule`; manual confirmation records `userArrived`.

`plan` takes the IOPE-1 resolved destination, and sets `destinationPoint` from the planned baseline's `RoutePath.destinationPoint`. The original coordinate request remains in the resolved destination; the route supplies the actual snapped point or selected entrance. The session does not snap again, and its arrival point remains fixed through option changes and rerouting, unless a selected entrance is reported blocked and another door takes over. GPS accuracy must be 0–20 m, sample gaps and sample age at most 2 s, and time must advance. Leaving the radius, missing or invalid readings, gaps, and pauses reset the five-second interval. Successful arrival records an in-memory result for either endpoint type; cancellation before arrival records none. Persistent storage and UI integration are deferred.

## Implementation layout

| File | Responsibility |
| --- | --- |
| `app/RouteFinder/Sources/RouteFinder/NavigationSession.swift` | Lifecycle states, legs, triggers, session data, guarded operations, the reroute path, positioning derivation, transition/event recording. |
| `app/RouteFinder/Sources/RouteFinder/Route.swift` | The immutable route record and its builder. |
| `app/RouteFinder/Tests/RouteFinderTests/NavigationSessionTests.swift` | Simulated outdoor fixes, manual guidance, arrival, positioning thresholds, pause/resume, cancelling, and rejection cases. |
| `app/RouteFinder/Tests/RouteFinderTests/ReroutingTests.swift` | Options, reroutes, the hold and rate limit, exclusions, blocked spans, doors, and relaxing a constraint. |
| `NAV-1_RESULTS.md` | Implementation summary and verification command. |

No third-party package or platform framework is required by the session type; it uses Foundation UUIDs and dates, and Swift value types. The implementation uses Swift 6 concurrency annotations (`Sendable`) for the state, leg, trigger, event, and session records.

## Verification

`NavigationSessionTests.swift` exercises the lifecycle on sessions built with `plan` on the in-memory test graph:

1. Outdoor positioned trip: choose an option, start, reject a poor GPS fix, accept a qualifying fix, report deviation, fail a reroute, arrive manually, and end. The test checks the trigger log and positioning shutdown.
2. Manual indoor trip: advance a step in started, reject automatic deviation, and arrive without running positioning.
3. Positioned indoor leg: enforce the 0.8 confidence threshold and verify pause/resume restores tracking and positioning.
4. Invalid operations: reject arrival from an unrelated trigger and step advancement before start without mutating state.
5. Manual outdoor leg: advance a step while remaining started and with positioning off.
6. A failed plan passes the baseline's outcome through, and cancelling works from every active state.

`ReroutingTests.swift` covers the rerouting plan's testing table, and needs the same `A2B_FIXTURE` and `A2B_PACKAGE` data as the rest of the suite. Run from `app/RouteFinder`:

```sh
swift test --filter "NavigationSessionTests|ReroutingTests"
```

# NAV-1 Navigation Session: Design and Implementation

Completed · Nov 4, 2026

## Summary

`NavigationSession` owns the lifecycle of one trip from planning through closure. It creates the session ID when the baseline route is planned, keeps the chosen route and route history, selects manual or positioned guidance for the active leg, validates state changes against an explicit transition table, and records events with typed triggers.

The implementation lives in the existing Swift `RouteFinder` package as a platform-independent value type. UI, Core Location, and routing code provide inputs and consume session state; the session itself uses deterministic methods that are directly exercised by simulated fixes and manual actions.

## Acceptance behavior

- A session moves only along the transitions in its transition table.
- Positioning is false before `start`, after arrival, and after ending. During an active leg, it is enabled only when that leg's `positioningEnabled` setting is true; pausing disables it.
- Every state transition records its source state, destination state, and trigger.
- Arrival uses NAV-6 validation: manual confirmation for either endpoint type, valid GPS within 15 m for 5 continuous seconds for outdoor points, or the future LOC-A2 signal for indoor rooms in automatic mode. Routing proximity alone never completes a trip.
- Outdoor and indoor positioning inputs are gated by their accuracy thresholds; manual guidance advances steps without entering `tracking`.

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
    tracking --> started: legEnded
    tracking --> deviated: offRouteConfirmed
    tracking --> rerouting: rerouteRequested
    tracking --> arrived: arrivalRule / userArrived
    tracking --> paused: appSuspended
    deviated --> tracking: backOnRoute
    deviated --> rerouting: rerouteRequested
    deviated --> paused: appSuspended
    deviated --> arrived: arrivalRule / userArrived
    rerouting --> tracking: rerouteSucceeded / rerouteFailed
    rerouting --> started: rerouteSucceeded / rerouteFailed
    rerouting --> arrived: arrivalRule / userArrived
    rerouting --> paused: appSuspended
    paused --> started: resumed
    paused --> tracking: resumed
    paused --> deviated: resumed
    paused --> rerouting: resumed
    paused --> ended: cancelled
    paused --> arrived: userArrived
    arrived --> ended: arrivalScreenDismissed
```

The legal transition set is enforced centrally by `move(to:trigger:)`. The operation-level guards additionally ensure that a transition has a valid cause: for example, `gpsFix` can only be submitted while started on a positioned outdoor leg, and `arrive(by:)` accepts only `userArrived`. Callers cannot submit `arrivalRule` directly; `arrivalGPS` and `indoorArrivalSignal` validate automatic inputs before recording that trigger.

| State | Positioning | Meaning and exits |
| --- | --- | --- |
| `planned` | Off | Baseline route and options are ready. Option selection stays here; Go starts the session; cancellation ends it. |
| `started` | Per active leg | Guidance has begun, but position is not yet confirmed. A qualifying fix enters tracking. Manual guidance advances `stepIndex` while staying here. A leg change returns here. |
| `tracking` | Per active leg | Position is confirmed. The session can detect deviation, start a reroute, switch legs, pause, or accept arrival. |
| `deviated` | Per active leg | The positioned user is reported off route. Returning to the route returns to tracking; a reroute request enters rerouting. |
| `rerouting` | Per active leg | A new route is being requested. Success installs it in route history; failure preserves the current route and sets `rerouteHold`. |
| `paused` | Off | The previous active state is retained and restored on resume. |
| `arrived` | Off | An accepted arrival signal has fired. Dismissing the arrival screen ends the session. |
| `ended` | Off | Terminal state. |

## State and event records

The `NavigationSession` value stores:

| Property | Purpose |
| --- | --- |
| `id` | Stable UUID created by the planning initializer. |
| `state` | Current lifecycle state. |
| `leg` | Outdoor or indoor guidance and whether positioning is enabled for it. |
| `routeID`, `routeHistory` | Active route and ordered routes used; the baseline is always included. |
| `stepIndex` | Progress through manual guidance on the active leg. |
| `rerouteHold` | Records that the last constrained reroute failed. |
| `events` | Ordered lifecycle events, each with `from`, `to`, and typed `trigger`. |

Planning records a `plan` event. Selecting an offered option records `selectOption` while remaining planned. Every actual state change is appended by the same guarded transition function that updates `state`, keeping the log in step with the lifecycle. Triggers include `go`, `gpsAccurate`, `indoorPositionConfident`, `stepAdvanced`, `legEnded`, `offRouteConfirmed`, `backOnRoute`, reroute outcomes, suspension/resume, arrival, and ending.

## Operations

| Operation | Valid use | Result |
| --- | --- | --- |
| Initializer / plan | Create a session with baseline route, offered options, and first leg | Creates the UUID, sets `planned`, seeds route history, and records `plan`; positioning is off. The baseline remains selectable. |
| `selectOption` | Planned state; baseline or offered option | Makes the option active and appends it to route history. Unknown options and selection after start are rejected. |
| `start` | Planned state | Enters `started` with trigger `go`. |
| `gpsFix` | Started outdoor leg with positioning enabled | Requires accuracy ≤20 m and distance to leg ≤30 m; then enters tracking. Invalid or misplaced fixes are rejected without transition. |
| `indoorPosition` | Started indoor leg with positioning enabled | Requires confidence ≥0.8; then enters tracking. |
| `advanceStep` | Started leg with positioning disabled | Increments `stepIndex`, records `stepAdvanced`, and remains started. |
| `advanceLeg` | Started or tracking | Replaces the active leg, resets step progress, and enters started for the next leg. |
| `reportOffRoute` / `reportBackOnRoute` | Tracking / deviated | Enters deviated or returns to tracking. Returning clears the reroute hold. |
| `requestReroute` | Started, tracking, or deviated | Enters rerouting and records the manual request trigger. |
| `rerouteSucceeded` | Rerouting | Replaces the active route, appends it to history, selects the new leg's guidance state, and clears the hold. |
| `rerouteFailed` | Rerouting | Keeps the current route, sets the hold, and returns to the current leg's guidance state. |
| `pause` / `resume` | Active state / paused | Pausing remembers the prior state and turns positioning off; resuming restores that state. |
| `arrive(by:)` | Started, tracking, deviated, rerouting, or paused; user action only | Enters arrived and turns positioning off. Planned trips are rejected; arrived or ended trips ignore repeated signals. |
| `finishArrival` / `cancel` | Arrived / planned or paused | Ends after the arrival screen, or ends a session as cancelled. |

## Leg guidance and positioning

`Leg` records both the type of space and the positioning switch. This keeps lifecycle decisions independent of a sensor implementation:

- A positioned outdoor leg starts GPS when the session starts. It stays in `started` until a simulated GPS fix satisfies both accuracy limits.
- A positioned indoor leg enters tracking when its confidence reaches 0.8.
- A manual indoor or outdoor leg leaves positioning off. `advanceStep()` updates its manual progress while the state stays `started`.
- Positioning is exposed as the derived `positioningRuns` property. It is true only in an active state (`started`, `tracking`, `deviated`, or `rerouting`) and when the active leg enables it. It is false in planned, paused, arrived, and ended.

The session receives manual confirmation through `arrive(by: .userArrived)`, GPS through `arrivalGPS`, and the future LOC-A2 signal through `indoorArrivalSignal`. All share one guarded arrival operation. Automatic arrival records `arrivalRule`; manual confirmation records `userArrived`.

Planning requires the IOPE-1 resolved destination and `routingDestination` from the planned `RoutePath.destinationPoint`. The original coordinate request remains in the resolved destination; the route supplies the actual snapped point or selected entrance. The session does not snap again, and its arrival point remains fixed through option changes and rerouting. GPS accuracy must be 0–20 m, sample gaps and sample age at most 2 s, and time must advance. Leaving the radius, missing or invalid readings, gaps, and pauses reset the five-second interval. Successful arrival records an in-memory result for either endpoint type; cancellation before arrival records none. Persistent storage and UI integration are deferred.

## Implementation layout

| File | Responsibility |
| --- | --- |
| `app/RouteFinder/Sources/RouteFinder/NavigationSession.swift` | Lifecycle states, legs, triggers, session data, guarded operations, positioning derivation, transition/event recording. |
| `app/RouteFinder/Tests/RouteFinderTests/NavigationSessionTests.swift` | Simulated outdoor fixes, manual guidance, rerouting, arrival, positioning thresholds, pause/resume, and rejection cases. |
| `NAV-1_RESULTS.md` | Implementation summary and verification command. |

No third-party package or platform framework is required by the session type; it uses Foundation UUIDs and Swift value types. The implementation uses Swift 6 concurrency annotations (`Sendable`) for the state, leg, trigger, event, and session records.

## Verification

Five Swift Testing cases exercise the lifecycle with synthetic inputs:

1. Outdoor positioned trip: choose an option, start, reject a poor GPS fix, accept a qualifying fix, report deviation, fail a reroute, arrive manually, and end. The test checks the trigger log and positioning shutdown.
2. Manual indoor trip: advance a step in started, reject automatic deviation, and arrive without running positioning.
3. Positioned indoor leg: enforce the 0.8 confidence threshold and verify pause/resume restores tracking and positioning.
4. Invalid operations: reject arrival from an unrelated trigger and step advancement before start without mutating state.
5. Manual outdoor leg: advance a step while remaining started and with positioning off.

Run the focused suite from `app/RouteFinder`:

```sh
swift test --filter NavigationSessionTests
```

All five tests passed during implementation.

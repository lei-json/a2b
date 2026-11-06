# RANK-2 Alternative Route Generation: Design and Implementation

Completed · Nov 4, 2026

## Summary

RANK-2 is implemented as an orchestration and filtering layer over the existing Swift `RouteSearch`. It decides whether the request warrants alternatives, asks the Route Finder for named targeted searches and up to three penalty rounds, and returns the baseline followed by alternatives that pass the RANK-2 speed and distinctness rules.

The Route Finder remains the only component that constructs paths. It resolves the same endpoints and constraints for every search, applies the trip's hard filter, builds a `RoutePath` with a stable `pathID`, and computes its metrics from standard edge costs. RANK-2 uses those paths and metrics to select options; it does not alter path edges or synthesize routes.

## Inputs and result

`RouteRankingEngine.rankRoutes` takes the trip's `Preference` and `WeatherContext`, and `NavigationSession.planTrip` calls the same pipeline when it also needs the paths:

| Input | Meaning |
| --- | --- |
| `preference` | `nil` when no preference is set; `.balanced` and `.stayIndoors` trigger alternatives. `.fastest` with no modifiers always requests the baseline alone. |
| `weather` | Fresh weather above the discomfort threshold triggers comparison when no preference is set. An explicit Fastest blocks it. |
| `fewerFloorChanges` | Enables the no-stairs targeted search when the selected preference asks for fewer floor changes. |

The filter is:

```swift
RouteSearch.distinctAlternatives(_ generated: [RoutePath], baseline: RoutePath) -> [RoutePath]
```

The older public `rankedRoutes`, which only tests called, was removed so that there is one ranking path. The baseline is never filtered and is always offered.

`RoutePath` now carries `RouteMetrics`: standard-cost time in milliseconds, total distance in millimetres, uncovered outdoor time in milliseconds, stair/elevator floor changes, and the ordered buildings visited. It also retains each half-edge's length for overlap calculation. These values are generated when RouteSearch materializes a result, using the standard cost stored on each traversed half-edge rather than the modified search priority.

## Architecture

```mermaid
flowchart LR
    request["Preference + WeatherContext<br/>preference / weather / fewer floors"] --> gate["RANK-2 trigger gate"]
    baseline["Baseline RoutePath"] --> gate
    constraints["Trip Constraints"] --> finder["RouteSearch<br/>AlternativeRequest"]
    gate -->|triggered| finder
    finder --> targets["Targeted searches<br/>all-indoor → exclude-stairs → mostly-outdoor"]
    finder --> penalties["Penalty rounds<br/>1.5× edge costs, up to 3"]
    targets --> paths["RoutePath results<br/>pathID + standard metrics"]
    penalties --> paths
    baseline --> filters["RANK-2 filters<br/>duplicates / time / overlap"]
    paths --> filters
    filters --> result["Baseline + accepted alternatives"]
```

`RouteRankingEngine.swift` owns trigger selection and the request. `Ranking.swift` owns the candidate filter. `RouteFinder.swift` owns the symbolic request, route-path representation, alternative search loop, duplicate path folding, and standard-cost metric computation. `Cost.swift` defines the targeted profiles and penalty factors. `Search.swift` applies profile restrictions and the trip's hard constraints while expanding edges. `Index.swift` retains edge coverage facts needed for outdoor-time metrics.

## Trigger and request selection

RANK-2 calls the Route Finder whenever weather is triggered or a non-Fastest preference exists. An explicit `.fastest` blocks the weather trigger (4.8.11). Step-free and width constraints do not trigger alternatives; they are passed unchanged to RouteFinder when a trigger exists.

For a triggered request, RANK-2 constructs:

```swift
AlternativeRequest(
    allIndoor: true,
    mostlyOutdoor: true,
    excludeStairs: request.fewerFloorChanges,
    penaltyRounds: 3
)
```

The fixed targeted-search order is all-indoor, exclude-stairs, then mostly-outdoor. The all-indoor profile finds paths without uncovered outdoor exposure and can use covered outdoor segments, including from a floorless GPS endpoint. The mostly-outdoor profile is enabled for the checked-in CX-1 outdoor graph.

## RouteFinder search behavior

### Targeted paths

Each targeted profile changes how the Route Finder explores the same resolved trip:

| Order | Profile | Behavior |
| --- | --- | --- |
| 1 | `all-indoor` | Excludes uncovered outdoor and entrance-link segments, while retaining covered segments, so any returned path has zero outdoor time. |
| 2 | `exclude-stairs` | Excludes stair edges while retaining the trip's original constraints. Requested when fewer floor changes are preferred. |
| 3 | `mostly-outdoor` | Allows only edges owned by the origin or destination buildings, plus edges without a building owner such as outdoor paths and connectors. Indoor edges outside those endpoint buildings are filtered out. The profile also applies the existing four-times indoor cost multiplier and connector surcharge. |

The mostly-outdoor building restriction turns the endpoint-building condition into an edge rule. If a path that avoids every other building exists under the trip's constraints, this search is limited to the graph formed by those edges and can find such a path. If no such path exists, the targeted search returns no result.

### Penalty paths

After targeted searches, RouteFinder performs at most three penalty rounds. Every baseline edge begins at a factor of 1.5. In later rounds, an edge used by each earlier kept penalty route receives another 1.5 factor, producing factors 1.5, 2.25, or 3.375. The cost profile only raises path costs; it does not remove edges or change constraints. Targeted paths do not add to the penalty counts. Repeating an earlier path ends the penalty loop because another round would not create a new route.

### Route validity and path identity

All alternative searches call the same A* implementation with `trip.filter`, which carries step-free, width, access, direction, and exclusion rules from the original trip. A cost profile may add targeted restrictions but cannot relax the filter. Every returned path is materialized by RouteFinder and receives the existing SHA-256 `pathID` over its map checksum and ordered half-edges.

Within RouteFinder, a path whose ID matches the baseline is folded into `baselineLabels`; a duplicate of an earlier alternative is folded into that path's labels. RANK-2 also initializes its seen-ID set with the baseline and guards its final candidate list, keeping the output unique by `pathID`.

## Standard-cost metrics

Search profiles affect which path is found, not the metrics reported for it. `makePath` computes each result from the traversed `Half` records, whose `cost` and `lengthMM` are the standard values:

- `timeMS` is the sum of standard edge costs, including normal transition and floor-change costs.
- `distanceMM` is the sum of the traversed half-edge lengths, including split-edge parts.
- `outdoorTimeMS` sums standard costs for uncovered `outdoor` and `entranceLink` edges.
- `floorChanges` counts traversed stair and elevator edges.
- `buildings` records each consecutive building visit along the path.

`RoutePath.costMS` is assigned from `metrics.timeMS`, keeping the search result's public time aligned with its recomputed standard-cost metric. Each half-edge's length is retained alongside the path so overlap can be computed accurately for GPS paths split into temporary parts.

## RANK-2 filtering

The baseline is inserted into the kept list first and never removed. Each candidate from RouteFinder is then processed in search order:

1. Skip any `pathID` already seen, including the baseline ID.
2. Drop routes whose normal-cost time exceeds `1.5 × baseline time + 5 minutes`. The comparison uses integer arithmetic (`2 × candidate ≤ 3 × baseline + 600,000 ms`) so the threshold is deterministic.
3. Compare the candidate with every kept route. Shared path length is measured by matching `(edgeID, part)` regardless of travel direction, summing the shorter recorded length for each shared segment. The overlap ratio uses the shorter route's total length as the denominator, making this pairwise comparison symmetric. Drop a candidate if the shared length is strictly greater than 80% of that denominator.
4. Keep a targeted result that exceeds the overlap threshold only when it differs from every kept route by at least 30 seconds of outdoor time or by at least one floor change. This retains a materially different route found specifically for the targeted property.

Penalty results receive no overlap exemption; they are retained only when they provide a sufficiently distinct route under the common filter.

## Implementation layout

| File | Responsibility |
| --- | --- |
| `app/RouteFinder/Sources/RouteFinder/Ranking.swift` | Preference/weather gate, search request, baseline-first ordering, slowness filter, targeted novelty exemption, and pairwise overlap filter. |
| `app/RouteFinder/Sources/RouteFinder/RouteFinder.swift` | Symbolic alternative request API, alternative search loop, duplicate folding, `RouteMetrics`, and standard-cost path materialization. |
| `app/RouteFinder/Sources/RouteFinder/Cost.swift` | Search labels, fixed target order, targeted cost profiles, building restriction, and 1.5× cumulative penalty factors. |
| `app/RouteFinder/Sources/RouteFinder/Search.swift` | Applies building/profile restrictions together with the original hard trip filter. |
| `app/RouteFinder/Sources/RouteFinder/Index.swift` | Retains `covered` on edge facts for exposed outdoor-time calculation. |
| `app/RouteFinder/Tests/RouteFinderTests/RankingTests.swift` | Trigger behavior, baseline-only behavior, indoor/outdoor candidates, floorless covered paths, distinctness, overlap, standard metrics, and constraint preservation. |

## Verification

Six `RankingTests` passed. The existing `targetedAlternatives` RouteFinder regression passed, as did the cost-profile and label tests in `CostTests`. The penalty-round regression test was also selected, but it requires `A2B_FIXTURE`, which was not set in the test environment.

Focused RANK-2 tests:

```sh
cd app/RouteFinder
swift test --filter RankingTests
```

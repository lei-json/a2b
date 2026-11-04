@testable import RouteFinder
import Testing

@Test func untriggeredRankingReturnsOnlyBaselineEvenWithStepFreeConstraints() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let constraints = Constraints(stepFree: true)
    let origin = Endpoint(node: 3), destination = Endpoint(node: 15)
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: constraints).path)
    let ranked = finder.rankedRoutes(from: origin, to: destination, constraints: constraints, baseline: baseline,
                                     request: RankingRequest(preference: nil))
    #expect(ranked == [baseline])
}

@Test func triggeredRankingKeepsDistinctFinderRoutesAndIncludesIndoorAndMostlyOutdoorOptions() throws {
    let graph = outdoorGraph()
    let finder = try RouteSearch.build(graph).get()
    let origin = Endpoint(node: 3), destination = Endpoint(node: 15)
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let ranked = finder.rankedRoutes(from: origin, to: destination, constraints: none, baseline: baseline,
                                     request: RankingRequest(preference: .balanced, fewerFloorChanges: true))

    #expect(ranked.first == baseline)
    #expect(Set(ranked.map(\.pathID)).count == ranked.count)
    #expect(ranked.contains { $0.metrics.outdoorTimeMS == 0 })
    let mostlyOutdoor = ranked.filter { $0.labels.contains(.mostlyOutdoor) }
    #expect(!mostlyOutdoor.isEmpty)
    #expect(mostlyOutdoor.allSatisfy { Set($0.metrics.buildings).isSubset(of: ["A", "B"]) })
    #expect(ranked.allSatisfy { $0.costMS == $0.metrics.timeMS })
    #expect(ranked.contains { Set($0.metrics.buildings).isSubset(of: ["A", "B"]) })
    for first in ranked.indices {
        for second in ranked.indices where second > first {
            let a = ranked[first], b = ranked[second]
            let bSegments = Dictionary(uniqueKeysWithValues: zip(b.halfEdges, b.segmentLengthsMM).map {
                ("\($0.edgeID):\($0.part)", $1)
            })
            let shared = zip(a.halfEdges, a.segmentLengthsMM).reduce(0) { total, segment in
                total + (bSegments["\(segment.0.edgeID):\(segment.0.part)"].map { min(segment.1, $0) } ?? 0)
            }
            let shorter = min(a.metrics.distanceMM, b.metrics.distanceMM)
            let isNovelTarget = !Set([SearchLabel.allIndoor, .excludeStairs, .mostlyOutdoor]).isDisjoint(with: b.labels)
                && (abs(a.metrics.outdoorTimeMS - b.metrics.outdoorTimeMS) >= 30_000
                    || a.metrics.floorChanges != b.metrics.floorChanges)
            #expect(isNovelTarget || Int64(shared) * 5 <= Int64(shorter) * 4)
        }
    }
}

@Test func weatherTriggerRequestsAlternativesEvenWithFastestPreference() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let origin = Endpoint(node: 3), destination = Endpoint(node: 15)
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let ranked = finder.rankedRoutes(from: origin, to: destination, constraints: none, baseline: baseline,
                                     request: RankingRequest(preference: .fastest, weatherTriggered: true))
    #expect(ranked.count > 1)
}

@Test func weatherAloneTriggersAlternatives() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let origin = Endpoint(node: 3), destination = Endpoint(node: 15)
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let ranked = finder.rankedRoutes(from: origin, to: destination, constraints: none, baseline: baseline,
                                     request: RankingRequest(preference: nil, weatherTriggered: true))
    #expect(ranked.count > 1)
}

@Test func allIndoorSearchFindsZeroExposurePathFromFloorlessEndpoints() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let origin = Endpoint(x: 14, y: 1), destination = Endpoint(x: 18, y: 1)
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let alternatives = finder.alternativeRoutes(from: origin, to: destination, constraints: none, baseline: baseline,
                                                request: try #require(AlternativeRequest(allIndoor: true)))
    #expect(baseline.metrics.outdoorTimeMS == 0)
    #expect(alternatives.baselineLabels.contains(.allIndoor))
}

@Test func everyRankedRouteKeepsTheTripConstraints() throws {
    let graph = outdoorGraph()
    let finder = try RouteSearch.build(graph).get()
    let constraints = Constraints(stepFree: true)
    let origin = Endpoint(node: 3), destination = Endpoint(node: 15)
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: constraints).path)
    let ranked = finder.rankedRoutes(from: origin, to: destination, constraints: constraints, baseline: baseline,
                                     request: RankingRequest(preference: .balanced))
    let stepFree = Dictionary(uniqueKeysWithValues: graph.edges.map { ($0.edgeID, $0.stepFree) })
    #expect(ranked.allSatisfy { route in route.halfEdges.allSatisfy { stepFree[$0.edgeID] == true } })
}


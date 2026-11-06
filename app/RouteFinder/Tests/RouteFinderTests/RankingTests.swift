@testable import RouteFinder
import Foundation
import Testing

private let origin = Endpoint(node: 3), destination = Endpoint(node: 15)

private func distinct(_ finder: RouteSearch, constraints: Constraints = none, fewerFloorChanges: Bool = false) throws -> [RoutePath] {
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: constraints).path)
    let found = finder.alternativeRoutes(from: origin, to: destination, constraints: constraints, baseline: baseline,
        request: try #require(AlternativeRequest(allIndoor: true, mostlyOutdoor: true, excludeStairs: fewerFloorChanges, penaltyRounds: 3)))
    return [baseline] + RouteSearch.distinctAlternatives(found.paths, baseline: baseline)
}

private func badWeather() -> WeatherContext {
    WeatherContext(status: .fresh, temperatureC: -15, feelsLikeC: -15, precipKind: .snow, precipIntensity: .heavy, windMps: 20, discomfort: 0.9)
}

@Test func untriggeredRankingReturnsOnlyBaselineEvenWithStepFreeConstraints() async throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let constraints = Constraints(stepFree: true)
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: constraints).path)
    let ranked = await RouteRankingEngine.rankRoutes(tripId: "t", search: finder, origin: origin, destination: destination,
                                                     constraints: constraints, baseline: baseline)
    #expect(ranked.status == .baselineOnly && ranked.options.map(\.routeId) == [baseline.pathID])
}

@Test func triggeredRankingKeepsDistinctFinderRoutesAndIncludesIndoorAndMostlyOutdoorOptions() throws {
    let graph = outdoorGraph()
    let finder = try RouteSearch.build(graph).get()
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let ranked = try distinct(finder, fewerFloorChanges: true)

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

@Test func explicitFastestBlocksAlternativesEvenInBadWeather() async throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let ranked = await RouteRankingEngine.rankRoutes(tripId: "t", search: finder, origin: origin, destination: destination,
                                                     baseline: baseline, preference: Preference(preset: .fastest), weather: badWeather())
    #expect(ranked.status == .baselineOnly && ranked.fallbackReason == "fastest_blocks_alternatives")
    #expect(ranked.options.first?.explanation == "Fastest route")
}

@Test func weatherAloneTriggersAlternativesAndNamesTheWeather() async throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    let (from, to) = (Endpoint(x: 276498, y: 4685981, maxSnapDistanceM: 20), Endpoint(node: try graph.node("DOW-2114")))
    let baseline = try #require(finder.baselineRoute(from: from, to: to, constraints: none).path)
    let ranked = await RouteRankingEngine.rankRoutes(tripId: "t", search: finder, origin: from, destination: to,
                                                     baseline: baseline, weather: badWeather())
    #expect(ranked.trigger == .weather && ranked.options.count > 1)
    let prefixes = TradeoffExplainer.DiscomfortFactor.allCases.map(\.prefix)
    #expect(ranked.options.allSatisfy { option in prefixes.contains { option.explanation?.hasPrefix($0) == true } })
}

@Test func aBaselineLeftAloneByPruningHasItsOwnText() async throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let ranked = await RouteRankingEngine.rankRoutes(tripId: "t", search: finder, origin: origin, destination: destination,
                                                     baseline: baseline, preference: Preference(preset: .balanced))
    #expect(ranked.options.count == 1 && ranked.options[0].explanation == "Fastest route, no alternatives found")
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
    let ranked = try distinct(finder, constraints: Constraints(stepFree: true))
    let stepFree = Dictionary(uniqueKeysWithValues: graph.edges.map { ($0.edgeID, $0.stepFree) })
    #expect(ranked.allSatisfy { route in route.halfEdges.allSatisfy { stepFree[$0.edgeID] == true } })
}

@Test func aNearDuplicateAlternativeIsDropped() throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    var copy = baseline
    copy.labels = [.penalty(1)]
    #expect(RouteSearch.distinctAlternatives([copy], baseline: baseline).isEmpty)
}

@Test func theBudgetCoversTheAlternativesSearch() async throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let ranked = await RouteRankingEngine.rankRoutes(tripId: "t", search: finder, origin: origin, destination: destination,
                                                     baseline: baseline, preference: Preference(preset: .balanced),
                                                     timeoutSeconds: 0.01, operationDelayNanoseconds: 2_000_000_000)
    #expect(ranked.status == .baselineOnly && ranked.fallbackReason == "timeout_exceeded")
}

@Test func aCancelledAlternativesSearchStopsBetweenSearches() async throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let request = try #require(AlternativeRequest(allIndoor: true, mostlyOutdoor: true, penaltyRounds: 3))
    let task = Task { () -> Alternatives in
        while !Task.isCancelled { await Task.yield() }
        return finder.alternativeRoutes(from: origin, to: destination, constraints: none, baseline: baseline, request: request)
    }
    task.cancel()
    let found = await task.value
    #expect(found.paths.isEmpty && found.baselineLabels.isEmpty)
}

@Test func stairsCountTowardTheCandidate() throws {
    let (graph, finder) = try loadFinder("A2B_FIXTURE")
    let path = try #require(finder.baselineRoute(from: Endpoint(node: try graph.node("DOW-101")),
                                                 to: Endpoint(node: try graph.node("DOW-201")), constraints: none).path)
    #expect(RouteCandidate(path: path).stairFloors == 1)
}

@Test func aLoneBaselineHasItsOwnText() async throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let baseline = try #require(finder.baselineRoute(from: origin, to: destination, constraints: none).path)
    let ranked = await RouteRankingEngine.rankRoutes(tripId: "t", search: finder, origin: origin, destination: destination, baseline: baseline)
    #expect(ranked.options.first?.explanation == "Fastest route")
    let candidate = RouteCandidate(path: baseline, isBaseline: true)
    let empty = RouteRankingEngine.rankSync(tripId: "t", baseline: candidate, alternatives: [], preference: Preference(preset: .balanced))
    #expect(empty.options.first?.explanation == "Fastest route, no alternatives found")
}

private let planManual = NavigationSession.Positioning(outdoor: false, indoor: false)
private func at(_ node: Int, _ type: EndpointType = .indoorRoom) -> ResolvedEndpoint {
    ResolvedEndpoint(type: type, endpoint: Endpoint(node: node), room: nil)
}

@Test func planningATripGivesASessionWithRankedOptionsAndTheTopPickSelected() async throws {
    let (graph, finder) = try loadFinder("A2B_PACKAGE")
    let room = try #require(graph.directory.rooms.first { $0.roomID == "DOW-2114" })
    let planned = try await NavigationSession.planTrip(
        origin: ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: 276498, y: 4685981, maxSnapDistanceM: 20), room: nil),
        destination: ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: room.nodeID), room: room), constraints: none,
        preference: Preference(preset: .balanced), positioning: planManual, search: finder, now: .now).get()
    #expect(planned.options.count > 1)
    #expect(planned.options.map(\.route.path.pathID) == planned.ranking.options.map(\.routeId))
    #expect(planned.options.allSatisfy { $0.explanation != nil })
    #expect(planned.session.selectedPathID == planned.options[0].route.path.pathID)
    #expect(planned.session.activeRoute.path.pathID == planned.options[0].route.path.pathID)
    #expect(planned.session.state == .planned)
}

@Test func planningWithFastestOffersTheBaselineAlone() async throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let planned = try await NavigationSession.planTrip(origin: at(3), destination: at(15), constraints: none,
        preference: Preference(preset: .fastest), positioning: planManual, search: finder, now: .now).get()
    #expect(planned.options.count == 1 && planned.options[0].explanation == "Fastest route")
    #expect(planned.session.options.count == 1)
}

@Test func planningPassesABaselineFailureThrough() async throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let result = await NavigationSession.planTrip(origin: at(3), destination: at(99_999), constraints: none,
        preference: nil, positioning: planManual, search: finder, now: .now)
    #expect(throws: NavigationSession.PlanFailure(outcome: .unresolvedEndpoint)) { try result.get() }
}

/// Ranking searches all-indoor on every run now, so a baseline that happens to be all-indoor mustn't hold a Balanced
/// user to indoor reroutes they never asked for.
@Test func onlyStayIndoorsKeepsTheAllIndoorLabelOnABaseline() async throws {
    let finder = try RouteSearch.build(outdoorGraph()).get()
    let (from, to) = (at(11), at(3))
    let balanced = try await NavigationSession.planTrip(origin: from, destination: to, constraints: none,
        preference: Preference(preset: .balanced), positioning: planManual, search: finder, now: .now).get()
    let indoors = try await NavigationSession.planTrip(origin: from, destination: to, constraints: none,
        preference: Preference(preset: .stayIndoors), positioning: planManual, search: finder, now: .now).get()
    #expect(balanced.session.activeRoute.path.metrics.outdoorTimeMS == 0)
    #expect(!balanced.session.pickedLabels.contains(.allIndoor))
    #expect(indoors.session.pickedLabels.contains(.allIndoor))
}

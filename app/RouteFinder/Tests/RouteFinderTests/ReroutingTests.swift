import Foundation
import MapStore
@testable import RouteFinder
import Testing

private typealias Session = NavigationSession
private typealias SessionError = NavigationSession.SessionError

private let t0 = Date(timeIntervalSinceReferenceDate: 0)
private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

private func room(_ node: Int, isPrivate: Bool = false) -> ResolvedEndpoint {
    ResolvedEndpoint(type: .indoorRoom, endpoint: Endpoint(node: node, isPrivateRoom: isPrivate), room: nil)
}
private func gps(_ x: Double, _ y: Double) -> ResolvedEndpoint {
    ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(x: x, y: y, maxSnapDistanceM: 20), room: nil)
}
private let nowhere = room(999_999)
private let farOutdoors = gps(20, -100)

private let manual = Session.Positioning(outdoor: false, indoor: false)
private let withGPS = Session.Positioning(outdoor: true, indoor: false)

private func newTestGraph() throws -> (graph: MapGraph, search: RouteSearch) {
    let graph = reroutingGraph()
    return (graph, try RouteSearch.build(graph).get())
}

private func plan(_ search: RouteSearch, from origin: ResolvedEndpoint, to destination: ResolvedEndpoint,
                  constraints: Constraints = Constraints(), positioning: Session.Positioning = manual) throws -> Session {
    try Session.plan(origin: origin, destination: destination, constraints: constraints, positioning: positioning,
                     search: search, now: t0).get()
}

/// A positioned outdoor session already tracking, on its way from (16, 1) to B-101.
private func tracking(_ search: RouteSearch) throws -> Session {
    var session = try plan(search, from: gps(16, 1), to: room(15), positioning: withGPS)
    try session.start()
    try session.gpsFix(accuracyM: 5, distanceToLegM: 1)
    return session
}

private func deviated(_ search: RouteSearch) throws -> Session {
    var session = try tracking(search)
    try session.reportOffRoute(now: t0)
    return session
}

private func edgeIDs(_ route: Route) -> [Int] { route.path.halfEdges.map(\.edgeID) }

extension Session.RerouteResult {
    fileprivate var route: Route? {
        if case .switched(let route) = self { route } else { nil }
    }
}

/// Every excluded edge on the route is walked against its recorded direction, and has one.
private func walksOnlyAgainstTravel(_ session: Session, _ route: Route) -> Bool {
    route.path.halfEdges.allSatisfy { half in
        guard session.constraints.excludedEdges.contains(half.edgeID) else { return true }
        return session.spanTravel[half.edgeID].map { $0 != half.forward } ?? false
    }
}

// MARK: - The new route

@Test func rerouteIsAValidRouteToTheSameDestination() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    let destination = room(try graph.node("DOW-501")), origin = room(try graph.node("DOW-201"))
    var session = try plan(search, from: room(try graph.node("DOW-101")), to: destination)
    try session.start()
    let route = try #require(try session.rerouteFromHere(origin: origin, now: at(1), search: search).route)
    #expect(route.path.nodeIDs.last == (try graph.node("DOW-501")))
    #expect(route.path.nodeIDs.first == (try graph.node("DOW-201")))
    let direct = try #require(search.baselineRoute(from: origin.endpoint, to: destination.endpoint, constraints: Constraints()).path)
    #expect(route.path.costMS == direct.costMS)
    #expect(session.activeRoute == route)
}

@Test func previousRouteIsKeptUnchanged() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    var session = try plan(search, from: room(try graph.node("DOW-101")), to: room(try graph.node("DOW-501")))
    let baseline = session.activeRoute
    try session.start()
    let origin = room(try graph.node("DOW-201"))
    let route = try #require(try session.rerouteFromHere(origin: origin, now: at(1), search: search).route)
    #expect(session.routeHistory == [baseline, route])
    #expect(baseline.role == .baseline && baseline.supersedes == nil && baseline.rerouteReason == nil)
    #expect(route.role == .reroute && route.supersedes == baseline.routeID && route.rerouteReason == .userRequest)
    #expect(route.tripID == session.id && baseline.tripID == session.id)
    #expect(route.origin == origin.endpoint && route.createdAt == at(1))
    #expect(route.routeID != baseline.routeID)
    #expect(route.packageChecksum == graph.checksum)
    #expect(route.costProfile == .standard)
}

@Test func repeatedPathGetsANewRecord() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: room(3), to: room(15))
    try session.start()
    let route = try #require(try session.rerouteFromHere(origin: room(3), now: at(1), search: search).route)
    #expect(route.path.pathID == session.routeHistory[0].path.pathID)
    #expect(route.routeID != session.routeHistory[0].routeID)
}

@Test func targetedProfileSurvivesAFallback() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: room(3), to: room(15))
    let alternatives = search.alternativeRoutes(from: Endpoint(node: 3), to: Endpoint(node: 15), constraints: Constraints(),
                                                baseline: session.activeRoute.path, request: try #require(AlternativeRequest(allIndoor: true, mostlyOutdoor: true)))
    #expect(alternatives.baselineLabels == [.allIndoor])
    session.attachOptions(offeredPaths: [session.activeRoute.path] + alternatives.paths,
                          baselineLabels: alternatives.baselineLabels, now: t0, search: search)
    try session.start()
    let fellBack = try #require(try session.rerouteFromHere(origin: gps(16, 1), now: at(1), search: search).route)
    #expect(fellBack.path.labels == [.standard])
    #expect(session.pickedLabels.contains(.allIndoor))
    let next = try #require(try session.rerouteFromHere(origin: room(3), now: at(2), search: search).route)
    #expect(next.path.labels == [.allIndoor])
}

@Test func baselineKeepsAllIndoorButNotMostlyOutdoor() throws {
    let (_, search) = try newTestGraph()
    let request = try #require(AlternativeRequest(allIndoor: true, mostlyOutdoor: true))
    var outside = try plan(search, from: gps(24, 1), to: room(11))
    let outsideAlternatives = search.alternativeRoutes(from: Endpoint(x: 24, y: 1, maxSnapDistanceM: 20), to: Endpoint(node: 11),
                                                       constraints: Constraints(), baseline: outside.activeRoute.path, request: request)
    #expect(outsideAlternatives.baselineLabels.contains(.mostlyOutdoor))
    outside.attachOptions(offeredPaths: [outside.activeRoute.path], baselineLabels: outsideAlternatives.baselineLabels,
                          now: t0, search: search)
    #expect(!outside.pickedLabels.contains(.mostlyOutdoor))
    try outside.start()
    let route = try #require(try outside.rerouteFromHere(origin: room(3), now: at(1), search: search).route)
    #expect(route.path.costMS == 21_925)
    // The label kept would have priced the same reroute at about 48 s.
    let kept = try #require(search.reroute(from: Endpoint(node: 3), to: Endpoint(node: 11), constraints: Constraints(),
                                           pickedLabels: [.mostlyOutdoor]).path)
    #expect(kept.costMS == 48_135)

    var inside = try plan(search, from: room(3), to: room(11))
    let insideAlternatives = search.alternativeRoutes(from: Endpoint(node: 3), to: Endpoint(node: 11), constraints: Constraints(),
                                                      baseline: inside.activeRoute.path, request: request)
    inside.attachOptions(offeredPaths: [], baselineLabels: insideAlternatives.baselineLabels, now: t0, search: search)
    #expect(inside.pickedLabels.contains(.allIndoor))
}

// MARK: - Options

/// Door A-E-MAIN to B-101: the baseline goes outdoors first and the all-indoor option doesn't.
private func sessionWithOptions(_ search: RouteSearch) throws -> (session: Session, alternative: RoutePath) {
    var session = try plan(search, from: room(5), to: room(15))
    let alternatives = search.alternativeRoutes(from: Endpoint(node: 5), to: Endpoint(node: 15), constraints: Constraints(),
                                                baseline: session.activeRoute.path, request: try #require(AlternativeRequest(allIndoor: true)))
    session.attachOptions(offeredPaths: [session.activeRoute.path] + alternatives.paths,
                          baselineLabels: alternatives.baselineLabels, now: t0, search: search)
    return (session, alternatives.paths[0])
}

@Test func selectOptionFindsByPathRederivesTheLegAndRejectsTheUnoffered() throws {
    let (_, search) = try newTestGraph()
    var (session, alternative) = try sessionWithOptions(search)
    let baseline = session.options[0]
    #expect(session.leg == .outdoor(positioningEnabled: false))
    try session.selectOption(alternative.pathID)
    #expect(session.activeRoute.path.pathID == alternative.pathID)
    #expect(session.activeRoute.role == .alternative)
    #expect(session.leg == .indoor(positioningEnabled: false))
    #expect(throws: SessionError.unknownOption) { try session.selectOption("never-offered") }
    try session.selectOption(baseline.path.pathID)
    #expect(session.activeRoute == baseline)
    #expect(session.leg == .outdoor(positioningEnabled: false))
    #expect(session.routeHistory.map(\.routeID) == [baseline.routeID, session.routeHistory[1].routeID, baseline.routeID])
    try session.start()
    #expect(throws: SessionError.invalidOperation) { try session.selectOption(baseline.path.pathID) }
}

@Test func selectingBackToTheBaselineKeepsItsAllIndoorLabel() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: room(3), to: room(15))
    let baseline = session.activeRoute.path
    let alternatives = search.alternativeRoutes(from: Endpoint(node: 3), to: Endpoint(node: 15), constraints: Constraints(),
                                                baseline: baseline, request: try #require(AlternativeRequest(allIndoor: true, mostlyOutdoor: true)))
    session.attachOptions(offeredPaths: [baseline] + alternatives.paths, baselineLabels: alternatives.baselineLabels,
                          now: t0, search: search)
    try session.selectOption(alternatives.paths[0].pathID)
    #expect(session.pickedLabels == [.mostlyOutdoor])
    try session.selectOption(baseline.pathID)
    #expect(session.pickedLabels.contains(.allIndoor))
}

@Test func attachOptionsReplacesKeepsRecordsAndFallsBack() throws {
    let (_, search) = try newTestGraph()
    var (session, alternative) = try sessionWithOptions(search)
    let baseline = session.options[0]
    #expect(session.options.count == 2)
    let record = session.options[1]

    session.attachOptions(offeredPaths: [alternative, baseline.path], baselineLabels: [], now: at(1), search: search)
    #expect(session.options == [baseline, record])

    try session.selectOption(alternative.pathID)
    session.attachOptions(offeredPaths: [baseline.path], baselineLabels: [], now: at(2), search: search)
    #expect(session.options == [baseline])
    #expect(session.activeRoute == baseline)
    #expect(session.selectedPathID == baseline.path.pathID)
    #expect(session.leg == .outdoor(positioningEnabled: false))
    #expect(session.optionLabels[alternative.pathID] == nil)
}

@Test func attachOptionsAfterGoAppliesOnlyTheBaselineLabels() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: room(3), to: room(15))
    let baseline = session.activeRoute
    let alternatives = search.alternativeRoutes(from: Endpoint(node: 3), to: Endpoint(node: 15), constraints: Constraints(),
                                                baseline: baseline.path, request: try #require(AlternativeRequest(allIndoor: true, mostlyOutdoor: true)))
    try session.start()
    session.attachOptions(offeredPaths: alternatives.paths, baselineLabels: [.allIndoor], now: at(1), search: search)
    #expect(session.options == [baseline])
    #expect(session.pickedLabels.contains(.allIndoor))
    #expect(throws: SessionError.invalidOperation) { try session.selectOption(alternatives.paths[0].pathID) }

    var paused = try plan(search, from: room(3), to: room(15))
    try paused.start()
    try paused.pause()
    paused.attachOptions(offeredPaths: alternatives.paths, baselineLabels: [.excludeStairs, .mostlyOutdoor], now: at(1), search: search)
    #expect(paused.options.count == 1)
    #expect(paused.pickedLabels == [.standard, .excludeStairs])
    try paused.resume()

    var arrived = try plan(search, from: room(3), to: room(15))
    try arrived.start()
    try arrived.arrive(by: .userArrived)
    arrived.attachOptions(offeredPaths: alternatives.paths, baselineLabels: [.allIndoor], now: at(1), search: search)
    #expect(arrived.pickedLabels == [.standard])
    try arrived.finishArrival()
    arrived.attachOptions(offeredPaths: alternatives.paths, baselineLabels: [.allIndoor], now: at(1), search: search)
    #expect(arrived.pickedLabels == [.standard])
    #expect(arrived.state == .ended)
}

@Test func exclusionsPassedToPlanAreIgnored() throws {
    let (_, search) = try newTestGraph()
    let session = try plan(search, from: gps(16, 1), to: room(15),
                           constraints: Constraints(stepFree: true, minWidthM: 0.9, excludedEdges: [18, 19], excludedVerticalLinks: ["A-RAMP-1"]))
    #expect(session.constraints == Constraints(stepFree: true, minWidthM: 0.9))
    #expect(session.spanTravel.isEmpty)
    #expect(edgeIDs(session.activeRoute).contains(18))
}

// MARK: - Rate limit, hold and gates

@Test func rateLimitDropsAutomaticReroutesButNeverManualOnes() throws {
    let (_, search) = try newTestGraph()
    var session = try deviated(search)
    #expect(try session.rerouteOffRoute(origin: gps(17, 1), now: at(0), search: search).route != nil)
    #expect(session.state == .tracking)
    try session.reportOffRoute(now: at(1))
    #expect(session.state == .deviated)
    #expect(try session.rerouteFromHere(origin: gps(18, 1), now: at(1), search: search).route != nil)
    try session.reportOffRoute(now: at(2))
    #expect(try session.rerouteOffRoute(origin: gps(19, 1), now: at(10.9), search: search) == .suppressed)
    #expect(session.state == .deviated)
    let before = session.activeRoute
    #expect(try session.rerouteOffRoute(origin: gps(19, 1), now: at(10.9), search: search) == .suppressed)
    #expect(session.activeRoute == before)
    #expect(session.lastRerouteAt == at(1))
    #expect(try session.rerouteOffRoute(origin: gps(19, 1), now: at(11), search: search).route != nil)
    #expect(session.lastRerouteAt == at(11))
}

@Test func rateLimitBoundaryIsExactlyTenSeconds() throws {
    let (_, search) = try newTestGraph()
    var session = try deviated(search)
    #expect(try session.rerouteOffRoute(origin: gps(17, 1), now: at(0), search: search).route != nil)
    try session.reportOffRoute(now: at(1))
    #expect(try session.rerouteOffRoute(origin: gps(18, 1), now: at(9.9), search: search) == .suppressed)
    #expect(try session.rerouteOffRoute(origin: gps(18, 1), now: at(10), search: search).route != nil)
}

@Test func failedSearchesStartTheRateLimitWindow() throws {
    let (_, search) = try newTestGraph()
    var session = try tracking(search)
    #expect(try session.rerouteFromHere(origin: nowhere, now: at(0), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(session.lastRerouteAt == at(0))
}

@Test func holdSuppressesEndsAtSixtySecondsAndFailedAttemptsRestartIt() throws {
    let (_, search) = try newTestGraph()
    var session = try deviated(search)
    #expect(try session.rerouteOffRoute(origin: farOutdoors, now: at(0), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(session.state == .tracking)
    #expect(session.isHeld(at: at(59.9)))
    #expect(!session.isHeld(at: at(60)))
    try session.reportOffRoute(now: at(59.9))
    #expect(session.state == .tracking)
    try session.reportOffRoute(now: at(60))
    #expect(session.state == .deviated)

    // The window has opened long before, so only the hold could suppress, and it no longer does at 60 s.
    #expect(try session.rerouteOffRoute(origin: farOutdoors, now: at(60), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(session.isHeld(at: at(119.9)))
    #expect(try session.rerouteFromHere(origin: nowhere, now: at(100), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(session.isHeld(at: at(159.9)))
    #expect(!session.isHeld(at: at(160)))
}

@Test func holdSuppressesAutomaticReroutesOutsideTheWindow() throws {
    let (_, search) = try newTestGraph()
    var session = try tracking(search)
    // A search that fails while the route is blocked: the hold outlasts the 10 s window, so only it can suppress.
    #expect(try session.reportUnavailable(.edges([19]), origin: farOutdoors, now: at(0), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(try session.rerouteBlockedRoute(origin: gps(17, 1), now: at(35), search: search) == .suppressed)
    #expect(try session.rerouteBlockedRoute(origin: gps(17, 1), now: at(60), search: search).route != nil)
}

@Test func holdClearsOnEveryListedEvent() throws {
    let (_, search) = try newTestGraph()
    func held() throws -> Session {
        var session = try tracking(search)
        _ = try session.rerouteFromHere(origin: nowhere, now: at(0), search: search)
        #expect(session.isHeld(at: at(1)))
        return session
    }

    var backOnRoute = try held()
    try backOnRoute.reportBackOnRoute(now: at(1))
    #expect(!backOnRoute.isHeld(at: at(1)))
    #expect(backOnRoute.state == .tracking)

    var manual = try held()
    #expect(try manual.rerouteFromHere(origin: gps(17, 1), now: at(1), search: search).route != nil)
    #expect(!manual.isHeld(at: at(1)))

    var legChange = try held()
    try legChange.advanceLeg(to: .indoor)
    #expect(!legChange.isHeld(at: at(1)))
    #expect(legChange.lastRerouteFailure == nil)
    #expect(legChange.leg == .indoor(positioningEnabled: false))

    var expiry = try held()
    #expect(!expiry.isHeld(at: at(60)))
    try expiry.reportOffRoute(now: at(60))
    #expect(expiry.state == .deviated)

    // Adding an exclusion doesn't clear it by itself.
    var reported = try held()
    let until = reported.holdUntil
    #expect(try reported.reportUnavailable(.reference("A-RAMP-1"), origin: nil, now: at(1), search: search) == .recorded)
    #expect(reported.holdUntil == until)
}

@Test func holdClearsOnASuccessfulRelaxation() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    var session = try plan(search, from: room(try graph.node("DOW-101")), to: room(try graph.node("DOW-501")),
                           constraints: Constraints(stepFree: true))
    try session.start()
    _ = try session.reportUnavailable(.reference("DOW-ELEV-1"), origin: room(try graph.node("DOW-101")), now: at(0), search: search)
    #expect(session.isHeld(at: at(1)))
    #expect(try session.relaxConstraint(.stepFree, origin: room(try graph.node("DOW-101")), now: at(1), search: search).route != nil)
    #expect(!session.isHeld(at: at(1)))
}

@Test func deviatedCannotGetStuck() throws {
    let (_, search) = try newTestGraph()
    var session = try deviated(search)
    #expect(try session.rerouteOffRoute(origin: gps(17, 1), now: at(0), search: search).route != nil)
    try session.reportOffRoute(now: at(1))
    #expect(try session.rerouteOffRoute(origin: gps(18, 1), now: at(5), search: search) == .suppressed)
    #expect(session.state == .deviated)
    #expect(try session.rerouteOffRoute(origin: gps(18, 1), now: at(10), search: search).route != nil)

    var leg = try deviated(search)
    try leg.advanceLeg(to: .outdoor)
    #expect(leg.state == .started)
    var arrived = try deviated(search)
    try arrived.arrive(by: .userArrived)
    #expect(arrived.state == .arrived)
    var cancelled = try deviated(search)
    try cancelled.cancel()
    #expect(cancelled.state == .ended)

    var held = try deviated(search)
    #expect(try held.rerouteOffRoute(origin: farOutdoors, now: at(0), search: search) == .keptRoute(.unresolvedEndpoint))
    try held.reportOffRoute(now: at(1))
    #expect(held.state == .tracking)
    #expect(throws: SessionError.invalidOperation) { try held.rerouteOffRoute(origin: gps(17, 1), now: at(1), search: search) }
}

@Test func noUsablePositionHoldsWithoutSearchingAndRetriesAtOnce() throws {
    let (_, search) = try newTestGraph()
    var session = try deviated(search)
    let events = session.events.count
    #expect(try session.rerouteOffRoute(origin: nil, now: at(0), search: search) == .keptRoute(.noKnownOrigin))
    #expect(session.state == .deviated)
    #expect(session.lastRerouteAt == nil)
    #expect(session.lastRerouteFailure == .noKnownOrigin)
    #expect(session.isHeld(at: at(59.9)))
    #expect(session.events.count == events + 1)
    #expect(session.events.last == Session.Event(from: .deviated, to: .deviated, trigger: .rerouteFailed))

    // Another call with no origin is suppressed and doesn't extend the hold.
    #expect(try session.rerouteOffRoute(origin: nil, now: at(3), search: search) == .suppressed)
    #expect(!session.isHeld(at: at(60)))

    #expect(try session.rerouteOffRoute(origin: gps(17, 1), now: at(5), search: search).route != nil)
    #expect(!session.isHeld(at: at(5)))
    #expect(session.lastRerouteFailure == nil)

    // No-origin calls respect the rate limit too.
    try session.reportOffRoute(now: at(6))
    #expect(try session.rerouteOffRoute(origin: nil, now: at(6), search: search) == .suppressed)
}

@Test func holdFromAFailedSearchIsNotWaived() throws {
    let (_, search) = try newTestGraph()
    var session = try tracking(search)
    #expect(try session.reportUnavailable(.edges([18]), origin: farOutdoors, now: at(0), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(try session.rerouteBlockedRoute(origin: gps(17, 1), now: at(30), search: search) == .suppressed)
}

@Test func offRouteAndBlockedRetriesRejectAnIndoorOrigin() throws {
    let (_, search) = try newTestGraph()
    var off = try deviated(search)
    #expect(throws: SessionError.notAnOutdoorOrigin) { try off.rerouteOffRoute(origin: room(3), now: at(0), search: search) }
    #expect(off.state == .deviated)
    var blocked = try tracking(search)
    _ = try blocked.reportUnavailable(.edges([19]), origin: nil, now: at(0), search: search)
    #expect(throws: SessionError.notAnOutdoorOrigin) { try blocked.rerouteBlockedRoute(origin: room(3), now: at(1), search: search) }
    var clean = try tracking(search)
    #expect(throws: SessionError.invalidOperation) { try clean.rerouteBlockedRoute(origin: gps(17, 1), now: at(1), search: search) }
}

// MARK: - Reroute GPS rule

@Test func reroutePointOnlyTreatsTheInsideOfAFootprintAsIndoors() throws {
    let (graph, search) = try newTestGraph()
    let resolver = EndpointResolver(graph: graph, search: search)
    guard case .selectRoom = resolver.resolve(point: MapPoint(x: 15, y: 3)) else {
        Issue.record("a trip's start near a wall should need a room"); return
    }
    guard case .resolved(let nearWall) = resolver.resolve(reroutePoint: MapPoint(x: 15, y: 3)) else {
        Issue.record("a reroute near a wall should resolve"); return
    }
    #expect(nearWall.type == .outdoorPoint && nearWall.endpoint.maxSnapDistanceM == 20)
    #expect(resolver.resolve(reroutePoint: MapPoint(x: 5, y: 5)) == .selectRoom(buildingIDs: ["A"]))
    #expect(resolver.resolve(reroutePoint: MapPoint(x: 20, y: 50)) == .unresolved(.noOutdoorPathNearby))
    #expect(resolver.resolve(reroutePoint: MapPoint(x: .nan, y: 0)) == .unresolved(.invalidCoordinates))

    let missing = [Building(buildingID: "A", name: "Alpha", footprint: nil, indoorMapped: true)]
    let noOutlines = MapGraph(nodes: graph.nodes, edges: graph.edges, floors: graph.floors, landings: graph.landings, checksum: graph.checksum,
                              directory: MapDirectory(buildings: missing, rooms: graph.directory.rooms))
    #expect(EndpointResolver(graph: noOutlines, search: search).resolve(reroutePoint: MapPoint(x: 15, y: 3)) == .unresolved(.outlinesUnavailable))
    let noRooms = MapGraph(nodes: graph.nodes, edges: graph.edges, floors: graph.floors, landings: graph.landings, checksum: graph.checksum,
                           directory: MapDirectory(buildings: graph.directory.buildings))
    #expect(EndpointResolver(graph: noRooms, search: search).resolve(reroutePoint: MapPoint(x: 5, y: 5)) == .unresolved(.noSelectableRooms))
}

@Test func reroutePointResolvesAlongTheRealOutdoorEdges() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let resolver = EndpointResolver(graph: graph, search: search)
    var rejectedAtTripStart = 0, resolved = 0
    for edge in graph.edges where edge.kind == .outdoor {
        let points = edge.shape.split(separator: ";").map { $0.split(separator: " ").compactMap { Double($0) } }
        let point = MapPoint(x: (points[0][0] + points[points.count - 1][0]) / 2, y: (points[0][1] + points[points.count - 1][1]) / 2)
        if case .resolved = resolver.resolve(point: point) {} else { rejectedAtTripStart += 1 }
        switch resolver.resolve(reroutePoint: point) {
        case .resolved(let origin):
            resolved += 1
            #expect(origin.type == .outdoorPoint)
        case .selectRoom: break
        case let other: Issue.record("outdoor edge \(edge.edgeID) resolved to \(other)")
        }
    }
    #expect(rejectedAtTripStart > 0)
    #expect(resolved > rejectedAtTripStart)
    // A mapped building, since CX-A2's unmapped outlines never ask for a room.
    let footprint = try #require(outline(graph.directory.buildings.first { $0.indoorMapped }?.footprint))
    let (sumX, sumY) = footprint.dropLast().reduce((0.0, 0.0)) { ($0.0 + $1.x, $0.1 + $1.y) }
    let centre = MapPoint(x: sumX / Double(footprint.count - 1), y: sumY / Double(footprint.count - 1))
    if insideOutline(centre, footprint), case .selectRoom = resolver.resolve(reroutePoint: centre) {} else if insideOutline(centre, footprint) {
        Issue.record("a fix inside a real footprint should need a room")
    }
}

// MARK: - State after a reroute

@Test func gpsCheckIsNotSkippedByAManualReroute() throws {
    let (_, search) = try newTestGraph()
    var success = try plan(search, from: gps(16, 1), to: room(15), positioning: withGPS)
    try success.start()
    #expect(try success.rerouteFromHere(origin: gps(17, 1), now: at(1), search: search).route != nil)
    #expect(success.state == .started)
    try success.gpsFix(accuracyM: 5, distanceToLegM: 1)
    #expect(success.state == .tracking)

    var failure = try plan(search, from: gps(16, 1), to: room(15), positioning: withGPS)
    try failure.start()
    #expect(try failure.rerouteFromHere(origin: nowhere, now: at(1), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(failure.state == .started)
    try failure.gpsFix(accuracyM: 5, distanceToLegM: 1)
    #expect(failure.state == .tracking)
}

@Test func stateAfterAReroute() throws {
    let (_, search) = try newTestGraph()
    for prepare in [tracking, deviated] {
        var sameKind = try prepare(search)
        _ = try sameKind.rerouteFromHere(origin: gps(17, 1), now: at(1), search: search)
        #expect(sameKind.state == .tracking)
        #expect(sameKind.leg == .outdoor(positioningEnabled: true))

        var otherKind = try prepare(search)
        _ = try otherKind.rerouteFromHere(origin: room(3), now: at(1), search: search)
        #expect(otherKind.state == .started)
        #expect(otherKind.leg == .indoor(positioningEnabled: false))

        var kept = try prepare(search)
        _ = try kept.rerouteFromHere(origin: nowhere, now: at(1), search: search)
        #expect(kept.state == .tracking)
        #expect(kept.leg == .outdoor(positioningEnabled: true))
    }
    // Positioned on the same kind of leg, but tracking was never confirmed: still `started`.
    var fromStarted = try plan(search, from: gps(16, 1), to: room(15), positioning: withGPS)
    try fromStarted.start()
    try fromStarted.advanceLeg(to: .indoor)
    try fromStarted.advanceLeg(to: .outdoor)
    _ = try fromStarted.rerouteFromHere(origin: gps(17, 1), now: at(1), search: search)
    #expect(fromStarted.state == .started)
    // A new route resets progress on the leg; a kept one doesn't.
    var manual = try plan(search, from: room(3), to: room(15))
    try manual.start()
    try manual.advanceStep()
    _ = try manual.rerouteFromHere(origin: nowhere, now: at(1), search: search)
    #expect(manual.stepIndex == 1)
    _ = try manual.rerouteFromHere(origin: room(11), now: at(2), search: search)
    #expect(manual.stepIndex == 1 && manual.currentInstruction.kind != .start)
}

@Test func reroutingIsNeverObservableAndLoggedOnEveryPath() throws {
    let (_, search) = try newTestGraph()
    var session = try tracking(search)
    _ = try session.rerouteFromHere(origin: gps(17, 1), now: at(1), search: search)
    #expect(session.events.suffix(2).map(\.trigger) == [.rerouteRequested, .rerouteSucceeded])
    #expect(session.events.suffix(2).first?.to == .rerouting)
    #expect(session.state != .rerouting)
}

@Test func wrongStatesThrowAndChangeNothing() throws {
    let (_, search) = try newTestGraph()
    var planned = try plan(search, from: gps(16, 1), to: room(15), positioning: withGPS)
    var paused = try tracking(search)
    try paused.pause()
    var arrived = try tracking(search)
    try arrived.arrive(by: .userArrived)
    var ended = try tracking(search)
    try ended.cancel()
    for session in [planned, paused, arrived, ended] {
        var copy = session
        let (events, constraints, route) = (copy.events, copy.constraints, copy.activeRoute)
        #expect(throws: SessionError.invalidOperation) { try copy.rerouteOffRoute(origin: gps(17, 1), now: at(1), search: search) }
        #expect(throws: SessionError.invalidOperation) { try copy.rerouteBlockedRoute(origin: gps(17, 1), now: at(1), search: search) }
        #expect(throws: SessionError.invalidOperation) { try copy.rerouteFromHere(origin: gps(17, 1), now: at(1), search: search) }
        #expect(throws: SessionError.invalidOperation) { try copy.rerouteFromDoor(entranceID: "A-E-MAIN", now: at(1), search: search) }
        #expect(throws: SessionError.invalidOperation) { try copy.reportUnavailable(.edges([19]), origin: gps(17, 1), now: at(1), search: search) }
        #expect(throws: SessionError.invalidOperation) { try copy.relaxConstraint(.stepFree, origin: gps(17, 1), now: at(1), search: search) }
        #expect(copy.events == events && copy.constraints == constraints && copy.activeRoute == route)
    }
    var started = try plan(search, from: gps(16, 1), to: room(15), positioning: withGPS)
    try started.start()
    #expect(throws: SessionError.invalidOperation) { try started.rerouteOffRoute(origin: gps(17, 1), now: at(1), search: search) }
    #expect(throws: SessionError.invalidOperation) { try started.reportOffRoute(now: at(1)) }
    var trackingSession = try tracking(search)
    #expect(throws: SessionError.invalidOperation) { try trackingSession.rerouteOffRoute(origin: gps(17, 1), now: at(1), search: search) }
    #expect(throws: SessionError.invalidOperation) { try planned.reportBackOnRoute(now: at(1)) }
    #expect(throws: SessionError.invalidOperation) { try planned.advanceLeg(to: .indoor) }
    #expect(throws: SessionError.invalidOperation) { try paused.reportOffRoute(now: at(1)) }
}

@Test func staleFailureClears() throws {
    let (_, search) = try newTestGraph()
    func failed() throws -> Session {
        var session = try tracking(search)
        _ = try session.rerouteFromHere(origin: nowhere, now: at(0), search: search)
        #expect(session.lastRerouteFailure == .unresolvedEndpoint)
        return session
    }
    var outlasting = try failed()
    try outlasting.reportBackOnRoute(now: at(70))
    #expect(outlasting.lastRerouteFailure == nil)
    #expect(outlasting.events.last == Session.Event(from: .tracking, to: .tracking, trigger: .backOnRoute))

    var leg = try failed()
    try leg.advanceLeg(to: .indoor)
    #expect(leg.lastRerouteFailure == nil)

    var reached = try failed()
    #expect(try reached.rerouteFromHere(origin: room(14), now: at(1), search: search) == .atDestination)
    #expect(reached.lastRerouteFailure == nil)
    #expect(reached.isHeld(at: at(2)))

    // With nothing to clear, returning to the route logs nothing.
    var clean = try tracking(search)
    let events = clean.events
    try clean.reportBackOnRoute(now: at(1))
    #expect(clean.events == events)
}

// MARK: - Outcomes

@Test func everyOutcomeKeepsOrInstallsAsSpecified() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    let from = room(try graph.node("DOW-101")), to = room(try graph.node("DOW-201"))
    func started(_ constraints: Constraints = Constraints()) throws -> Session {
        var session = try plan(search, from: from, to: to, constraints: constraints)
        try session.start()
        return session
    }
    func expectKept(_ result: Session.RerouteResult, _ failure: Session.RerouteFailure, _ session: Session) {
        #expect(result == .keptRoute(failure))
        #expect(session.lastRerouteFailure == failure)
        #expect(session.isHeld(at: at(2)))
        #expect(session.routeHistory.count == 1)
        #expect(session.events.last?.trigger == .rerouteFailed)
    }

    var path = try started()
    let route = try #require(try path.rerouteFromHere(origin: room(try graph.node("DOW-301")), now: at(1), search: search).route)
    #expect(path.activeRoute == route && path.events.last?.trigger == .rerouteSucceeded)

    var noRoute = try started()
    expectKept(try noRoute.rerouteFromHere(origin: room(try graph.node("GGBL-E-EXIT", .entrance)), now: at(1), search: search), .noRoute, noRoute)

    var privateOnly = try started()
    expectKept(try privateOnly.rerouteFromHere(origin: room(try graph.node("DOW-505"), isPrivate: true), now: at(1), search: search), .privateAccessOnly, privateOnly)

    var unresolved = try started()
    expectKept(try unresolved.rerouteFromHere(origin: nowhere, now: at(1), search: search), .unresolvedEndpoint, unresolved)

    let doorway = try #require(graph.edges.first { $0.minClearWidthM != nil && !$0.stepFree }).edgeID
    var blocked = try plan(search, from: from, to: room(try graph.node("GGBL-2301")))
    try blocked.start()
    expectKept(try blocked.reportUnavailable(.edges([doorway]), origin: from, now: at(1), search: search), .blockedByExclusions, blocked)

    var underConstraints = try plan(search, from: from, to: to, constraints: Constraints(stepFree: true))
    try underConstraints.start()
    expectKept(try underConstraints.reportUnavailable(.reference("DOW-ELEV-1"), origin: from, now: at(1), search: search),
               .noRouteUnderConstraints([.stepFree]), underConstraints)

    var reached = try started()
    #expect(try reached.rerouteFromHere(origin: to, now: at(1), search: search) == .atDestination)
    #expect(reached.state == .started)
    #expect(reached.routeHistory.count == 1)
    #expect(reached.isHeld(at: at(2)))
    #expect(reached.events.last?.trigger == .rerouteDestinationReached)
}

@Test func atDestinationNeverEndsTheTrip() throws {
    let (_, search) = try newTestGraph()
    var session = try tracking(search)
    #expect(try session.rerouteFromHere(origin: room(14), now: at(1), search: search) == .atDestination)
    #expect(session.state == .tracking)
    try session.arrive(by: .userArrived)
    #expect(session.state == .arrived)
}

// MARK: - Exclusions

@Test func elevatorOutIsNeverUsedAgain() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    let elevator = Set(graph.edges.filter { $0.refID == "DOW-ELEV-1" }.map(\.edgeID))
    var session = try plan(search, from: room(try graph.node("DOW-101")), to: room(try graph.node("DOW-501")))
    #expect(edgeIDs(session.activeRoute).contains(where: elevator.contains))
    try session.start()
    let first = try #require(try session.reportUnavailable(.reference("DOW-ELEV-1"), origin: room(try graph.node("DOW-101")), now: at(0), search: search).route)
    #expect(first.rerouteReason == .exclusionAdded)
    #expect(session.constraints.excludedVerticalLinks == ["DOW-ELEV-1"])
    #expect(session.spanTravel.isEmpty)
    #expect(!edgeIDs(first).contains(where: elevator.contains))
    for (seconds, name) in [(1.0, "DOW-201"), (2, "DOW-301"), (3, "DOW-401")] {
        let next = try #require(try session.rerouteFromHere(origin: room(try graph.node(name)), now: at(seconds), search: search).route)
        #expect(!edgeIDs(next).contains(where: elevator.contains))
    }
    #expect(!session.activeRouteBlocked)
}

@Test func oneFlightBlocksTheWholeElevator() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    let flight = try #require(graph.edges.first { $0.kind == .elevator }).edgeID
    let transition = try #require(graph.edges.first { $0.transitionType == .elevator }).edgeID
    for edge in [flight, transition] {
        var session = try plan(search, from: room(try graph.node("DOW-101")), to: room(try graph.node("DOW-501")))
        try session.start()
        #expect(try session.reportUnavailable(.edges([edge]), origin: room(try graph.node("DOW-101")), now: at(0), search: search).route != nil)
        #expect(session.constraints.excludedVerticalLinks == ["DOW-ELEV-1"])
        #expect(session.constraints.excludedEdges.isEmpty)
    }
}

@Test func spursAreRemovedFromAReport() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let spur = try #require(graph.edges.first { $0.kind == .spur }).edgeID
    let corridor = try #require(graph.edges.first { $0.kind == .corridor && $0.access == .public }).edgeID
    var session = try plan(search, from: room(try graph.node("GGBL-1640")), to: room(try graph.node("GGBL-1644")))
    try session.start()
    _ = try session.reportUnavailable(.edges([spur, corridor]), origin: nil, now: at(0), search: search)
    #expect(session.constraints.excludedEdges == [corridor])
    let before = session.events
    #expect(throws: SessionError.emptyReport) { try session.reportUnavailable(.edges([spur]), origin: nil, now: at(1), search: search) }
    #expect(session.events == before)
}

@Test func emptyAndUnknownReportsThrowAndChangeNothing() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    var session = try plan(search, from: room(try graph.node("GGBL-1640")), to: room(try graph.node("GGBL-1644")))
    try session.start()
    let (before, events) = (session.constraints, session.events)
    #expect(throws: SessionError.emptyReport) { try session.reportUnavailable(.edges([]), origin: nil, now: at(0), search: search) }
    #expect(throws: SessionError.unknownElement) { try session.reportUnavailable(.edges([9_999_999]), origin: nil, now: at(0), search: search) }
    #expect(throws: SessionError.unknownElement) { try session.reportUnavailable(.reference("MADE-UP"), origin: nil, now: at(0), search: search) }
    #expect(session.constraints == before && session.events == events && !session.activeRouteBlocked)
}

@Test func onlyANewElementOnTheRouteSetsAHoldWithNoOrigin() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    var session = try plan(search, from: room(try graph.node("DOW-101")), to: room(try graph.node("DOW-501")))
    try session.start()
    #expect(try session.reportUnavailable(.reference("DOW-ELEV-1"), origin: nil, now: at(0), search: search) == .keptRoute(.noKnownOrigin))
    #expect(session.constraints.excludedVerticalLinks == ["DOW-ELEV-1"])
    #expect(session.activeRouteBlocked)
    #expect(session.isHeld(at: at(1)))
    #expect(session.lastRerouteAt == nil)
    let until = session.holdUntil
    #expect(try session.reportUnavailable(.reference("DOW-ELEV-1"), origin: nil, now: at(10), search: search) == .recorded)
    #expect(try session.reportUnavailable(.reference("DOW2-GGBL2"), origin: nil, now: at(20), search: search) == .recorded)
    #expect(session.holdUntil == until)
}

@Test func offRouteReportIsOnlyRecorded() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: gps(16, 1), to: room(15))
    try session.start()
    #expect(try session.reportUnavailable(.reference("A-RAMP-1"), origin: gps(17, 1), now: at(0), search: search) == .recorded)
    #expect(session.constraints.excludedVerticalLinks == ["A-RAMP-1"])
    #expect(!session.activeRouteBlocked)
    #expect(session.routeHistory.count == 1)
    #expect(session.lastRerouteAt == nil)
    #expect(session.events.last?.trigger == .unavailableReported)
}

@Test func repeatReportReroutesAndKeepsTheFirstDirection() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    let origin = room(try graph.node("DOW-301"))
    var session = try plan(search, from: origin, to: room(try graph.node("DOW-302")))
    try session.start()
    let half = try #require(try session.activeRoute.path.halfEdges.first { try graph.edge($0.edgeID).kind == .corridor && graph.edge($0.edgeID).lengthM > 10 })
    #expect(try session.reportUnavailable(.edges([half.edgeID]), origin: nil, now: at(0), search: search) == .keptRoute(.noKnownOrigin))
    #expect(session.spanTravel == [half.edgeID: half.forward])
    let route = try #require(try session.reportUnavailable(.edges([half.edgeID]), origin: origin, now: at(1), search: search).route)
    #expect(!edgeIDs(route).contains(half.edgeID))
    #expect(session.spanTravel == [half.edgeID: half.forward])
}

@Test func reReportingWhileWalkingOutDoesNotFlipTheDirection() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: room(3), to: room(15))
    try session.start()
    _ = try session.reportUnavailable(.edges([9, 11]), origin: nil, now: at(0), search: search)
    let walkOut = try #require(try session.rerouteFromHere(origin: room(11), now: at(1), search: search).route)
    let travel = session.spanTravel
    #expect(edgeIDs(walkOut).contains(9))
    _ = try session.reportUnavailable(.edges([9]), origin: nil, now: at(2), search: search)
    #expect(session.spanTravel == travel)
}

@Test func knownBlockedRouteIsRetriedAfterItsHoldEnds() throws {
    let (_, search) = try newTestGraph()
    var session = try tracking(search)
    #expect(try session.reportUnavailable(.edges([19]), origin: nil, now: at(0), search: search) == .keptRoute(.noKnownOrigin))
    #expect(session.activeRouteBlocked)
    #expect(!session.isHeld(at: at(60)))
    #expect(session.activeRouteBlocked)
    let waived = try #require(try session.rerouteBlockedRoute(origin: gps(17, 1), now: at(5), search: search).route)
    #expect(!session.activeRouteBlocked)
    #expect(waived.rerouteReason == .exclusionAdded)
    #expect(!edgeIDs(waived).contains(19))

    var limited = try tracking(search)
    _ = try limited.rerouteFromHere(origin: gps(17, 1), now: at(0), search: search)
    _ = try limited.reportUnavailable(.edges([19]), origin: nil, now: at(1), search: search)
    #expect(try limited.rerouteBlockedRoute(origin: gps(17, 1), now: at(5), search: search) == .suppressed)
}

@Test func noKnownPositionRecordsTheExclusionAndHolds() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    var session = try plan(search, from: room(try graph.node("DOW-101")), to: room(try graph.node("DOW-501")))
    try session.start()
    let state = session.state
    #expect(try session.reportUnavailable(.reference("DOW-ELEV-1"), origin: nil, now: at(0), search: search) == .keptRoute(.noKnownOrigin))
    #expect(session.constraints.excludedVerticalLinks == ["DOW-ELEV-1"])
    #expect(session.isHeld(at: at(1)))
    #expect(session.state == state)
    #expect(session.events.suffix(2).map(\.trigger) == [.unavailableReported, .rerouteFailed])
}

@Test func pinDestinationStaysStoredWhenItsEdgeIsExcluded() throws {
    let (_, search) = try newTestGraph()
    let pin = gps(24, 1)
    var session = try plan(search, from: gps(14, 1), to: pin)
    try session.start()
    _ = try session.reportUnavailable(.edges([19]), origin: gps(14, 1), now: at(0), search: search)
    #expect(session.destination == pin)
    #expect(session.constraints.excludedEdges == [19])
}

// MARK: - Blocked spans

/// Runs of consecutive corridor edges on real routes, each with the room whose door sits at the joint between them.
private func roomsOnRealRoute(_ graph: MapGraph, _ search: RouteSearch) throws -> (route: Session, rooms: [(node: Int, before: Int, after: Int)]) {
    let session = try plan(search, from: room(try graph.node("GGBL-1640")), to: room(try graph.node("DOW-2029")))
    let path = session.activeRoute.path
    let spurs = Dictionary(grouping: graph.edges.filter { $0.kind == .spur }, by: \.fromNode)
    var rooms: [(node: Int, before: Int, after: Int)] = []
    for i in 1..<max(1, path.halfEdges.count) {
        let (before, after) = (path.halfEdges[i - 1].edgeID, path.halfEdges[i].edgeID)
        guard try graph.edge(before).kind == .corridor, try graph.edge(after).kind == .corridor else { continue }
        for spur in spurs[path.nodeIDs[i]] ?? [] where spur.toNode != path.nodeIDs.first && spur.toNode != path.nodeIDs.last {
            rooms.append((spur.toNode, before, after))
        }
    }
    return (session, rooms)
}

@Test func roomInsideASpanWalksOutAgainstTravel() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let (template, rooms) = try roomsOnRealRoute(graph, search)
    #expect(!rooms.isEmpty)
    var walkedOut = 0
    for candidate in rooms {
        var session = template
        try session.start()
        _ = try session.reportUnavailable(.edges([candidate.before, candidate.after]), origin: nil, now: at(0), search: search)
        // Without the span rule the room is trapped, whatever lies beyond the door.
        #expect(search.reroute(from: Endpoint(node: candidate.node), to: session.destination.endpoint, constraints: session.constraints,
                               pickedLabels: []) == .blockedByExclusions)
        // Where the corridor has no loop back round the span, getting out still doesn't reach the destination.
        switch try session.rerouteFromHere(origin: room(candidate.node), now: at(1), search: search) {
        case .switched(let route):
            #expect(walksOnlyAgainstTravel(session, route))
            #expect(route.path.nodeIDs.last == (try graph.node("DOW-2029")))
            walkedOut += 1
        case .keptRoute(.blockedByExclusions): break
        case let other: Issue.record("room node \(candidate.node) got \(other)")
        }
    }
    #expect(walkedOut > 0)
}

@Test func gpsOriginOnAnExcludedEdgeWalksBack() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let entrances = graph.edges.filter { $0.transitionType == .entrance }
    let destination = room(try graph.node("GGBL-1640"))
    var walkedBack = 0
    // Found by searching, so it survives retracing: every outdoor edge the route walks, with everything else near its
    // midpoint excluded too, so nothing else is left within reach of the snap.
    for entrance in entrances {
        let door = try #require(graph.nodes.first { $0.nodeID == entrance.toNode })
        let far = try #require(graph.nodes.filter { $0.floorID == nil }.max {
            hypot($0.x - door.x, $0.y - door.y) < hypot($1.x - door.x, $1.y - door.y)
        })
        guard let baseline = search.baselineRoute(from: Endpoint(node: far.nodeID), to: destination.endpoint, constraints: Constraints()).path else { continue }
        for half in baseline.halfEdges {
            let edge = try graph.edge(half.edgeID)
            guard edge.kind == .outdoor, let position = search.index.edgeOf[edge.edgeID] else { continue }
            let shape = search.index.edges[position].shape
            let (x, y) = ((shape[0].x + shape[shape.count - 1].x) / 2, (shape[0].y + shape[shape.count - 1].y) / 2)
            var nearby: Set<Int> = []
            while let found = snap(search.index, x: x, y: y, maxDistanceM: 20, walkable: { !nearby.contains($0) }) {
                nearby.insert(found.edge)
            }
            guard nearby.count <= 8 else { continue }
            var session = try plan(search, from: room(far.nodeID), to: destination)
            try session.start()
            let origin = gps(x, y)
            let result = try session.reportUnavailable(.edges(nearby.map { search.index.edges[$0].edgeID }), origin: origin, now: at(0), search: search)
            guard let route = result.route, route.path.halfEdges.first.map({ nearby.contains(search.index.edgeOf[$0.edgeID]!) }) == true else { continue }
            #expect(walksOnlyAgainstTravel(session, route))
            walkedBack += 1
        }
        if walkedBack > 0 { break }
    }
    #expect(walkedBack > 0)
}

@Test func multiEdgeSpanStillGetsTheUserOut() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let (template, rooms) = try roomsOnRealRoute(graph, search)
    let path = template.activeRoute.path
    var walkedBoth = 0
    for candidate in rooms {
        guard let i = path.halfEdges.firstIndex(where: { $0.edgeID == candidate.before }), i > 0,
              try graph.edge(path.halfEdges[i - 1].edgeID).kind == .corridor else { continue }
        let earlier = path.halfEdges[i - 1].edgeID
        var session = template
        try session.start()
        _ = try session.reportUnavailable(.edges([earlier, candidate.before, candidate.after]), origin: nil, now: at(0), search: search)
        guard let route = try session.rerouteFromHere(origin: room(candidate.node), now: at(1), search: search).route else {
            #expect(session.lastRerouteFailure == .blockedByExclusions)
            continue
        }
        #expect(walksOnlyAgainstTravel(session, route))
        if edgeIDs(route).contains(earlier) && edgeIDs(route).contains(candidate.before) { walkedBoth += 1 }
    }
    #expect(walkedBoth > 0)
}

/// Excluding the corridor a route arrives by leaves the door reachable from its other side, with no span rule involved.
@Test func destinationDoorStaysReachableFromASideThatIsNotExcluded() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: room(3), to: room(11))
    try session.start()
    let route = try #require(try session.reportUnavailable(.edges([9]), origin: room(3), now: at(0), search: search).route)
    #expect(!edgeIDs(route).contains(9) && edgeIDs(route).contains(11))
    #expect(!route.usesExcludedEdges)
    #expect(route.path.nodeIDs.last == 11)
    // With both approaches reported, nothing opens the door: the recorded direction runs into it.
    #expect(try session.reportUnavailable(.edges([11]), origin: room(3), now: at(1), search: search) == .keptRoute(.blockedByExclusions))
}

@Test func aSpanCannotBeCrossed() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let (template, rooms) = try roomsOnRealRoute(graph, search)
    let path = template.activeRoute.path
    var detours = 0
    for candidate in rooms {
        var fromOutside = template
        try fromOutside.start()
        let result = try fromOutside.reportUnavailable(.edges([candidate.before, candidate.after]), origin: room(try graph.node("GGBL-1644")),
                                                       now: at(0), search: search)
        guard let route = result.route else { continue }
        #expect(!edgeIDs(route).contains(candidate.before) && !edgeIDs(route).contains(candidate.after))
        detours += 1
    }
    #expect(detours > 0)

    // From the span's far-end node, a clean route wins over walking back through the blockage.
    var checked = 0
    for candidate in rooms {
        guard let i = path.halfEdges.firstIndex(where: { $0.edgeID == candidate.before }), i + 2 < path.nodeIDs.count else { continue }
        let farEnd = path.nodeIDs[i + 2]
        let excluded = Constraints(excludedEdges: [candidate.before, candidate.after])
        let travel = [candidate.before: path.halfEdges[i].forward, candidate.after: path.halfEdges[i + 1].forward]
        guard search.baselineRoute(from: Endpoint(node: farEnd), to: Endpoint(node: try graph.node("DOW-2029")), constraints: excluded).path != nil else { continue }
        // A far end within 5 m of the destination answers `destinationReached` instead of a path.
        let outcome = search.reroute(from: Endpoint(node: farEnd), to: Endpoint(node: try graph.node("DOW-2029")), constraints: excluded,
                                     pickedLabels: [], spanTravel: travel)
        guard let found = outcome.path else {
            #expect(outcome == .destinationReached)
            continue
        }
        #expect(!found.halfEdges.contains { $0.edgeID == candidate.before || $0.edgeID == candidate.after })
        checked += 1
    }
    #expect(checked > 0)
}

@Test func spanRuleIsALastResort() throws {
    let (_, search) = try newTestGraph()
    // Only one side blocked: B-102 leaves the clean way, not back through the blockage.
    var clean = try plan(search, from: room(3), to: room(15))
    try clean.start()
    _ = try clean.reportUnavailable(.edges([9]), origin: nil, now: at(0), search: search)
    let onward = try #require(try clean.rerouteFromHere(origin: room(11), now: at(1), search: search).route)
    #expect(!edgeIDs(onward).contains(9))

    // Both sides blocked: the door is a dead end past the blockage, so it gets out through the span.
    var deadEnd = try plan(search, from: room(3), to: room(15))
    try deadEnd.start()
    _ = try deadEnd.reportUnavailable(.edges([9, 11]), origin: nil, now: at(0), search: search)
    let out = try #require(try deadEnd.rerouteFromHere(origin: room(11), now: at(1), search: search).route)
    #expect(edgeIDs(out).contains(9) && !edgeIDs(out).contains(11))
    #expect(walksOnlyAgainstTravel(deadEnd, out))
    #expect(out.usesExcludedEdges)
    #expect(!onward.usesExcludedEdges)
    #expect(out.path.nodeIDs.last == 15)
}

@Test func spanHalfNeverUsesASteppedEdgeUnderStepFree() throws {
    let (_, search) = try newTestGraph()
    // Edge 23 runs (20, 0) → (20, -4) and is stepped. Walking back along it needs only the exclusion waived.
    let origin = Endpoint(node: 23), destination = Endpoint(node: 15), travel = [23: true]
    let excluded = Constraints(excludedEdges: [23])
    let walked = try #require(search.reroute(from: origin, to: destination, constraints: excluded, pickedLabels: [], spanTravel: travel).path)
    #expect(walked.halfEdges.first == RoutePath.HalfEdge(edgeID: 23, part: 0, forward: false))
    let stepFree = Constraints(stepFree: true, excludedEdges: [23])
    // The failure names the relaxation that would really find the walk back.
    #expect(search.reroute(from: origin, to: destination, constraints: stepFree, pickedLabels: [], spanTravel: travel)
        == .noRouteUnderConstraints([.stepFree]))
}

@Test func forwardTravelOnAnExcludedEdgeIsNeverAllowed() throws {
    let (_, search) = try newTestGraph()
    // From the near end, the span opens nothing: edge 23 was being walked away from here.
    let outcome = search.reroute(from: Endpoint(node: 20), to: Endpoint(node: 23), constraints: Constraints(excludedEdges: [23]),
                                 pickedLabels: [], spanTravel: [23: true])
    #expect(outcome == .blockedByExclusions)
}

@Test func aBlockedConnectorReroutesOutdoorsInBothDirections() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let connector = try #require(graph.edges.first { $0.kind == .connector && $0.refID == "DOW2-GGBL1" })
    let (dow, ggbl) = (try graph.node("DOW-2029"), try graph.node("GGBL-1640"))
    for (from, to) in [(dow, ggbl), (ggbl, dow)] {
        var session = try plan(search, from: room(from), to: room(to))
        try session.start()
        // Dow's doors leave an outdoor way round.
        guard case .switched(let route) = try session.reportUnavailable(.edges([connector.edgeID]), origin: room(from), now: at(0), search: search)
        else { Issue.record("expected an outdoor reroute"); continue }
        #expect(route.path.metrics.connectors == 0 && !route.usesExcludedEdges)
        #expect(session.constraints.excludedEdges.count == 3)
        #expect(session.spanTravel.isEmpty)
    }
}

@Test func connectorTransitionExpandsAndNamedReferencesExpand() throws {
    let (_, search) = try newTestGraph()
    #expect(try search.expand(.edges([6])) == Constraints(excludedEdges: [6, 7, 8]))
    #expect(try search.expand(.reference("A1-B1")) == Constraints(excludedEdges: [6, 7, 8]))
    #expect(try search.expand(.reference("A-RAMP-1")) == Constraints(excludedVerticalLinks: ["A-RAMP-1"]))
    #expect(try search.expand(.reference("B-E-MAIN")) == Constraints(excludedEdges: [12]))
    #expect(try search.expand(.edges([25])) == Constraints(excludedVerticalLinks: ["A-RAMP-1"]))
    #expect(try search.expand(.edges([12, 18, 2])) == Constraints(excludedEdges: [12, 18]))
    #expect(search.index.refOf[search.index.edgeOf[12]!] == "B-E-MAIN")
}

// MARK: - Different door

@Test func rerouteFromEveryEntranceOnTheRealMap() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let entrances = graph.edges.filter { $0.transitionType == .entrance }
    #expect(!entrances.isEmpty)
    for entrance in entrances {
        var session = try plan(search, from: room(try graph.node("DOW-2029")), to: room(try graph.node("GGBL-1640")))
        try session.start()
        let entranceID = try #require(entrance.refID)
        let route = try #require(try session.rerouteFromDoor(entranceID: entranceID, now: at(0), search: search).route)
        #expect(route.rerouteReason == .differentEntrance)
        #expect(route.origin == Endpoint(node: entrance.fromNode))
        #expect(route.path.nodeIDs.first == entrance.fromNode)
        // Another building's door may be the way out again: EECS has no indoor join.
        if entrance.refID?.hasPrefix("GGBL-") == true { #expect(edgeIDs(route).first != entrance.edgeID) }
    }
}

@Test func onlyARealEnterableDoorCanBeARerouteOrigin() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    var session = try plan(search, from: room(try graph.node("DOW-201")), to: room(try graph.node("GGBL-2201")))
    try session.start()
    let events = session.events
    #expect(throws: SessionError.exitOnlyEntrance) { try session.rerouteFromDoor(entranceID: "GGBL-E-EXIT", now: at(0), search: search) }
    #expect(throws: SessionError.notAnEntrance) { try session.rerouteFromDoor(entranceID: "DOW-ELEV-1", now: at(0), search: search) }
    #expect(throws: SessionError.notAnEntrance) { try session.rerouteFromDoor(entranceID: "DOW2-GGBL2", now: at(0), search: search) }
    #expect(throws: SessionError.unknownElement) { try session.rerouteFromDoor(entranceID: "MADE-UP", now: at(0), search: search) }
    #expect(session.events == events)
    #expect(try session.rerouteFromDoor(entranceID: "GGBL-E-MAIN", now: at(0), search: search).route != nil)
}

// MARK: - Relaxing a constraint

@Test func relaxingFindsTheStairRouteAndFailureKeepsTheRule() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    let from = room(try graph.node("DOW-101"))
    var session = try plan(search, from: from, to: room(try graph.node("DOW-501")), constraints: Constraints(stepFree: true))
    try session.start()
    #expect(try session.reportUnavailable(.reference("DOW-ELEV-1"), origin: from, now: at(0), search: search)
        == .keptRoute(.noRouteUnderConstraints([.stepFree])))
    #expect(session.constraints.stepFree)

    #expect(try session.relaxConstraint(.stepFree, origin: nowhere, now: at(1), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(session.constraints.stepFree)
    #expect(try session.relaxConstraint(.stepFree, origin: room(try graph.node("DOW-501")), now: at(2), search: search) == .atDestination)
    #expect(session.constraints.stepFree)

    let route = try #require(try session.relaxConstraint(.stepFree, origin: from, now: at(3), search: search).route)
    #expect(!session.constraints.stepFree)
    #expect(session.constraints.excludedVerticalLinks == ["DOW-ELEV-1"])
    #expect(try route.path.halfEdges.contains { try graph.edge($0.edgeID).kind == .stair })
    #expect(session.events.last?.trigger == .constraintRelaxed)
    #expect(route.rerouteReason == .userRequest)
}

@Test func relaxingNamesOnlyAConstraintThatIsSet() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    let from = room(try graph.node("DOW-101")), to = room(try graph.node("DOW-201"))
    var plain = try plan(search, from: from, to: to)
    try plain.start()
    for relaxation in [Relaxation.stepFree, .minWidth, .both] {
        #expect(throws: SessionError.constraintNotSet) { try plain.relaxConstraint(relaxation, origin: from, now: at(0), search: search) }
    }
    var widthOnly = try plan(search, from: from, to: to, constraints: Constraints(minWidthM: 0.9))
    try widthOnly.start()
    #expect(throws: SessionError.constraintNotSet) { try widthOnly.relaxConstraint(.stepFree, origin: from, now: at(0), search: search) }
    #expect(try widthOnly.relaxConstraint(.both, origin: from, now: at(0), search: search).route != nil)
    #expect(widthOnly.constraints.minWidthM == nil)

    var stepFreeOnly = try plan(search, from: from, to: to, constraints: Constraints(stepFree: true, minWidthM: 0.9))
    try stepFreeOnly.start()
    #expect(try stepFreeOnly.relaxConstraint(.minWidth, origin: from, now: at(0), search: search).route != nil)
    #expect(stepFreeOnly.constraints == Constraints(stepFree: true))
}

// MARK: - With NAV-6, IOPE-1 buildings and IOPE-4

/// 19.9 m off the path, the original request can't reach another edge within 20 m once edge 18 is excluded, so re-snapping
/// it would land back on the excluded edge. The fixed arrival point is only 4 m from one.
@Test func rerouteAimsAtTheFixedArrivalPointNotTheOriginalRequest() throws {
    let (_, search) = try newTestGraph()
    let requested = gps(16, 19.9)
    var session = try plan(search, from: room(13), to: requested)
    try session.start()
    #expect(session.destinationPoint == MapPoint(x: 16, y: 0))
    let route = try #require(try session.reportUnavailable(.edges([18]), origin: room(1), now: at(0), search: search).route)
    #expect(!edgeIDs(route).contains(18))
    #expect(route.path.destinationPoint == MapPoint(x: 12, y: 0))
    #expect(session.destination == requested)
    #expect(session.destinationPoint == MapPoint(x: 16, y: 0))
}

/// The destination is the outside of the door, so with no other door to use, a locked one changes nothing about the walk.
@Test func aBlockedOnlyDoorStaysTheDestination() throws {
    let (graph, search) = try newTestGraph()
    let origin = gps(24, 1)
    guard case .resolved(let building) = EndpointResolver(graph: graph, search: search).resolve(buildingID: "B", from: origin.endpoint) else {
        Issue.record("building B didn't resolve"); return
    }
    let door = try #require(building.endpoint.entranceEdgeID)
    var session = try plan(search, from: origin, to: building, positioning: withGPS)
    try session.start()
    #expect(try session.reportUnavailable(.edges([door]), origin: nil, now: at(0), search: search) == .recorded)
    #expect(!session.activeRouteBlocked && !session.isHeld(at: at(1)))
    let route = try #require(try session.rerouteFromHere(origin: gps(17, 1), now: at(1), search: search).route)
    #expect(route.path.destinationPoint == session.destinationPoint)
    #expect(!edgeIDs(route).contains(door))
    #expect(session.destination == building)
}

/// Real map, because GGBL is the building with several marked entrances.
private func sessionToGGBL() throws -> (session: Session, search: RouteSearch, origin: ResolvedEndpoint, door: Int) {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    let outside = try #require(graph.edges.first { $0.kind == .outdoor })
    let origin = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: outside.fromNode), room: nil)
    guard case .resolved(let building) = EndpointResolver(graph: graph, search: search).resolve(buildingID: "GGBL", from: origin.endpoint) else {
        throw SessionError.unknownElement
    }
    var session = try plan(search, from: origin, to: building, positioning: withGPS)
    try session.start()
    return (session, search, origin, try #require(building.endpoint.entranceEdgeID))
}

@Test func aBlockedSelectedDoorSwitchesToAnotherOne() throws {
    var (session, search, origin, door) = try sessionToGGBL()
    let (firstPoint, requested) = (session.destinationPoint, session.destination)
    let route = try #require(try session.reportUnavailable(.edges([door]), origin: origin, now: at(0), search: search).route)
    let newDoor = try #require(session.destination.endpoint.entranceEdgeID)
    #expect(newDoor != door)
    #expect(session.destinationPoint != firstPoint)
    #expect(route.path.destinationPoint == session.destinationPoint)
    #expect(session.destination.type == requested.type && session.destination.room == requested.room)
    #expect(!session.activeRouteBlocked)
    // It holds on the next reroute too, rather than flipping back or re-choosing.
    #expect(try session.rerouteFromHere(origin: origin, now: at(1), search: search).route != nil)
    #expect(session.destination.endpoint.entranceEdgeID == newDoor)
}

@Test func aBlockedSelectedDoorWaitsForAnOriginThenSwitches() throws {
    var (session, search, origin, door) = try sessionToGGBL()
    #expect(try session.reportUnavailable(.edges([door]), origin: nil, now: at(0), search: search) == .keptRoute(.noKnownOrigin))
    #expect(session.activeRouteBlocked)
    #expect(session.destination.endpoint.entranceEdgeID == door)
    #expect(try session.rerouteBlockedRoute(origin: origin, now: at(1), search: search).route != nil)
    #expect(session.destination.endpoint.entranceEdgeID != door)
}

@Test func aFailedSearchLeavesTheBlockedDoorAsTheDestination() throws {
    var (session, search, _, door) = try sessionToGGBL()
    let point = session.destinationPoint
    #expect(try session.reportUnavailable(.edges([door]), origin: gps(20, -100), now: at(0), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(session.destination.endpoint.entranceEdgeID == door)
    #expect(session.destinationPoint == point)
}

@Test func switchingDoorRestartsTheFiveArrivalSeconds() throws {
    var (session, search, origin, door) = try sessionToGGBL()
    func sample(_ time: Double) throws {
        try session.arrivalGPS(point: session.destinationPoint, accuracyM: 5, sampledAt: time, receivedAt: time)
    }
    for time in [0.0, 2, 4] { try sample(time) }
    _ = try session.reportUnavailable(.edges([door]), origin: origin, now: at(0), search: search)
    try sample(5)
    #expect(session.state != .arrived)
    try sample(7); try sample(9); try sample(9.9)
    #expect(session.state != .arrived)
    try sample(10)
    #expect(session.state == .arrived)
    #expect(session.arrivalResult?.destination == session.destination)
}

/// A clean route from outside the building wins, even when only the walk back would suit the picked profile.
@Test func spanRuleIsALastResortForATargetedProfileToo() throws {
    let (_, search) = try newTestGraph()
    let path = try #require(search.reroute(from: Endpoint(node: 4), to: Endpoint(node: 15), constraints: Constraints(excludedEdges: [5]),
                                           pickedLabels: [.allIndoor], spanTravel: [5: false]).path)
    #expect(path.labels == [.standard])
    #expect(!path.halfEdges.contains { $0.edgeID == 5 })
}

@Test func aClockMovingBackDoesNotSilenceReroutes() throws {
    let (_, search) = try newTestGraph()
    var limited = try deviated(search)
    #expect(try limited.rerouteOffRoute(origin: gps(17, 1), now: at(4000), search: search).route != nil)
    try limited.reportOffRoute(now: at(4001))
    #expect(try limited.rerouteOffRoute(origin: gps(18, 1), now: at(400), search: search).route != nil)

    var held = try deviated(search)
    #expect(try held.rerouteOffRoute(origin: farOutdoors, now: at(4000), search: search) == .keptRoute(.unresolvedEndpoint))
    #expect(held.isHeld(at: at(4059)))
    #expect(!held.isHeld(at: at(400)))
}

@Test func attachOptionsDropsAPathThatEndsElsewhere() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: room(3), to: room(15))
    let elsewhere = try #require(search.baselineRoute(from: Endpoint(node: 3), to: Endpoint(node: 11), constraints: Constraints()).path)
    session.attachOptions(offeredPaths: [elsewhere], baselineLabels: [], now: t0, search: search)
    #expect(session.options.count == 1)
    #expect(throws: SessionError.unknownOption) { try session.selectOption(elsewhere.pathID) }
}

/// IOPE-4's `edgeOccurrences` is the step-to-edges mapping real "Passage blocked" reports need.
@Test func anInstructionStepMakesAPassageBlockedReport() throws {
    let (graph, search) = try loadFinder("A2B_PACKAGE")
    var session = try plan(search, from: room(try graph.node("GGBL-1640")), to: room(try graph.node("DOW-2029")))
    try session.start()
    let path = session.activeRoute.path
    let step = try #require(path.instructions(in: graph).first { step in
        step.edgeOccurrences.count >= 2 && step.edgeOccurrences.allSatisfy { occurrence in
            (try? graph.edge(path.halfEdges[occurrence].edgeID).kind) == .corridor
        }
    })
    let halves = step.edgeOccurrences.map { path.halfEdges[$0] }
    #expect(try session.reportUnavailable(.edges(halves.map(\.edgeID)), origin: nil, now: at(0), search: search) == .keptRoute(.noKnownOrigin))
    #expect(session.activeRouteBlocked)
    for half in halves {
        #expect(session.constraints.excludedEdges.contains(half.edgeID))
        #expect(session.spanTravel[half.edgeID] == half.forward)
    }
}

// MARK: - Second review

/// A path can carry several targeted labels, and the user's choice covers all of them.
@Test func rerouteKeepsAvoidingStairsAlongsideAllIndoor() throws {
    let (graph, search) = try loadFinder("A2B_FIXTURE")
    let (origin, destination) = (Endpoint(node: try graph.node("DOW-201")), Endpoint(node: try graph.node("DOW-301")))
    func kinds(_ labels: [SearchLabel]) throws -> [Edge.Kind] {
        let path = try #require(search.reroute(from: origin, to: destination, constraints: Constraints(), pickedLabels: labels).path)
        return try path.halfEdges.map { try graph.edge($0.edgeID).kind }
    }
    #expect(try kinds([.allIndoor]).contains(.stair))
    #expect(try !kinds([.excludeStairs]).contains(.stair))
    #expect(try !kinds([.allIndoor, .excludeStairs]).contains(.stair))
}

/// All-indoor can't apply from outdoors, but that shouldn't cost the user their other preference.
@Test func anOutdoorOriginStillHonoursExcludeStairs() throws {
    let (_, search) = try newTestGraph()
    let path = try #require(search.reroute(from: Endpoint(x: 16, y: 1), to: Endpoint(node: 15), constraints: Constraints(),
                                           pickedLabels: [.allIndoor, .excludeStairs]).path)
    #expect(path.labels == [.excludeStairs])
}

/// Node 18 sits outside B's exit-only door and carries B's floor, but it isn't inside B or at the selected door.
@Test func standingOutsideAnotherDoorIsNotAtTheDestination() throws {
    let (graph, search) = try newTestGraph()
    let origin = gps(24, 1)
    guard case .resolved(let building) = EndpointResolver(graph: graph, search: search).resolve(buildingID: "B", from: origin.endpoint) else {
        Issue.record("building B didn't resolve"); return
    }
    var session = try plan(search, from: origin, to: building, positioning: withGPS)
    try session.start()
    _ = try session.reportUnavailable(.edges([try #require(building.endpoint.entranceEdgeID)]), origin: nil, now: at(0), search: search)
    let route = try #require(try session.rerouteFromHere(origin: room(18), now: at(1), search: search).route)
    #expect(route.path.nodeIDs.last == 13)
}

/// The route is still known to be blocked, so being near it doesn't resolve anything.
@Test func backOnABlockedRouteKeepsTheHoldAndCause() throws {
    let (_, search) = try newTestGraph()
    var session = try tracking(search)
    #expect(try session.reportUnavailable(.edges([19]), origin: farOutdoors, now: at(0), search: search) == .keptRoute(.unresolvedEndpoint))
    try session.reportBackOnRoute(now: at(1))
    #expect(session.lastRerouteFailure == .unresolvedEndpoint)
    #expect(session.isHeld(at: at(11)))
    #expect(try session.rerouteBlockedRoute(origin: gps(17, 1), now: at(11), search: search) == .suppressed)

    var deviatedSession = try deviated(search)
    _ = try deviatedSession.reportUnavailable(.edges([19]), origin: farOutdoors, now: at(0), search: search)
    try deviatedSession.reportOffRoute(now: at(70))
    try deviatedSession.reportBackOnRoute(now: at(71))
    #expect(deviatedSession.state == .tracking)
}

@Test func attachOptionsDropsAPathFromADifferentOrigin() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: room(3), to: room(15))
    let elsewhere = try #require(search.baselineRoute(from: Endpoint(node: 11), to: Endpoint(node: 15), constraints: Constraints()).path)
    session.attachOptions(offeredPaths: [elsewhere], baselineLabels: [], now: t0, search: search)
    #expect(session.options.count == 1)
}

/// Goes through `attachOptions`, on a map where the outdoor way round is stepped, so an alternative shares both ends.
@Test func attachOptionsDropsASteppedPathForAStepFreeTrip() throws {
    let base = reroutingGraph()
    let graph = MapGraph(nodes: base.nodes, edges: base.edges.map { $0.edgeID == 19 ? $0.with(stepFree: false) : $0 }, floors: base.floors,
                         landings: base.landings, checksum: base.checksum, directory: base.directory)
    let search = try RouteSearch.build(graph).get()
    var session = try plan(search, from: room(3), to: room(15), constraints: Constraints(stepFree: true))
    let request = try #require(AlternativeRequest(mostlyOutdoor: true))
    let stepped = try #require(search.alternativeRoutes(from: Endpoint(node: 3), to: Endpoint(node: 15), constraints: Constraints(),
                                                        baseline: session.activeRoute.path, request: request).paths.first)
    #expect(stepped.halfEdges.contains { $0.edgeID == 19 })
    #expect(stepped.destinationPoint == session.destinationPoint)
    session.attachOptions(offeredPaths: [stepped], baselineLabels: [], now: t0, search: search)
    #expect(session.options.count == 1)
    #expect(throws: SessionError.unknownOption) { try session.selectOption(stepped.pathID) }
}

/// Positioned on both kinds of leg, so only the change of kind can send a tracked session back to `started`.
@Test func aRerouteToAPositionedLegOfAnotherKindStillNeedsItsOwnCheck() throws {
    let (_, search) = try newTestGraph()
    var session = try plan(search, from: gps(16, 1), to: room(15), positioning: Session.Positioning(outdoor: true, indoor: true))
    try session.start()
    try session.gpsFix(accuracyM: 5, distanceToLegM: 1)
    #expect(try session.rerouteFromHere(origin: room(3), now: at(1), search: search).route != nil)
    #expect(session.leg == .indoor(positioningEnabled: true))
    #expect(session.state == .started)
}

/// Within 5 m along the way back counts as reached, as it would on any other edge.
@Test func theDestinationCheckSeesTheWalkOut() throws {
    let (_, search) = try newTestGraph()
    #expect(search.reroute(from: Endpoint(node: 23), to: Endpoint(node: 20), constraints: Constraints(excludedEdges: [23]),
                           pickedLabels: [], spanTravel: [23: true]) == .destinationReached)
}

@Test func standingAtAnotherDoorAdoptsItAsTheDestination() throws {
    var (session, search, _, door) = try sessionToGGBL()
    let (graph, _) = try loadFinder("A2B_PACKAGE")
    let other = try #require(graph.edges.first {
        $0.transitionType == .entrance && $0.edgeID != door && !$0.exitOnly && $0.refID?.hasPrefix("GGBL-") == true
    })
    let origin = ResolvedEndpoint(type: .outdoorPoint, endpoint: Endpoint(node: other.toNode), room: nil)
    #expect(try session.reportUnavailable(.edges([door]), origin: origin, now: at(0), search: search) == .atDestination)
    #expect(session.destination.endpoint.entranceEdgeID == other.edgeID)
    #expect(session.state != .arrived)
}

@Test func beingInsideTheBuildingKeepsTheSelectedDoor() throws {
    var (session, search, _, door) = try sessionToGGBL()
    let (graph, _) = try loadFinder("A2B_PACKAGE")
    #expect(try session.reportUnavailable(.edges([door]), origin: room(try graph.node("GGBL-1640")), now: at(0), search: search) == .atDestination)
    #expect(session.destination.endpoint.entranceEdgeID == door)
}
